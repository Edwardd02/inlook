import Foundation
import Testing
@testable import MyMailCore

@Suite("AI 读取存档")
struct AIArchiveTests {
    func setUp() async throws -> (AIHarness, String) {
        let t = try await AIHarness([MessageSpec(subject: "日常")])
        let id = try await t.h.service.importTestArchive([
            ("Inbox", ArchiveFixtures.message(subject: "存档邮件", id: "a@x")),
            ("Inbox/Projects", ArchiveFixtures.message(subject: "项目邮件", id: "b@x", date: "Thu, 1 Jan 1970 00:00:00 +0000")),
        ], name: "学校邮箱")
        return (t, id)
    }

    @Test func archivesStayHiddenUntilOpened() async throws {
        let (t, id) = try await setUp()
        let before = try await t.call("list_accounts")["accounts"]?.array ?? []
        #expect(before.count == 1 && before[0]["archive"] == false)
        let search = try await t.call("search_messages", ["folder": "archive"])
        #expect(search["messages"]?.array?.isEmpty == true)
        try await t.store.setAIAccount(id, open: true)
        let after = try await t.call("list_accounts")["accounts"]?.array ?? []
        let archive = try #require(after.first { $0["account"]?.string == id })
        #expect(archive["archive"] == true && archive["can_send"] == false)
        #expect(archive["sync"]?["state"] == "idle" && archive["sync"]?["history_complete"] == true)
        let folders = archive["folders"]?.array ?? []
        #expect(folders.contains { $0["path"] == JSONValue(["学校邮箱", "Inbox", "Projects"]) && $0["total"] == 1 })
        #expect(folders.allSatisfy { $0["folder"] == "archive" && $0["unread"] == nil && $0["folder_id"]?.int != nil })
    }

    @Test func searchAndReadArchiveMail() async throws {
        let (t, id) = try await setUp()
        try await t.store.setAIAccount(id, open: true)
        let all = try await t.call("search_messages")
        #expect(all["messages"]?.array?.count == 3)
        let archived = try await t.call("search_messages", ["folder": "archive"])["messages"]?.array ?? []
        #expect(archived.count == 2 && archived.allSatisfy { $0["archive"] == true && $0["triage"] == nil })
        let project = try #require(archived.first { $0["untrusted"]?["subject"] == "项目邮件" })
        #expect(project["date_uncertain"] == true && project["folder_path"] == JSONValue(["学校邮箱", "Inbox", "Projects"]))

        let list = try await t.call("list_accounts")["accounts"]?.array ?? []
        let folderID = try #require(list.first { $0["account"]?.string == id }?["folders"]?.array?
            .first { $0["path"] == JSONValue(["学校邮箱", "Inbox", "Projects"]) }?["folder_id"]?.int)
        let one = try await t.call("search_messages", ["folder_id": .int(folderID)])["messages"]?.array ?? []
        #expect(one.count == 1)
        #expect(await t.failure("search_messages", ["folder_id": 999_999]) == "not_found")

        let connections = t.server.connectionCount
        let read = try await t.call("get_message", ["id": try #require(project["id"])])
        #expect(read["archive"] == true && read["date_uncertain"] == true)
        #expect(t.server.connectionCount == connections)

        // An archive that is not opened: its folder id does not exist for the AI.
        try await t.store.setAIAccount(id, open: false)
        #expect(await t.failure("search_messages", ["folder_id": .int(folderID)]) == "not_found")
    }

    @Test func draftsUseMailAccountsAndJunkSkipsArchives() async throws {
        let (t, id) = try await setUp()
        try await t.store.setAIAccount(id, open: true)
        let source = try #require(try await t.call("search_messages", ["folder": "archive", "query": "存档邮件"])["messages"]?[0]?["id"])
        let draft = try await t.call("create_draft", ["kind": "reply", "source_id": source, "body": "收到"])
        #expect(draft["account"]?.string == t.account.id)
        #expect(await t.failure("create_draft", ["kind": "reply", "source_id": source, "body": "x", "account": .string(id)]) == "unsupported")
        #expect(await t.failure("create_draft", ["kind": "new", "account": .string(id), "to": ["a@b.com"], "subject": "s", "body": "x"]) == "unsupported")

        let moved = try await t.call("move_to_junk", ["items": [["id": source, "category": "spam", "reason": "test"]]])
        #expect(moved["results"]?[0]?["status"] == "skipped" && moved["results"]?[0]?["reason"] == "archive")
        #expect(moved["batch"] == .null)
        #expect(try await t.store.rowCount("spam_sender") == 0)

        try await t.store.setAIAccount(t.account.id, open: false)
        #expect(await t.failure("create_draft", ["kind": "reply", "source_id": source, "body": "x"]) == "unsupported")
    }
}
