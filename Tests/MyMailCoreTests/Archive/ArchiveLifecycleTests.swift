import Foundation
import Testing
@testable import MyMailCore

@Suite("存档生命周期")
struct ArchiveLifecycleTests {
    func folder(_ h: ArchiveHarness, _ name: String, _ range: Range<Int>) throws -> URL {
        let dir = h.file(name)
        for i in range {
            try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "第\(i)封", id: "m\(i)@x").utf8),
                                      to: dir.appendingPathComponent("收件箱/\(i).eml"))
        }
        return dir
    }

    @Test func overlappingSourcesHaveNoDuplicatesOrGaps() async throws {
        let h = try ArchiveHarness()
        let a = try folder(h, "导出", 0..<100)
        let id = try await h.importArchive([a])
        // A second export that shares 30 messages; same top folder name, so the same folders.
        let b = h.file("第二次/导出")
        for i in 70..<170 {
            try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "第\(i)封", id: "m\(i)@x").utf8),
                                      to: b.appendingPathComponent("收件箱/\(i).eml"))
        }
        try await h.importArchive([b], into: id)
        let job = try #require(await h.latestImport(id))
        #expect(job.imported == 70 && job.duplicates == 30)
        let subjects = Set(try await h.messages(id).map(\.subject))
        #expect(subjects.count == 170 && subjects == Set((0..<170).map { "第\($0)封" }))
    }

    @Test func failuresCanBeSavedAndCleared() async throws {
        let h = try ArchiveHarness()
        let dir = try folder(h, "杂", 0..<3)
        try ArchiveFixtures.write(Array("坏掉的内容".utf8), to: dir.appendingPathComponent("收件箱/bad.eml"))
        let id = try await h.importArchive([dir])
        let job = try #require(await h.latestImport(id))
        let failure = try #require(await h.service.archiveFailures(importID: job.id).first)
        #expect(try await h.service.archiveFailureContent(failure) == Array("坏掉的内容".utf8))
        try await h.service.clearArchiveFailures(importID: job.id)
        #expect(await h.service.archiveFailures(importID: job.id).isEmpty)
        #expect(await h.latestImport(id)?.failed == 1) // the counts stay
    }

    @Test func deletingAnArchiveRemovesOnlyItsOwnData() async throws {
        let h = try ArchiveHarness()
        h.server.addMessage(MessageSpec(subject: "日常"))
        let daily = try await h.harness.addAccount(h.server)
        await h.service.syncNow(daily.id)
        let source = try folder(h, "旧", 0..<20)
        let keep = try await h.importArchive([source], name: "保留")
        let gone = try await h.importArchive([try folder(h, "另一个", 100..<110)], name: "删除")
        try await h.service.setAIAccount(gone, open: true)
        await h.service.deleteArchive(gone)

        #expect(await h.service.accounts().contains { $0.id == gone } == false)
        #expect(h.service.archiveBlobs.storedBlobs(account: gone).isEmpty)
        #expect(await h.service.archiveImports(accountID: gone).isEmpty)
        #expect(!(await h.service.aiAccessSettings().accounts.contains(gone)))
        #expect(try await h.messages(keep).count == 20)
        #expect(try await h.harness.inboxPage().map(\.subject) == ["日常"])
        // The user's files are untouched.
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent("收件箱/0.eml").path))
    }

    @Test func deletingDuringAnImportStopsItFirst() async throws {
        let h = try ArchiveHarness()
        let dir = try folder(h, "大", 0..<2000)
        let scan = try await h.service.scanArchive([dir])
        let id = try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: "大")))[0]
        try await Task.sleep(for: .milliseconds(100))
        await h.service.deleteArchive(id)
        await h.service.waitForArchiveImports()
        #expect(await h.service.accounts().isEmpty)
        #expect(try await h.store.rowCount("message") == 0)
        #expect(h.service.archiveBlobs.storedBlobs(account: id).isEmpty)
    }
}
