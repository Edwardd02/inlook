import Foundation
import Testing
@testable import MyMailCore

@Suite("存档导入管线")
struct ArchiveImporterTests {
    func emlFolder(_ h: ArchiveHarness, name: String = "旧邮件", count: Int, start: Int = 0, broken: Int = 0) throws -> URL {
        let dir = h.file(name)
        for i in start..<(start + count) {
            try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "第\(i)封", id: "m\(i)@x.com").utf8),
                                      to: dir.appendingPathComponent("收件箱/\(String(format: "%05d", i)).eml"))
        }
        for i in 0..<broken {
            try ArchiveFixtures.write(Array("这不是邮件".utf8), to: dir.appendingPathComponent("收件箱/zz-broken-\(i).eml"))
        }
        return dir
    }

    @Test func countsAddUpAndReimportAddsNothing() async throws {
        let h = try ArchiveHarness()
        let dir = try emlFolder(h, count: 30, broken: 2)
        let id = try await h.importArchive([dir])
        let first = try #require(await h.latestImport(id))
        #expect(first.state == .completed)
        #expect(first.imported == 30 && first.failed == 2 && first.duplicates == 0)
        #expect(first.imported + first.duplicates + first.skippedNonMail + first.failed == first.processed)
        #expect(await h.service.archiveFailures(importID: first.id).map(\.reason) == [.unreadable, .unreadable])
        #expect(try await h.messages(id).count == 30)

        try await h.importArchive([dir], into: id)
        let second = try #require(await h.latestImport(id))
        #expect(second.imported == 0 && second.duplicates == 30)
        #expect(try await h.messages(id).count == 30)
    }

    @Test func sameMessageInTwoFoldersSharesOneOriginal() async throws {
        let h = try ArchiveHarness()
        let dir = h.file("两处")
        let raw = Array(ArchiveFixtures.message(subject: "同一封", id: "same@x.com").utf8)
        try ArchiveFixtures.write(raw, to: dir.appendingPathComponent("收件箱/a.eml"))
        try ArchiveFixtures.write(raw, to: dir.appendingPathComponent("项目/a.eml"))
        let id = try await h.importArchive([dir])
        #expect(try await h.messages(id).count == 2)
        #expect(h.service.archiveBlobs.storedBlobs(account: id).count == 1)
        #expect(await h.folderPaths(id) == ["两处": 0, "两处/收件箱": 1, "两处/项目": 1])
    }

    @Test func importedMailIsCompleteAndKeepsReadState() async throws {
        let h = try ArchiveHarness()
        let dir = h.file("状态")
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "未读", id: "u@x", extraHeaders: ["Status: O"]).utf8),
                                  to: dir.appendingPathComponent("u.eml"))
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "已读并标记", id: "r@x", extraHeaders: ["Status: RO", "X-Status: F"]).utf8),
                                  to: dir.appendingPathComponent("r.eml"))
        let id = try await h.importArchive([dir])
        let list = try await h.messages(id)
        let unread = try #require(list.first { $0.subject == "未读" })
        let read = try #require(list.first { $0.subject == "已读并标记" })
        #expect(!unread.seen && read.seen)
        #expect(read.pinnedAt != nil && unread.pinnedAt == nil)
        let stored = try #require(try await h.store.message(id: read.id))
        #expect(stored.bodyState == .complete)
        #expect(try await h.store.folder(id: stored.folderID)?.phase == .complete)
    }

    @Test func cancelStopsQuicklyAndResumeFinishesWithoutDuplicates() async throws {
        let h = try ArchiveHarness()
        let dir = try emlFolder(h, count: 2500)
        let scan = try await h.service.scanArchive([dir])
        let id = try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: "大存档")))[0]
        try await Task.sleep(for: .milliseconds(150))
        let job = try #require(await h.latestImport(id))
        let asked = Date()
        await h.service.cancelArchiveImport(job.id)
        await h.service.waitForArchiveImports()
        #expect(Date().timeIntervalSince(asked) < 5)
        let cancelled = try #require(await h.latestImport(id))
        #expect(cancelled.state == .cancelled)
        #expect(cancelled.imported < 2500)
        try await h.service.resumeArchiveImport(job.id)
        await h.service.waitForArchiveImports()
        let done = try #require(await h.latestImport(id))
        #expect(done.state == .completed)
        #expect(try await h.messages(id).count == 2500)
    }

    @Test func interruptedJobIsMarkedAtLaunchAndCanContinue() async throws {
        let h = try ArchiveHarness()
        let dir = try emlFolder(h, count: 40)
        let id = try await h.importArchive([dir])
        let job = try #require(await h.latestImport(id))
        // Pretend the app died during the job: still running, position lost, a stray original on disk.
        let db = try SQLiteDatabase(path: h.store.path)
        try db.run("UPDATE archive_import SET state = 'running', resume_after = 0 WHERE id = ?", [.int(job.id)])
        _ = try h.service.archiveBlobs.write(Array("孤儿".utf8), account: id)
        let reopened = try MailService(directory: h.directory, cacheDirectory: h.directory.appendingPathComponent("Cache"),
                                       environment: MailEnvironment(transportFactory: h.server.transportFactory(), credentials: InMemoryCredentialStore()))
        let interrupted = try #require(await reopened.archiveImports(accountID: id).first)
        #expect(interrupted.state == .interrupted)
        try await reopened.resumeArchiveImport(job.id)
        await reopened.waitForArchiveImports()
        let done = try #require(await reopened.archiveImports(accountID: id).first)
        #expect(done.state == .completed)
        #expect(try await reopened.store.archiveMessageCount(accountID: id) == 40)
        #expect(reopened.archiveBlobs.storedBlobs(account: id).count == 40)
    }

    @Test func lowDiskPausesAndBlocksStart() async throws {
        let free = LockedValue<Int64>(Int64.max)
        let h = try ArchiveHarness(disk: { _ in free.value })
        let dir = try emlFolder(h, count: 20)
        let scan = try await h.service.scanArchive([dir])
        free.value = scan.bytesNeeded + archiveSpaceMargin - 1
        await #expect(throws: ArchiveSourceError.self) {
            try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: "x")))
        }
        free.value = Int64.max
        let id = try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: "x")))[0]
        free.value = 100 // the disk fills up while importing
        await h.service.waitForArchiveImports()
        let paused = try #require(await h.latestImport(id))
        #expect(paused.state == .pausedDisk && paused.error != nil)
        free.value = Int64.max
        try await h.service.resumeArchiveImport(paused.id)
        await h.service.waitForArchiveImports()
        #expect(try await h.messages(id).count == 20)
    }

    @Test func missingSourceFailsAndKeepsWhatWasImported() async throws {
        let h = try ArchiveHarness()
        let dir = try emlFolder(h, count: 5)
        let id = try await h.importArchive([dir])
        let job = try #require(await h.latestImport(id))
        let db = try SQLiteDatabase(path: h.store.path)
        try db.run("UPDATE archive_import SET state = 'cancelled' WHERE id = ?", [.int(job.id)])
        try FileManager.default.removeItem(at: dir)
        await #expect(throws: ArchiveSourceError.missing) { try await h.service.resumeArchiveImport(job.id) }
        #expect(try await h.messages(id).count == 5)
    }

    @Test func jobsRunOneAtATimeInOrder() async throws {
        let h = try ArchiveHarness()
        let a = try emlFolder(h, name: "甲", count: 50)
        let b = try emlFolder(h, name: "乙", count: 50, start: 100)
        let sa = try await h.service.scanArchive([a]), sb = try await h.service.scanArchive([b])
        let ida = try await h.service.startArchiveImport(ArchiveImportRequest(scan: sa, target: .newArchive(name: "甲")))[0]
        let idb = try await h.service.startArchiveImport(ArchiveImportRequest(scan: sb, target: .newArchive(name: "乙")))[0]
        await h.service.waitForArchiveImports()
        let ja = try #require(await h.latestImport(ida)), jb = try #require(await h.latestImport(idb))
        #expect(ja.state == .completed && jb.state == .completed)
        #expect(try #require(ja.finishedAt) <= jb.startedAt.addingTimeInterval(60))
        let ma = try await h.messages(ida), mb = try await h.messages(idb)
        #expect(ma.count == 50 && mb.count == 50)
    }
}

/// A value shared with `@Sendable` closures in tests.
final class LockedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
