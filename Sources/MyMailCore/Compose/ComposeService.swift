import Foundation
import UniformTypeIdentifiers

extension Account {
    public var canSend: Bool { !isArchive && SMTPEndpoint(account: self) != nil }
}

extension MailService {
    private nonisolated var senderKey: String { "lastSender.\(directory.path)" }

    public func compose(kind: ComposeKind, accountID: String? = nil, sourceID: Int64? = nil) async throws -> ComposeDraft {
        let all = try await store.accounts()
        // Archives never send; replying to archive mail uses a mail account (spec 009 research R911).
        let list = all.filter { !$0.isArchive }
        let preferred = accountID ?? UserDefaults.standard.string(forKey: senderKey)
        guard let sender = list.first(where: { $0.id == preferred }) ?? list.first else {
            throw all.isEmpty ? ComposeError.unavailableAccount : ComposeError.archiveCannotSend
        }
        var draft = ComposeDraft(accountID: sender.id, kind: kind)
        if kind != .new {
            guard let sourceID else { throw MailError.messageNotFound }
            draft = try await prepareReply(draft, sourceID: sourceID)
        }
        draft.applySignature(try await store.signature(accountID: sender.id))
        return draft
    }

    public func drafts() async throws -> [DraftSummary] { try await store.drafts() }
    public func draft(id: UUID) async throws -> ComposeDraft? { try await store.draft(id: id) }

    private func checkEditable(_ id: UUID) throws {
        guard !retiredDrafts.contains(id) else { throw ComposeError.staleDraft }
        guard !submitting.contains(id) else { throw ComposeError.busy }
    }

    public func saveDraft(_ draft: ComposeDraft) async throws {
        try checkEditable(draft.id)
        guard draft.submissionState != .submitting else { throw ComposeError.busy }
        try await persist(draft)
    }

    private func persist(_ draft: ComposeDraft) async throws {
        guard !removingAccounts.contains(draft.accountID) else { throw ComposeError.unavailableAccount }
        do {
            let removed = try await store.saveDraft(draft)
            for id in removed { removeFile(id, from: draft.id) }
        } catch let error as ComposeError {
            throw error
        } catch {
            throw ComposeError.saveFailed
        }
    }

    public func discardDraft(id: UUID) async throws {
        try checkEditable(id)
        submitting.insert(id)
        defer { submitting.remove(id) }
        try await store.discardDraft(id: id)
        try? await store.aiDraftDiscarded(id)
        retireDraft(id)
        emit(.aiActivityChanged)
    }

    func retireDraft(_ id: UUID) {
        retiredDrafts.insert(id)
        try? FileManager.default.removeItem(at: draftDirectory(id))
    }

