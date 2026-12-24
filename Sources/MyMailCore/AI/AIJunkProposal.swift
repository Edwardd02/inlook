import Foundation

/// Mail an AI client asked to move that waits for the user (spec 010 FR-1017～FR-1021, data-model.md AIJunkProposal).
public struct AIJunkProposal: Identifiable, Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        /// The message.
        public var id: Int64
        public var accountID: String
        public var sender: String
        public var senderName: String
        public var subject: String
        public var category: AIJunkCategory
        public var reason: String
    }

    public struct Impact: Equatable, Sendable {
        public var messages = 0
        public var byAccount: [String: Int] = [:]
        /// Senders that would be remembered as junk from now on.
        public var newSenders: [String] = []
        /// Other inbox mail from those senders, which their rule files under “其它” as well.
        public var alsoFiled = 0
    }

    /// Negative, so it never equals a recorded batch's id.
    public var id: Int64
    public var clientName: String
    public var createdAt: Date
    public var items: [Item]
    /// New senders → how many inbox messages of theirs are not part of this request.
    var otherMail: [String: Int]

    /// What moving only `selected` would change.
    public func impact(of selected: Set<Int64>) -> Impact {
        var out = Impact()
        var senders = Set<String>()
        for item in items where selected.contains(item.id) {
            out.messages += 1
            out.byAccount[item.accountID, default: 0] += 1
            let sender = MailStore.normalized(item.sender)
            if otherMail[sender] != nil { senders.insert(sender) }
        }
        out.newSenders = senders.sorted()
        let left = items.filter { !selected.contains($0.id) && senders.contains(MailStore.normalized($0.sender)) }.count
        out.alsoFiled = left + senders.reduce(0) { $0 + (otherMail[$1] ?? 0) }
        return out
    }
}

/// What came of a confirmed request.
public struct AIJunkApproval: Sendable, Equatable {
    public var batch: Int64?
    public var moved = 0
    /// No longer in the inbox, pinned meanwhile, or no longer open to AI.
    public var skipped = 0
}

extension MailService {
    private nonisolated var confirmKey: String { "aiConfirmBatch.\(directory.path)" }

    /// Whether moving several messages waits for the user (FR-1017). On unless turned off in Settings.
    public nonisolated var aiConfirmsBatches: Bool {
        UserDefaults.standard.object(forKey: confirmKey) as? Bool ?? true
    }

    public nonisolated func setAIConfirmsBatches(_ on: Bool) {
        if on { UserDefaults.standard.removeObject(forKey: confirmKey) }
        else { UserDefaults.standard.set(false, forKey: confirmKey) }
    }
}

extension AIService {
    // Only the interface calls these; no tool reaches them (FR-1020).

    public func junkProposals() async -> [AIJunkProposal] { await junk.proposals }

    public func approveJunk(_ id: Int64, messages: Set<Int64>) async throws -> AIJunkApproval {
        try await junk.approve(id, messages: messages)
    }

    public func declineJunk(_ id: Int64) async { await junk.decline(id) }
}

extension MailStore {
    /// For each sender without a junk rule: their inbox mail in any account, except `excluded`.
    func otherInboxMail(senders: Set<String>, excluding excluded: Set<Int64>) throws -> [String: Int] {
        var out: [String: Int] = [:]
        for sender in senders where !sender.isEmpty {
            guard try !isSpamSender(sender) else { continue }
            var count = 0
            try db.query("""
                SELECT m.id FROM message m JOIN folder f ON f.id = m.folder_id
                WHERE f.role = 'inbox' AND lower(trim(m.from_addr)) = ?
                """, [.text(sender)]) { if !excluded.contains($0.int(0)) { count += 1 } }
            out[sender] = count
        }
        return out
    }
}
