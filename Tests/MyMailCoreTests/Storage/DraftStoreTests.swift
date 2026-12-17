import Foundation
import Testing
@testable import MyMailCore

@Suite("本机草稿与回信信息")
struct DraftStoreTests {
    private func setUp() async throws -> (MailStore, String) {
        let store = try MailStore(directory: makeTempDirectory())
        let account = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        return (store, account.id)
    }

    @Test func roundTripSummariesAndRemovedFiles() async throws {
        let (store, account) = try await setUp()
        var draft = ComposeDraft(accountID: account, kind: .replyAll)
        draft.source = ComposeSource(id: 42, accountID: account, folderPath: "INBOX", uidValidity: 17,
                                     uid: 3, messageID: "<3@x>", references: ["<2@x>"])
        draft.to = "正在输入 <a@"
        draft.cc = "cc@example.com"
        draft.bcc = "private@example.com"
        draft.subject = "回复"
        draft.body = "上一封信\n> 引用"
        draft.missingReplyAddress = true
        draft.incompleteBody = true
        draft.attachments = [DraftAttachment(filename: "表格.pdf", size: 5, state: .ready),
                             DraftAttachment(filename: "表格.pdf", state: .failed, originalAttachmentID: 11)]
        try await store.saveDraft(draft)
        var other = ComposeDraft(accountID: account)
        other.updatedAt = draft.updatedAt.addingTimeInterval(-1)
        try await store.saveDraft(other)

        let reopened = try MailStore(path: store.path)
        #expect(try await reopened.draft(id: draft.id) == draft)
        let summaries = try await reopened.drafts()
        #expect(summaries.map(\.id) == [draft.id, other.id])
        #expect(summaries.first == DraftSummary(id: draft.id, accountID: account, to: draft.to, cc: draft.cc,
                                               subject: draft.subject, updatedAt: draft.updatedAt, hasAttachments: true))
        draft.revision += 1
        let removed = draft.attachments.removeFirst()
        #expect(try await reopened.saveDraft(draft) == [removed.id])
        #expect(try await reopened.draft(id: draft.id) == draft)
        try await reopened.discardDraft(id: draft.id)
        #expect(try await reopened.draft(id: draft.id) == nil)
        #expect(try await reopened.drafts().map(\.id) == [other.id])
    }

    @Test func rejectsLateEditsAndRecoversInterruptedSubmission() async throws {
        let (store, account) = try await setUp()
        var draft = ComposeDraft(accountID: account)
        draft.body = "第二版"
        draft.revision = 2
        try await store.saveDraft(draft)
        draft.submissionState = .submitting
        try await store.saveDraft(draft)
        #expect(try await store.draft(id: draft.id) == draft)
        for revision in [1, 2] {
            var conflict = draft
            conflict.revision = revision
            conflict.body = "冲突"
            conflict.submissionState = .editable
            await #expect(throws: ComposeError.staleDraft) { try await store.saveDraft(conflict) }
        }
        let reopened = try MailStore(path: store.path)
        draft.submissionState = .uncertain
        #expect(try await reopened.draft(id: draft.id) == draft)
        #expect(try await MailStore(path: store.path).draft(id: draft.id) == draft)
    }

    @Test func accountDeletionCleansOnlyCurrentSendersDrafts() async throws {
        let (store, account) = try await setUp()
        let other = try AccountDraft(email: "other@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(other)
        let deleted = ComposeDraft(accountID: account)
        try await store.saveDraft(deleted)
        var kept = ComposeDraft(accountID: account, kind: .forward)
        kept.source = ComposeSource(id: 42, accountID: account, folderPath: "INBOX", uidValidity: 17,
                                    uid: 3, messageID: "<3@x>", references: [])
        try await store.saveDraft(kept)
        kept.revision += 1
        kept.accountID = other.id
        try await store.saveDraft(kept)
        #expect(try await store.deleteAccountAndDrafts(account) == [deleted.id])
        #expect(try await store.draft(id: deleted.id) == nil)
        await #expect(throws: ComposeError.unavailableAccount) { try await store.saveDraft(deleted) }
        #expect(try await store.draft(id: kept.id) == kept)
    }

    @Test func failedSaveLeavesAttachmentReferencesIntact() async throws {
        let (store, account) = try await setUp()
        var first = ComposeDraft(accountID: account)
        first.attachments = [DraftAttachment(filename: "附件.txt", state: .ready)]
        try await store.saveDraft(first)
        var edit = first
        edit.revision += 1
        edit.attachments = []
        edit.body = String(repeating: "文", count: 100_000)
        try await store.limitDatabaseGrowth(extraPages: 0)
        await #expect(throws: MailError.diskFull(availableBytes: 0)) { try await store.saveDraft(edit) }
        #expect(try await store.draft(id: first.id) == first)
    }

    @Test func replyContextFollowsMailboxIdentity() async throws {
        let (store, account) = try await setUp()
        var folder = try await store.upsertFolder(accountID: account, role: .inbox, path: "INBOX", displayName: "收件箱")
        folder.uidValidity = 17
        try await store.saveFolderState(folder)
        for field in ["REPLY-TO", "IN-REPLY-TO", "REFERENCES"] {
            #expect(FolderSync.headerItems.contains(field))
        }
        let fields = bytes("From: a@example.com\r\nMessage-ID: <1@x>\r\nReferences: <0@x>\r\n")
        let fetch = FetchItem(sequence: 1, uid: 1, sections: ["HEADER": fields])
        let incoming = try #require(FolderSync.newMessage(fetch))
        try await store.insertMessages(folderID: folder.id, [incoming, .sample(uid: 2)])
        let id = try #require(try await store.rawID(folderID: folder.id, uid: 1))
        let message = try #require(try await store.message(id: id))
        #expect(message.messageID == "<1@x>")
        let context = try #require(message.replyContext)
        #expect(context.references == ["<0@x>"])
        #expect(context.replyTo.isEmpty)

        let oldID = try #require(try await store.rawID(folderID: folder.id, uid: 2))
        let old = try #require(try await store.message(id: oldID))
        #expect(old.replyContext == nil)
        try await store.saveReplyContext(context, for: old)
        #expect(try await store.message(id: oldID)?.replyContext == context)
        try await store.saveText(for: old, text: "原信", html: nil, state: .complete)
        #expect(try await store.body(messageID: oldID).text == "原信")
        try await store.resetFolder(id: folder.id, uidValidity: 18)
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 2)])
        #expect(try await store.rawID(folderID: folder.id, uid: 2) == oldID)
        await #expect(throws: MailError.messageNotFound) { try await store.saveReplyContext(context, for: old) }
        await #expect(throws: MailError.messageNotFound) {
            try await store.saveText(for: old, text: "延迟到达的原信", html: nil, state: .complete, attachments: [])
        }
        #expect(try await store.message(id: oldID)?.replyContext == nil)
        #expect(try await store.body(messageID: oldID).text == nil)
    }
}
