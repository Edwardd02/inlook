import Foundation

/// Keep the JSON format independent of SQLite's schema version.
struct VersionedJSON<Value: Codable>: Codable {
    let version: Int
    let value: Value

    static func encode(_ value: Value, using encoder: JSONEncoder = JSONEncoder()) throws -> String {
        String(decoding: try encoder.encode(Self(version: 1, value: value)), as: UTF8.self)
    }

    static func decode(_ json: String) throws -> Value {
        let stored = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
        guard stored.version == 1 else { throw CocoaError(.coderReadCorrupt) }
        return stored.value
    }
}

/// Metadata and submission state live in SQLite columns, so recovery never needs to rewrite the message.
private struct DraftFields: Codable {
    var to: String
    var cc: String
    var bcc: String
    var subject: String
    var automaticSignature: String?
    var signatureTail: String?
    var signatureEdited: Bool?
    var body: String
    var source: ComposeSource?
    var attachments: [DraftAttachment]
    var missingReplyAddress: Bool
    var incompleteBody: Bool

    init(_ draft: ComposeDraft) {
        to = draft.to
        cc = draft.cc
        bcc = draft.bcc
        subject = draft.subject
        automaticSignature = draft.automaticSignature
        signatureTail = draft.signatureTail
        signatureEdited = draft.signatureEdited
        body = draft.body
        source = draft.source
        attachments = draft.attachments
        missingReplyAddress = draft.missingReplyAddress
        incompleteBody = draft.incompleteBody
    }

    func restore(into draft: inout ComposeDraft) {
        draft.to = to
        draft.cc = cc
        draft.bcc = bcc
        draft.subject = subject
        draft.automaticSignature = automaticSignature
        draft.signatureTail = signatureTail
        draft.signatureEdited = signatureEdited
        draft.body = body
        draft.source = source
        draft.attachments = attachments
        draft.missingReplyAddress = missingReplyAddress
        draft.incompleteBody = incompleteBody
    }
}

extension MailStore {
    func drafts() throws -> [DraftSummary] {
        var result: [DraftSummary] = []
        try db.query("""
            SELECT id, account_id, updated_at, json_extract(payload, '$.value.to'), json_extract(payload, '$.value.cc'),
                   json_extract(payload, '$.value.subject'), json_array_length(payload, '$.value.attachments')
            FROM compose_draft ORDER BY updated_at DESC, id
            """) { row in
            guard let id = UUID(uuidString: row.text(0)) else { throw CocoaError(.coderReadCorrupt) }
            result.append(DraftSummary(id: id, accountID: row.text(1), to: row.text(3), cc: row.text(4),
                                       subject: row.text(5), updatedAt: Date(timeIntervalSinceReferenceDate: row.double(2)),
                                       hasAttachments: row.int(6) > 0))
        }
        return result
    }

    func draft(id: UUID) throws -> ComposeDraft? {
        var result: ComposeDraft?
        try db.query("""
            SELECT account_id, kind, revision, updated_at, payload, submission_state FROM compose_draft WHERE id = ?
            """, [.text(id.uuidString)]) { row in
            guard let kind = ComposeKind(rawValue: row.text(1)),
                  let state = SubmissionState(rawValue: row.text(5)) else { throw CocoaError(.coderReadCorrupt) }
            var draft = ComposeDraft(accountID: row.text(0), kind: kind)
            draft.id = id
            draft.revision = Int(row.int(2))
            draft.updatedAt = Date(timeIntervalSinceReferenceDate: row.double(3))
            draft.submissionState = state
            try VersionedJSON<DraftFields>.decode(row.text(4)).restore(into: &draft)
            result = draft
        }
        return result
    }

    /// Only return file IDs safe to remove after the database has committed.
    @discardableResult
    func saveDraft(_ draft: ComposeDraft) throws -> [UUID] {
        try db.transaction {
            var removed: [UUID] = []
            if var previous = try self.draft(id: draft.id) {
                guard previous.revision <= draft.revision else { throw ComposeError.staleDraft }
                if previous.revision == draft.revision {
                    // A send may change state at the same revision, but cannot replace the frozen content.
                    if previous == draft { return [] }
                    previous.submissionState = draft.submissionState
                    previous.updatedAt = draft.updatedAt
                    guard previous == draft else { throw ComposeError.staleDraft }
                    try db.run("UPDATE compose_draft SET submission_state = ?, updated_at = ? WHERE id = ?",
                               [.text(draft.submissionState.rawValue), .double(draft.updatedAt.timeIntervalSinceReferenceDate),
                                .text(draft.id.uuidString)])
                    return []
                }
                let retained = Set(draft.attachments.map(\.id))
                removed = previous.attachments.map(\.id).filter { !retained.contains($0) }
            }
            guard try db.scalar("SELECT 1 FROM account WHERE id = ?", [.text(draft.accountID)]) == 1 else {
                throw ComposeError.unavailableAccount
            }
            let payload = try VersionedJSON.encode(DraftFields(draft))
            try db.run("""
                INSERT INTO compose_draft(id, account_id, kind, revision, updated_at, payload, submission_state)
                VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET account_id = excluded.account_id, kind = excluded.kind,
                    revision = excluded.revision, updated_at = excluded.updated_at, payload = excluded.payload,
                    submission_state = excluded.submission_state
                """, [.text(draft.id.uuidString), .text(draft.accountID), .text(draft.kind.rawValue),
                      .int(Int64(draft.revision)), .double(draft.updatedAt.timeIntervalSinceReferenceDate),
                      .text(payload), .text(draft.submissionState.rawValue)])
            return removed
        }
    }

    func discardDraft(id: UUID) throws {
        try db.run("DELETE FROM compose_draft WHERE id = ?", [.text(id.uuidString)])
    }

    func deleteAccountAndDrafts(_ id: String) throws -> [UUID] {
        try db.transaction {
            var removed: [UUID] = []
            try db.query("SELECT id FROM compose_draft WHERE account_id = ?", [.text(id)]) { row in
                guard let uuid = UUID(uuidString: row.text(0)) else { throw CocoaError(.coderReadCorrupt) }
                removed.append(uuid)
            }
            try db.run("DELETE FROM account WHERE id = ?", [.text(id)])
            return removed
        }
    }
}
