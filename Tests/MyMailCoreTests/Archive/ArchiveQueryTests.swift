import Foundation
import Testing
@testable import MyMailCore

@Suite("存档范围与搜索")
struct ArchiveQueryTests {
    @Test func scopesAndUnifiedSearch() async throws {
        let h = try ArchiveHarness()
        h.server.addMessage(MessageSpec(subject: "日常 论文", date: Date(timeIntervalSince1970: 1_700_000_000)))
        let daily = try await h.harness.addAccount(h.server)
        await h.service.syncNow(daily.id)
        let id = try await h.service.importTestArchive([
            ("收件箱", ArchiveFixtures.message(subject: "存档 论文", id: "1@x", date: "Mon, 1 Jun 2020 10:00:00 +0000")),
            ("收件箱/项目", ArchiveFixtures.message(subject: "项目 进度", id: "2@x", date: "Tue, 2 Jun 2020 10:00:00 +0000")),
        ])
        let folders = await h.service.archiveFolders(accountID: id)
        let project = try #require(folders.first { $0.name == "项目" })

        #expect(try await h.messages(id).count == 2)
        let inFolder = try await h.store.page(scope: .archiveFolder(id, project.id), query: "", offset: 0, limit: 50).items
        #expect(inFolder.map(\.subject) == ["项目 进度"])

        // Browsing 全部收件箱 leaves archives out; searching it brings them in, newest first.
        let browse = try await h.store.page(scope: .allInboxes, query: "", offset: 0, limit: 50).items
        #expect(browse.map(\.subject) == ["日常 论文"])
        let search = try await h.store.page(scope: .allInboxes, query: "论文", offset: 0, limit: 50).items
        #expect(search.map(\.subject) == ["日常 论文", "存档 论文"])
        #expect(search.last?.folderRole == .archive && search.last?.accountID == id)

        // Searching inside the archive stays in the archive.
        let inArchive = try await h.store.page(scope: .archive(id), query: "论文", offset: 0, limit: 50).items
        #expect(inArchive.map(\.subject) == ["存档 论文"])
        // The daily account's own scopes never include archive mail.
        let dailyInbox = try await h.store.page(scope: .folder(daily.id, .inbox), query: "论文", offset: 0, limit: 50).items
        #expect(dailyInbox.map(\.subject) == ["日常 论文"])
    }
}
