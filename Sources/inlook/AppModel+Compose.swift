import Foundation
import MyMailCore

extension AppModel {
    func loadDrafts() async {
        guard let service else { return }
        draftRequest += 1
        let request = draftRequest
        do {
            let list = try await service.drafts()
            if request == draftRequest { drafts = list }
        } catch { composeNotice = L10n.tr("无法读取草稿，请检查磁盘空间后重试") }
    }

    func compose(_ kind: ComposeKind = .new, sourceID: Int64? = nil) {
        guard let service else { return }
        guard !accounts.isEmpty else {
            if kind != .new, messages.first(where: { $0.id == sourceID })?.folderRole == .archive {
                composeNotice = ComposeError.archiveCannotSend.localizedDescription
            } else {
                showingAddAccount = true
            }
            return
        }
        var sender: String?
        if case .folder(let account, _) = sidebarSelection { sender = account }
        if kind.isReply {
            if let editor = inlineEditor, editor.draft.kind == kind {
                editor.focusRequest += 1
                return
            }
            guard preparingReply == nil else { return }
            preparingReply = sourceID
        }
        Task {
            defer { if kind.isReply && preparingReply == sourceID { preparingReply = nil } }
            do {
                if kind.isReply, let editor = inlineEditor, !(await editor.close()) { return }
                let draft = try await service.compose(kind: kind, accountID: sender, sourceID: sourceID)
                if kind.isReply && (selectedMessageID != sourceID || preparingReply != sourceID) { return }
                presentEditor(draft, inline: kind.isReply, restored: false, service: service)
            } catch {
                composeNotice = (error as? ComposeError)?.localizedDescription ?? L10n.tr("无法读取原信，请检查网络后重试")
            }
        }
    }

    private func presentEditor(_ draft: ComposeDraft, inline: Bool, restored: Bool, service: MailService) {
        if let existing = editors[draft.id] {
            existing.focusRequest += 1
            if existing !== inlineEditor { openComposer?(draft.id) }
            return
        }
        let editor = ComposeModel(draft: draft, service: service, restored: restored)
        editor.owner = self
        editors[draft.id] = editor
        if inline { inlineEditor = editor }
        else { openComposer?(draft.id) }
        editor.prepareAttachments()
    }

    func resumeDraft(_ id: UUID) {
        guard let service else { return }
        draftSelection = id
        if let editor = editors[id] {
            if editor !== inlineEditor { openComposer?(id) }
            editor.focusRequest += 1
            return
        }
        Task {
            do {
                // Opening an AI draft hands it over to the user (spec 008 FR-816).
                await service.lockAIDraft(id)
                guard let draft = try await service.draft(id: id) else { await loadDrafts(); return }
                let original = draft.kind.isReply ? await service.originalID(for: draft) : nil
                guard draftSelection == id, sidebarSelection == .drafts else { return }
                if let original {
                    if let editor = inlineEditor, editor.draft.id != id, !(await editor.close()) { return }
                    guard draftSelection == id, sidebarSelection == .drafts else { return }
                    selectedMessageID = original
                }
                presentEditor(draft, inline: original != nil, restored: true, service: service)
            } catch { composeNotice = L10n.tr("无法打开草稿，请重试") }
        }
    }

    func discardDraft(_ id: UUID) {
        guard let service else { return }
        Task {
            if let editor = editors[id] { await editor.discard(); return }
            do {
                didDiscard(try await service.discardDraft(id: id))
                await loadDrafts()
            } catch { composeNotice = L10n.tr("无法丢弃草稿，请稍后重试") }
        }
    }

    /// Offers undo for as long as the notice stays (spec 010 FR-1009).
    func didDiscard(_ draft: DiscardedDraft?) {
        if let draft { discardedDrafts.append(draft) }
    }

    func undoDiscard() {
        guard let service, let last = discardedDrafts.popLast() else { return }
        Task {
            do {
                try await service.restoreDraft(id: last.id)
                await loadDrafts()
            } catch ComposeError.saveFailed {
                discardedDrafts.append(last)
                composeNotice = L10n.tr("草稿未能恢复，请检查磁盘空间后再点撤销。")
            } catch {
                composeNotice = L10n.tr("无法恢复草稿：原来的账号已移除。")
            }
        }
    }

    func dismissDiscarded() {
        let ids = discardedDrafts.map(\.id)
        discardedDrafts = []
        Task { await service?.purgeDiscarded(ids) }
    }

    func leaveReply() {
        preparingReply = nil
        guard let previous = inlineEditor else { return }
        inlineEditor = nil
        Task {
            // A failed save or submit must stay reachable after switching messages.
            if previous.sending {
                _ = await previous.flush()
                if !previous.finished { openComposer?(previous.draft.id) }
            } else if !(await previous.close()) { openComposer?(previous.draft.id) }
        }
    }

    func endEditing(_ editor: ComposeModel) {
        let id = editor.draft.id
        if inlineEditor === editor { inlineEditor = nil }
        if draftSelection == id { draftSelection = nil }
        editors[id] = nil
    }

    func flushDrafts() async -> Bool {
        var success = true
        for editor in Array(editors.values) {
            if !(await editor.flush()) {
                success = false
                if editor !== inlineEditor { openComposer?(editor.draft.id) }
            }
        }
        if !success { composeNotice = L10n.tr("有草稿未保存，请检查磁盘空间后重试") }
        return success
    }
}
