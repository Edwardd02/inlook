import Foundation
import Testing
@testable import MyMailCore

/// SC-901 import speed and SC-905 search speed with archives present (spec 009).
@Suite("存档性能", .serialized)
struct ArchivePerformanceTests {
    static let olmCount = 5_000

    private static func p95(_ samples: [Duration]) -> Duration {
        samples.sorted()[Int(Double(samples.count - 1) * 0.95)]
    }

    @Test func olmImportSpeedAndSearchDuringImport() async throws {
        let h = try ArchiveHarness()
        let words = ["论文", "答辩", "课程", "作业", "通知", "会议", "invoice", "report", "meeting", "project"]
        let pdf = Array(repeating: UInt8(0x25), count: 20_000)
        var mails: [ArchiveFixtures.OLMMail] = []
        for i in 0..<Self.olmCount {
            var m = ArchiveFixtures.OLMMail(folders: ["Inbox", "第\(i % 20)组"], subject: "\(words[i % words.count]) 第\(i)封", messageID: "<p\(i)@school.edu>")
            m.text = (0..<80).map { words[($0 * 7 + i) % words.count] }.joined(separator: " ")
            if i % 5 == 0 { m.attachments = [("附件\(i).pdf", "application/pdf", "", pdf)] }
            mails.append(m)
        }
        let url = try ArchiveFixtures.makeOLM(at: h.file("perf.olm"), mailboxes: [("me@school.edu", mails)])
        let scan = try await h.service.scanArchive([url])
        let started = ContinuousClock.now
        let id = try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: "性能")))[0]

        // Searching while the import runs stays fast.
        var during: [Duration] = []
        while await h.latestImport(id)?.state == .running, during.count < 40 {
            let t = ContinuousClock.now
            _ = try await h.store.page(scope: .allInboxes, query: words[during.count % words.count], offset: 0, limit: 50)
            during.append(ContinuousClock.now - t)
            try await Task.sleep(for: .milliseconds(20))
        }
        await h.service.waitForArchiveImports()
        let elapsed = ContinuousClock.now - started
        let job = try #require(await h.latestImport(id))
        #expect(job.imported == Self.olmCount)
        let rate = Double(Self.olmCount) / (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        print("archive import: \(Int(rate)) messages/s, search during import p95 \(during.isEmpty ? .zero : Self.p95(during))")
        #expect(rate >= 25)
        if !during.isEmpty { #expect(Self.p95(during) < .milliseconds(300)) }

        var after: [Duration] = []
        for i in 0..<40 {
            let t = ContinuousClock.now
            _ = try await h.store.page(scope: .allInboxes, query: words[i % words.count], offset: 0, limit: 50)
            after.append(ContinuousClock.now - t)
        }
        print("search after import p95 \(Self.p95(after))")
        #expect(Self.p95(after) < .milliseconds(300))
    }
}
