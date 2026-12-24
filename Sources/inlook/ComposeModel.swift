import Foundation
import Observation
import MyMailCore

/// What the editor says about the local copy (spec 010 FR-1003).
enum DraftSaveState: Equatable {
    case untouched, saving, saved(Date), failed
}

@MainActor @Observable
final class ComposeModel {
    private let service: MailService
    weak var owner: AppModel?
    private var snapshot: ComposeDraft
    private var savedRevision: Int
    private var edited: Bool
    private var savedAt: Date
    private var saveFailed = false
    private(set) var sending = false
    private(set) var finished = false
    var signatureNotice: String?
    var error: String?
    var invalidField: String?
    var focusRequest = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var write: Task<Bool, Never>?
    @ObservationIgnored private var imports: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var signatureUpdate: Task<Void, Never>?
    @ObservationIgnored private var submission: Task<Void, Never>?

    init(draft: ComposeDraft, service: MailService, restored: Bool = false) {
        self.service = service
        snapshot = draft
        savedRevision = draft.revision
        edited = restored
        savedAt = draft.updatedAt
        if restored && draft.automaticSignature == nil { snapshot.signatureEdited = true }
    }

    var draft: ComposeDraft {
        get { snapshot }
        set {
            guard !sending, !finished, newValue != snapshot else { return }
            let oldAccount = snapshot.accountID
            snapshot = newValue
            if oldAccount != newValue.accountID { updateSignature(for: newValue.accountID) }
            error = nil
            invalidField = nil
            edited = true
            changed()
        }
    }

    var saveState: DraftSaveState {
        if saveFailed { return .failed }
        if !edited { return .untouched }
        return savedRevision < snapshot.revision ? .saving : .saved(savedAt)
    }

    private func updateSignature(for accountID: String) {
        signatureUpdate?.cancel()
        signatureUpdate = Task {
            do {
                let signature = try await service.signature(accountID: accountID)
                guard !Task.isCancelled, snapshot.accountID == accountID, !finished else { return }
                snapshot.applySignature(signature)
                signatureNotice = snapshot.signatureEdited == true ? L10n.tr("发件人已改变；你修改过的落款已保留，请核对签名。") : nil
                changed()
            } catch { signatureNotice = L10n.tr("无法读取新账号的签名，请检查落款。") }
        }
    }

    private func changed() {
        guard edited else { return }
        snapshot.revision += 1
        snapshot.updatedAt = Date()
        saveFailed = false
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            _ = await self?.save()
        }
    }

    /// Writes are serialized even when a close races a debounce already in progress.
    private func save() async -> Bool {
        if let write { return await write.value }
        let task = Task { () -> Bool in
            defer { write = nil }
            while !finished && savedRevision < snapshot.revision {
                let copy = snapshot
                do {
                    try await service.saveDraft(copy)
                    savedRevision = copy.revision
                    savedAt = Date()
                    saveFailed = false
                    await owner?.loadDrafts()
                } catch {
                    self.error = ComposeError.saveFailed.localizedDescription
                    saveFailed = true
                    return false
                }
            }
            return true
        }
        write = task
        return await task.value
    }

    func flush() async -> Bool {
        await signatureUpdate?.value
        if let submission { await submission.value }
        guard !finished else { return true }
        for task in Array(imports.values) { await task.value }
        timer?.cancel()
        return await save()
    }

    func addFiles(_ urls: [URL]) {
        guard !sending, !finished else { return }
        var seen = Set<URL>()
        for url in urls where seen.insert(url.standardizedFileURL).inserted {
            let pending = DraftAttachment.pending(url)
            draft.attachments.append(pending)
            prepare(pending, url: url)
        }
    }

    func prepareAttachments() {
        for item in snapshot.attachments where item.state == .preparing {
            prepare(item, url: nil)
        }
    }

    private func prepare(_ item: DraftAttachment, url: URL?) {
        let copy = snapshot
        imports[item.id] = Task {
            defer { imports[item.id] = nil }
            var result = item
            if let url {
                result = await service.importAttachment(url, draftID: copy.id, pending: item)
            } else if item.originalAttachmentID != nil {
                result = await service.prepareForwardAttachment(item, draft: copy)
            } else {
                result.state = .failed
            }
            guard !finished, let index = snapshot.attachments.firstIndex(where: { $0.id == item.id }) else {
                try? await service.removeUnusedAttachment(item.id, draftID: copy.id)
                return
            }
            snapshot.attachments[index] = result
            changed()
        }
    }

    func removeAttachment(_ id: UUID) {
        guard !sending, !finished else { return }
        draft.attachments.removeAll { $0.id == id }
        imports.removeValue(forKey: id)?.cancel()
        Task {
            if await save() { try? await service.removeUnusedAttachment(id, draftID: snapshot.id) }
        }
    }

    func removeIncompleteQuote() {
        var copy = draft
        if let tail = copy.signatureTail, !tail.isEmpty, copy.body.hasSuffix(tail) {
            copy.body.removeLast(tail.count)
            copy.signatureTail = ""
        } else if copy.automaticSignature == nil {
            // Older drafts do not track their quote separately.
            let markers = copy.kind == .forward
                ? L10n.supportedLanguages.map { L10n.render("---------- 转发邮件 ----------", language: $0) }
                : ["\n\n"]
            if let range = markers.compactMap({ copy.body.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                copy.body = String(copy.body[..<range.lowerBound])
            }
        } else {
            error = L10n.tr("引用原文已被修改，请手动移除不完整的引用后再发送。")
            return
        }
        copy.incompleteBody = false
        draft = copy
    }

    func send() {
        guard !sending, !finished else { return }
        guard imports.isEmpty else { error = L10n.tr("附件正在准备，请稍候或移除附件"); return }
        sending = true
        timer?.cancel()
        error = nil
        invalidField = nil
        submission = Task {
            defer { sending = false; submission = nil }
            await signatureUpdate?.value
            guard await save() else { return }
            do {
                let result = try await service.send(snapshot)
                edited = true
                switch result {
                case .accepted, .acceptedCopyWarning:
                    finish()
                    if result == .acceptedCopyWarning { owner?.composeNotice = L10n.tr("邮件已发出，副本未保存，请在网页邮箱核查") }
                case .uncertain:
                    snapshot.submissionState = .uncertain
                case .rejected(let reason):
                    snapshot.submissionState = .editable
                    error = reason
                }
            } catch let failure as ComposeError {
                if case .invalidField(let name) = failure { invalidField = name }
                error = failure.localizedDescription
            } catch {
                self.error = ComposeError.saveFailed.localizedDescription
            }
            await owner?.loadDrafts()
        }
    }

    func closeInline() { Task { _ = await close() } }

    func close() async -> Bool {
        guard await flush() else { return false }
        if !edited && !finished {
            do { try await service.discardDraft(id: snapshot.id) }
            catch { self.error = L10n.tr("无法清理临时草稿，请重试"); return false }
        }
        finish()
        return true
    }

    func discard() async {
        guard !sending, !finished else { return }
        sending = true
        defer { sending = false }
        timer?.cancel()
        signatureUpdate?.cancel()
        for task in imports.values { task.cancel() }
        _ = await write?.value
        do {
            // The window's content, not the last save, is what undo brings back.
            let held = try await service.discardDraft(id: snapshot.id, latest: edited ? snapshot : nil)
            finish()
            owner?.didDiscard(held)
            await owner?.loadDrafts()
        } catch { self.error = L10n.tr("丢弃失败，请重试") }
    }

    func finish() {
        timer?.cancel()
        finished = true
        owner?.endEditing(self)
    }
}
