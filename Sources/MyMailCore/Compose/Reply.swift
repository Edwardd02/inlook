import Foundation

private extension ComposeSource {
    func matches(_ message: StoredMessage) -> Bool {
        accountID == message.summary.accountID && folderPath == message.folderPath &&
            uidValidity == message.uidValidity && uid == message.uid
    }
}

private extension MailStore {
    // The local ID is only a shortcut. A cache rebuild may move or reuse that row.
    func originalID(_ source: ComposeSource) throws -> Int64? {
        if let m = try message(id: source.id), source.matches(m) { return source.id }
        guard let folder = try folders(accountID: source.accountID).first(where: {
            $0.path == source.folderPath && $0.uidValidity == source.uidValidity
        }) else { return nil }
        return try rawID(folderID: folder.id, uid: source.uid)
    }

    // Read the quote and attachment metadata together, after any network waits.
    func quoteContent(_ source: ComposeSource) throws -> (String, Bool, [AttachmentRecord]) {
        guard let m = try message(id: source.id), source.matches(m) else { throw MailError.messageNotFound }
        let cached = try body(messageID: source.id)
        let text: String
        if let plain = cached.text, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = plain
        } else {
            text = cached.html.map(HTMLText.toPlainText) ?? ""
        }
        let visible = try attachments(messageID: source.id).filter { !$0.isInline }
        // A tagged OK does not guarantee the requested text section was present.
        let missing = cached.text == nil && cached.html == nil && m.textParts?.contains { $0.size > 0 } == true
        return (text, m.bodyState != .complete || missing, visible)
    }
}

extension MailService {
    public func originalID(for draft: ComposeDraft) async -> Int64? {
        guard let source = draft.source else { return nil }
        return try? await store.originalID(source)
    }

    private func fetchReplyContext(_ message: StoredMessage) async throws -> ReplyContext {
        let session = try await session(for: message.summary.accountID)
        let items = "(UID BODY.PEEK[HEADER.FIELDS (FROM REPLY-TO TO CC REFERENCES IN-REPLY-TO)])"
        let bytes = try await session.withInteractive(selecting: message.folderPath, validity: message.uidValidity) { conn in
            try await conn.fetch("\(message.uid)", items, byUID: true).first { $0.uid == message.uid }?.headerFields
        }
        guard let bytes, !bytes.isEmpty else { throw MailError.messageNotFound }
        let context = MIMEParser.parseHeaders(bytes).replyContext
        try await store.saveReplyContext(context, for: message)
        return context
    }

    func prepareReply(_ draft: ComposeDraft, sourceID: Int64) async throws -> ComposeDraft {
        guard let m = try await store.message(id: sourceID) else { throw MailError.messageNotFound }
        let summary = m.summary
        var context = m.replyContext
        if draft.kind.isReply, context == nil { context = try? await fetchReplyContext(m) }
        if m.bodyState != .complete { try? await completeBody(m) }
        let source = ComposeSource(id: sourceID, accountID: summary.accountID, folderPath: m.folderPath,
                                   uidValidity: m.uidValidity, uid: m.uid, messageID: m.messageID,
                                   references: context?.references ?? [])
        let (text, partial, attachments) = try await store.quoteContent(source)
        var result = draft
        result.source = source
        if summary.folderRole != .archive { result.accountID = summary.accountID }
        let prefix = draft.kind.isReply ? "Re:" : "Fwd:"
        let subject = summary.subject.trimmingCharacters(in: .whitespaces)
        result.subject = subject.lowercased().hasPrefix(prefix.lowercased()) ? subject : "\(prefix) \(subject)"
        let name = summary.fromName
        let sender = name.isEmpty ? summary.fromAddress : "\(name) <\(summary.fromAddress)>"
        let date = summary.date.formatted(date: .abbreviated, time: .shortened)
        if draft.kind.isReply {
            if let context {
                let own = try await store.accounts().map(\.email)
                (result.to, result.cc) = Recipients.replies(context, all: draft.kind == .replyAll, excluding: own)
            }
            result.missingReplyAddress = result.to.isEmpty && result.cc.isEmpty
            let quoted = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: "\n> ")
            result.body = L10n.tr("\n\n\(date)，\(sender) 写道：\n> \(quoted)")
        } else {
            result.body = L10n.tr("\n\n---------- 转发邮件 ----------\n发件人：\(sender)\n日期：\(date)\n主题：\(subject)\n\n\(text)")
            result.attachments = attachments.map {
                DraftAttachment(filename: $0.filename, mimeType: $0.mimeType, originalAttachmentID: $0.id)
            }
        }
        result.incompleteBody = partial
        if partial { result.body += L10n.tr("\n[原文未完整下载]") }
        return result
    }

    public func prepareForwardAttachment(_ item: DraftAttachment, draft: ComposeDraft) async -> DraftAttachment {
        guard draft.kind == .forward, let id = item.originalAttachmentID,
              let messageID = await originalID(for: draft),
              let record = try? await store.attachment(id: id), record.messageID == messageID,
              !record.isInline, record.filename == item.filename, record.mimeType == item.mimeType,
              let file = try? await attachmentFile(id),
              (try? await store.attachment(id: id)) == record,
              await originalID(for: draft) == messageID else {
            var failed = item
            failed.state = .failed
            return failed
        }
        return await copyAttachment(file, item: item, draftID: draft.id)
    }

    func saveSentCopy(accountID: String, messageID: String, file: URL, policy: SentCopyPolicy) async -> Bool {
        if policy == .automatic { return true }
        guard ReplyContext.validID(messageID) else { return false }
        do {
            guard let sent = try await store.folders(accountID: accountID).first(where: { $0.role == .sent }) else {
                return false
            }
            let session = try await session(for: accountID)
            // No stored UID is used. This also works before the first folder sync.
            return try await session.withInteractive(selecting: sent.path, validity: nil) { conn in
                let matches = try await conn.searchUIDs("HEADER Message-ID \(IMAPConnection.quote(messageID))")
                if !matches.isEmpty { return true }
                guard policy == .append else { return false }
                try await conn.appendSeen(file, to: sent.path)
                return true
            }
        } catch {
            return false
        }
    }
}
