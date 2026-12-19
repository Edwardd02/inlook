import Foundation
import Testing
@testable import MyMailCore

@Suite(".eml 来源")
struct EMLSourceTests {
    @Test func directoryMapsToFolders() async throws {
        let h = try ArchiveHarness()
        let root = h.file("我的邮件")
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "顶层", id: "1@x").utf8), to: root.appendingPathComponent("a.EML"))
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "子", id: "2@x").utf8), to: root.appendingPathComponent("课程/b.eml"))
        try ArchiveFixtures.write(ArchiveFixtures.mbox([ArchiveFixtures.message(subject: "盒", id: "3@x")]), to: root.appendingPathComponent("课程/旧.mbox"))
        try ArchiveFixtures.write(Array("x".utf8), to: root.appendingPathComponent(".hidden.eml"))
        try ArchiveFixtures.write(Array("x".utf8), to: root.appendingPathComponent(".DS_Store"))
        let id = try await h.importArchive([root])
        #expect(await h.folderPaths(id) == ["我的邮件": 1, "我的邮件/课程": 1, "我的邮件/课程/旧": 1])
        let job = try #require(await h.latestImport(id))
        #expect(job.imported == 3 && job.failed == 0)
    }

    @Test func looseFilesGoToTheChosenFolder() async throws {
        let h = try ArchiveHarness()
        let a = try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "a", id: "a@x").utf8), to: h.file("a.eml"))
        let b = try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "b", id: "b@x").utf8), to: h.file("b.eml"))
        let scan = try await h.service.scanArchive([a, b])
        #expect(scan.looseFiles && scan.messageCount == 2)
        let id = try await h.importArchive([a, b])
        #expect(await h.folderPaths(id) == ["导入的邮件": 2])
        let c = try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "c", id: "c@x").utf8), to: h.file("c.eml"))
        try await h.importArchive([c], into: id, folder: ["拖进来的"])
        #expect(await h.folderPaths(id) == ["导入的邮件": 2, "拖进来的": 1])
    }

    @Test func badFilesFailAndModificationTimeIsTheLastFallback() async throws {
        let h = try ArchiveHarness()
        let root = h.file("杂")
        try ArchiveFixtures.write(Array("just some text".utf8), to: root.appendingPathComponent("not-mail.eml"))
        let noDate = try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "无日期", id: "n@x", date: nil).utf8),
                                               to: root.appendingPathComponent("nodate.eml"))
        let modified = Date(timeIntervalSince1970: 1_300_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: noDate.path)
        let id = try await h.importArchive([root])
        let job = try #require(await h.latestImport(id))
        #expect(job.imported == 1 && job.failed == 1 && job.dateUncertain == 1)
        #expect(await h.service.archiveFailures(importID: job.id).first?.reason == .unreadable)
        #expect(try await h.messages(id).first?.date == modified)
    }

    @Test func oversizedMessageIsReportedTooLarge() throws {
        let dir = makeTempDirectory()
        let url = dir.appendingPathComponent("huge.eml")
        FileManager.default.createFile(atPath: url.path, contents: Data("Subject: big\r\n\r\n".utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(archiveMaxMessageBytes) + 1)
        try handle.close()
        let source = try ArchiveSources.open([url])
        var cursor = try source.cursor(from: 0, options: ArchiveImportOptions())
        let item = try #require(try cursor.next())
        guard case .failure(let reason, _, _) = item.content else { Issue.record("expected a failure"); return }
        #expect(reason == .tooLarge)
    }
}
