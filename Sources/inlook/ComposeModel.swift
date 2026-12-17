import Foundation
import Observation
import MyMailCore

@MainActor @Observable
final class ComposeModel {
    private let service: MailService
    weak var owner: AppModel?
    private var snapshot: ComposeDraft
    private var savedRevision: Int
    private var edited: Bool
    private(set) var sending = false
    private(set) var finished = false
    var error: String?
    var invalidField: String?
    var focusRequest = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var write: Task<Bool, Never>?
    @ObservationIgnored private var imports: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var submission: Task<Void, Never>?

    init(draft: ComposeDraft, service: MailService, restored: Bool = false) {
        self.service = service
        snapshot = draft
        savedRevision = draft.revision
        edited = restored
    }

    var draft: ComposeDraft {
        get { snapshot }
        set {
            guard !sending, !finished, newValue != snapshot else { return }
            snapshot = newValue
            error = nil
            invalidField = nil
            edited = true
            changed()
        }
    }

    private func changed() {
        guard edited else { return }
        snapshot.revision += 1
        snapshot.updatedAt = Date()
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
                    await owner?.loadDrafts()
                } catch {
                    self.error = ComposeError.saveFailed.localizedDescription
                    return false
                }
            }
            return true
        }
        write = task
        return await task.value
    }

    func flush() async -> Bool {
        if let submission { await submission.value }
        guard !finished else { return true }
        for task in Array(imports.values) { await task.value }
        timer?.cancel()
        return await save()
    }

    func addFiles(_ urls: [URL]) {
        guard !sending, !finished else { return }
        for url in urls {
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
        let marker = copy.kind == .forward ? "---------- 转发邮件 ----------" : "\n\n"
        if let range = copy.body.range(of: marker) {
            copy.body = String(copy.body[..<range.lowerBound])
        }
        copy.incompleteBody = false
        draft = copy
    }

    func send() {
        guard !sending, !finished else { return }
        guard imports.isEmpty else { error = "附件正在准备，请稍候或移除附件"; return }
        sending = true
        timer?.cancel()
        error = nil
        invalidField = nil
        submission = Task {
            defer { sending = false; submission = nil }
            guard await save() else { return }
            do {
                let result = try await service.send(snapshot)
                edited = true
                switch result {
                case .accepted, .acceptedCopyWarning:
                    finish()
                    if result == .acceptedCopyWarning { owner?.composeNotice = "邮件已发出，副本未保存，请在网页邮箱核查" }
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
            catch { self.error = "无法清理临时草稿，请重试"; return false }
        }
        finish()
        return true
    }

    func discard() async {
        guard !sending, !finished else { return }
        sending = true
        defer { sending = false }
        timer?.cancel()
        for task in imports.values { task.cancel() }
        _ = await write?.value
        do {
            try await service.discardDraft(id: snapshot.id)
            finish()
            await owner?.loadDrafts()
        } catch { self.error = "丢弃失败，请重试" }
    }

    func finish() {
        timer?.cancel()
        finished = true
        owner?.endEditing(self)
    }
}
