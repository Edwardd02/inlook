import Foundation
import Testing
@testable import MyMailCore

/// SC-805: with 100,000 messages, the AI's first page arrives within 1 s,
/// and the interface's own search stays within 300 ms while AI queries run.
@Suite("AI 查询性能", .serialized)
struct AIQueryPerformanceTests {
    static let messageCount = 100_000
    private static let words = ["报销", "发票", "项目", "周报", "会议", "预算", "合同", "客户", "审批", "上线",
                                "invoice", "report", "meeting", "budget", "release", "promo", "sale", "newsletter"]

    @Test func aiFirstPageWithin1sWhileInterfaceStaysFast() async throws {
        let dir = makeTempDirectory()
        let store = try MailStore(directory: dir)
        let account = try AccountDraft(email: "perf@example.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        let inbox = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        var rng = SplitMix64(seed: 805)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let batch = 5_000
        for start in stride(from: 1, through: Self.messageCount, by: batch) {
            var headers: [NewMessage] = []
            var texts: [UInt32: String] = [:]
            for uid in start..<min(start + batch, Self.messageCount + 1) {
                func phrase(_ n: Int) -> String {
                    (0..<n).map { _ in Self.words[Int.random(in: 0..<Self.words.count, using: &rng)] }.joined(separator: " ")
                }
                headers.append(NewMessage(uid: UInt32(uid), messageID: nil, date: base.addingTimeInterval(Double(uid) * 300),
                                          fromName: "发件人\(uid % 500)", fromAddress: "user\(uid % 500)@example.com",
                                          to: "perf@example.com", cc: "", subject: phrase(4), seen: uid % 3 != 0, size: 2000,
                                          layout: MessageLayout(textParts: [], attachments: []), contentType: "text/plain"))
                texts[UInt32(uid)] = phrase(40)
            }
            try await store.insertMessages(folderID: inbox.id, headers)
            let ids = try await store.idsForUIDs(folderID: inbox.id, Array(texts.keys))
            try await store.saveTexts(ids.map { (messageID: $0.value, text: texts[$0.key], html: nil, state: BodyState.complete) })
        }
        let reader = try AIMailReader(path: store.path)
        let since = base.addingTimeInterval(Double(Self.messageCount - 2_000) * 300)
        let queries: [AISearchQuery] = [
            AISearchQuery(accounts: [account.id], limit: 50),
            AISearchQuery(accounts: [account.id], query: "发票", limit: 50),
            AISearchQuery(accounts: [account.id], query: "promo sale", folder: .inbox, unread: true, limit: 50),
            AISearchQuery(accounts: [account.id], from: "user42", limit: 50),
            AISearchQuery(accounts: [account.id], since: since, limit: 50),
            AISearchQuery(accounts: [account.id], query: "zz", limit: 50),
        ]

        // AI queries keep running in the background while the interface searches.
        let running = Task {
            var worst: Duration = .zero
            for _ in 0..<3 {
                for q in queries {
                    let t0 = ContinuousClock.now
                    let r = try await reader.search(q)
                    worst = max(worst, ContinuousClock.now - t0)
                    if q.query != "zz" { #expect(!r.rows.isEmpty) }
                }
            }
            return worst
        }
        var samples: [Duration] = []
        for query in ["发票", "budget 项目", "发件人42", "invoice"] {
            for _ in 0..<10 {
                let t0 = ContinuousClock.now
                _ = try await store.page(scope: .allInboxes, query: query, offset: 0, limit: 200)
                samples.append(ContinuousClock.now - t0)
            }
        }
        let worstAI = try await running.value
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("AI 查询最慢 \(worstAI)，界面搜索 p95 \(p95)")
        #expect(worstAI < .seconds(1), "AI 第一页最慢 \(worstAI)")
        #expect(p95 < .milliseconds(300), "界面搜索 p95 = \(p95)")
    }
}
