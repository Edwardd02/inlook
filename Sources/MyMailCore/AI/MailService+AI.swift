import Foundation
import InlookBridge

/// What the interface needs for AI access (spec 008 contracts/ui.md). All changes apply to the next AI request.
extension MailService {
    public func aiAccessSettings() async -> AIAccessSettings {
        (try? await store.aiAccessSettings()) ?? AIAccessSettings()
    }

    public func setAIAccess(enabled: Bool, canRead: Bool, canDraft: Bool, canMoveJunk: Bool) async throws {
        try await store.setAIAccess(enabled: enabled, canRead: canRead, canDraft: canDraft, canMoveJunk: canMoveJunk)
    }

    public func setAIAccount(_ accountID: String, open: Bool) async throws {
        try await store.setAIAccount(accountID, open: open)
    }

    public func aiRecentAccess() async -> [AIRecentAccess] {
        (try? await store.aiRecentAccess(now: env.now())) ?? []
    }

    public func aiActivity() async -> [AIActivityBatch] {
        (try? await store.aiActivity()) ?? []
    }

    public func aiNewActivityCount() async -> Int {
        (try? await store.aiNewActivityCount()) ?? 0
    }

    public func markAIActivityViewed() async {
        try? await store.markAIActivityViewed(at: env.now())
    }

    public func clearAIRecords() async throws {
        try await store.clearAIRecords()
        emit(.aiActivityChanged)
    }

    public func pruneAIRecords() async {
        try? await store.pruneAIRecords(now: env.now())
    }

    public func aiDraftClients() async -> [UUID: String] {
        (try? await store.aiDraftClients()) ?? [:]
    }

    /// The user opened a draft: an AI draft can no longer be changed by the AI (FR-816).
    public func lockAIDraft(_ id: UUID) async {
        try? await store.lockAIDraft(id)
        emit(.aiActivityChanged)
    }

    /// Whether undoing these moves should also remove the senders' rules by default (research R809).
    public func aiDefaultRemovesRules(_ itemIDs: [Int64]) async -> Bool {
        (try? await store.aiDefaultRemovesRules(itemIDs)) ?? false
    }

    /// The socket inlook listens on for `inlook-mcp` (contracts/bridge.md).
    public nonisolated var aiSocketPath: String {
        BridgePath.socketPath(dataDirectory: directory)
    }
}

extension AIService {
    /// Undoes AI junk moves; only the interface calls this, never an AI client (FR-821).
    public func undoJunk(_ itemIDs: [Int64], removeRules: Bool) async throws -> AIJunkService.Undo {
        try await junk.undo(itemIDs, removeRules: removeRules)
    }
}