    private nonisolated func draftDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent("Drafts/\(id.uuidString)", isDirectory: true)
    }

    private func removeFile(_ id: UUID, from draftID: UUID) {
        try? FileManager.default.removeItem(at: draftDirectory(draftID).appendingPathComponent(id.uuidString))
    }

    public func importAttachment(_ url: URL, draftID: UUID, pending: DraftAttachment? = nil) async -> DraftAttachment {
        var item = pending ?? .pending(url)
        item.mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return await copyAttachment(url, item: item, draftID: draftID)
    }

    public func removeUnusedAttachment(_ id: UUID, draftID: UUID) async throws {
        let saved = try await store.draft(id: draftID)
        if saved?.attachments.contains(where: { $0.id == id }) != true { removeFile(id, from: draftID) }
    }

    func copyAttachment(_ url: URL, item: DraftAttachment, draftID: UUID) async -> DraftAttachment {
        let dir = draftDirectory(draftID)
        var result = item
        result.state = .failed
        guard !retiredDrafts.contains(draftID) else { return result }
        let imported: (size: Int64?, error: String?) = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let temp = dir.appendingPathComponent(UUID().uuidString + ".tmp")
            defer { try? fm.removeItem(at: temp) }
            do {
                let source = url.resolvingSymlinksInPath()
                guard source.isFileURL else { return (nil, L10n.tr("仅支持本地文件")) }
                let type = try source.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey])
                guard type.isRegularFile == true, type.isPackage != true else { return (nil, L10n.tr("不支持文件夹或应用包")) }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.copyItem(at: source, to: temp)
                let values = try temp.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, let bytes = values.fileSize else { return (nil, L10n.tr("无法取得完整文件")) }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
                try fm.moveItem(at: temp, to: dir.appendingPathComponent(item.id.uuidString))
                return (Int64(bytes), nil)
            } catch { return (nil, L10n.tr("无法复制文件，请检查读取权限、云端下载状态及磁盘空间")) }
        }.value
        if retiredDrafts.contains(draftID) {
            try? FileManager.default.removeItem(at: dir)
        } else if let size = imported.size {
            result.size = size
            result.state = .ready
            result.failureReason = nil
        }
        if result.state == .failed { result.failureReason = imported.error ?? L10n.tr("附件准备已取消") }
        return result
    }

    /// The only path to the SMTP adapter. A reservation also blocks saves and discards
    /// during the actor's suspension points, including preparation and sent-copy checks.
    public func send(_ draft: ComposeDraft) async throws -> SendOutcome {
        try checkEditable(draft.id)
        submitting.insert(draft.id)
        defer { submitting.remove(draft.id) }
        guard draft.submissionState != .submitting else { throw ComposeError.busy }
        try await persist(draft)
        let recipients = try Recipients(draft)
        if draft.kind == .forward && draft.incompleteBody { throw ComposeError.invalidField(L10n.tr("转发原文")) }
        if let missing = draft.attachments.first(where: { $0.state != .ready }) {
            throw ComposeError.missingAttachment(missing.filename)
        }
        guard let sender = await account(draft.accountID), let endpoint = SMTPEndpoint(account: sender),
              let submitter = env.submitter else { throw ComposeError.unavailableAccount }
        let secret: (value: String, oauth: Bool)
        do {
            if sender.auth == .password, let settings = sender.smtp {
                guard let value = env.credentials.password(for: settings.useAccountPassword ? sender.id : "SMTP." + sender.id) else { throw MailError.credentialsMissing }
                secret = (value, false)
            } else { secret = try await session(for: sender.id).submissionSecret() }
        } catch let error as MailError {
            return .rejected([error.userMessage, error.advice].compactMap { $0 }.joined(separator: "。"))
        } catch { throw ComposeError.unavailableAccount }


        let dir = draftDirectory(draft.id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".eml")
        defer { try? FileManager.default.removeItem(at: file) }
        let messageID: String
        do {
            messageID = try await Task.detached(priority: .userInitiated) {
                try OutgoingMIME.write(draft, sender: sender, recipients: recipients, directory: dir, file: file)
            }.value
        } catch let error as ComposeError { throw error }
        catch { throw ComposeError.saveFailed }


        var snapshot = draft
        snapshot.submissionState = .submitting
        try await persist(snapshot)
        guard !removingAccounts.contains(sender.id), !retiredDrafts.contains(draft.id) else {
            throw ComposeError.unavailableAccount
        }
        let request = SMTPRequest(endpoint: endpoint, username: sender.smtp?.username ?? (sender.provider == "icloud" ? sender.email : sender.username),
                                  secret: secret.value, oauth: secret.oauth, from: sender.email,
                                  recipients: recipients.envelope, file: file)
        switch await submitter.submit(request) {
        case .rejected(let reason):
            snapshot.submissionState = .editable
            try await persist(snapshot)
            return .rejected(reason)
        case .uncertain:
            snapshot.submissionState = .uncertain
            // Even if this write fails, the durable submitting marker recovers as uncertain.
            try? await persist(snapshot)
            return .uncertain
        case .accepted:
            try? await store.recordSentAddresses(draft, messageID: messageID, at: env.now())
            UserDefaults.standard.set(sender.id, forKey: senderKey)
            do {
                try await store.discardDraft(id: draft.id)
                retireDraft(draft.id)
            } catch {
                snapshot.submissionState = .uncertain
                try? await persist(snapshot)
                refresh(sender.id)
                return .uncertain
            }
            let copied = await saveSentCopy(accountID: sender.id, messageID: messageID, file: file, policy: endpoint.copy)
            refresh(sender.id)
            return copied ? .accepted : .acceptedCopyWarning
        }
    }
}
