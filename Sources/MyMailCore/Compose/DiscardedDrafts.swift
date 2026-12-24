import Foundation

/// A discarded draft the interface can offer to bring back (spec 010 data-model.md DiscardedDraft).
public struct DiscardedDraft: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var accountID: String
    public var subject: String
}

/// What restoring needs. It lives in memory, with the attachments under `Discarded/`: nothing that lists,
/// sends or edits drafts can reach it, and quitting ends it (research R1003).
struct HeldDraft {
    var draft: ComposeDraft
    var ai: AIDraftRecord?
}

struct AIDraftRecord: Sendable {
    var client: String
    var editable: Bool
    var itemStates: [(id: Int64, state: String)]
}

extension MailService {
    private nonisolated func discardedDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent("Discarded/\(id.uuidString)", isDirectory: true)
    }

    /// Takes a draft away and keeps it for `restoreDraft`. `latest` is an open editor's content, which may be newer
    /// than the last save. Returns nil when there was nothing to keep.
    @discardableResult
    public func discardDraft(id: UUID, latest: ComposeDraft? = nil) async throws -> DiscardedDraft? {
        try checkEditable(id)
        submitting.insert(id)
        defer { submitting.remove(id) }
        let stored = try await store.draft(id: id)
        let ai = try await store.aiDraftRecord(id)
        try await store.discardDraft(id: id)
        try? await store.aiDraftDiscarded(id)
        retiredDrafts.insert(id)
        defer { emit(.aiActivityChanged) }
        guard var draft = latest ?? stored else {
            retireDraft(id)
            return nil
        }
        // Mail that may already have been sent keeps saying so.
        if stored?.submissionState == .uncertain { draft.submissionState = .uncertain }
        let fm = FileManager.default
        let held = discardedDirectory(id)
        if fm.fileExists(atPath: draftDirectory(id).path) {
            try? fm.removeItem(at: held)
            try? fm.createDirectory(at: held.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            try? fm.moveItem(at: draftDirectory(id), to: held)
        }
        discarded[id] = HeldDraft(draft: draft, ai: ai)
        return DiscardedDraft(id: id, accountID: draft.accountID, subject: draft.subject)
    }

    /// Brings a discarded draft back with its content, files and AI mark (FR-1009).
    public func restoreDraft(id: UUID) async throws {
        guard let held = discarded[id], !submitting.contains(id) else { throw ComposeError.staleDraft }
        guard !removingAccounts.contains(held.draft.accountID) else { throw ComposeError.unavailableAccount }
        submitting.insert(id)
        defer { submitting.remove(id) }
        let fm = FileManager.default
        let files = discardedDirectory(id), home = draftDirectory(id)
        let hasFiles = fm.fileExists(atPath: files.path)
        if hasFiles {
            do {
                // A copy that was still running when the draft was discarded may have recreated the folder.
                if fm.fileExists(atPath: home.path) { try fm.removeItem(at: home) }
                try fm.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: files, to: home)
            } catch { throw ComposeError.saveFailed }
        }
        do {
            try await store.saveDraft(held.draft)
            if let ai = held.ai { try await store.restoreAIDraft(id, ai) }
        } catch {
            if hasFiles { try? fm.moveItem(at: home, to: files) }
            throw (error as? ComposeError) ?? .saveFailed
        }
        discarded[id] = nil
        retiredDrafts.remove(id)
        emit(.draftsChanged)
        emit(.aiActivityChanged)
    }

    /// Ends the chance to undo and removes the files (FR-1010).
    public func purgeDiscarded(_ ids: [UUID]) {
        for id in ids where discarded.removeValue(forKey: id) != nil {
            try? FileManager.default.removeItem(at: draftDirectory(id))
            try? FileManager.default.removeItem(at: discardedDirectory(id))
        }
    }
}

extension MailStore {
    func aiDraftRecord(_ id: UUID) throws -> AIDraftRecord? {
        guard let mark = try aiDraftMark(id) else { return nil }
        var states: [(id: Int64, state: String)] = []
        try db.query("SELECT id, state FROM ai_item WHERE draft_id = ?", [.text(id.uuidString)]) { states.append(($0.int(0), $0.text(1))) }
        return AIDraftRecord(client: mark.client, editable: mark.editable, itemStates: states)
    }

    func restoreAIDraft(_ id: UUID, _ record: AIDraftRecord) throws {
        try db.run("UPDATE compose_draft SET ai_client = ?, ai_editable = ? WHERE id = ?",
                   [.text(record.client), .int(record.editable ? 1 : 0), .text(id.uuidString)])
        for item in record.itemStates {
            try db.run("UPDATE ai_item SET state = ? WHERE id = ?", [.text(item.state), .int(item.id)])
        }
    }
}
