import Foundation
import Testing
@testable import MyMailCore

/// SC-003: with 100,000 messages stored locally, the first page of results appears within 300 ms (p95).
@Suite("搜索性能", .serialized)
struct SearchPerformanceTests {
    static let messageCount = 100_000

    private static let words = [
        "报销", "报销单", "发票", "发票号", "项目", "周报", "会议", "预算", "合同", "客户", "审批", "进度", "上线", "测试", "版本", "需求", "设计",
        "invoice", "report", "meeting", "budget", "release", "project", "customer", "review", "deadline", "update",
    ]

    @Test func firstPageWithin300msAt100kMessages() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        let account = try AccountDraft(email: "perf@example.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        let inbox = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        var rng = SplitMix64(seed: 100_000)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let started = ContinuousClock.now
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
                                          to: "perf@example.com", cc: "", subject: phrase(4), seen: true, size: 2000,
                                          layout: MessageLayout(textParts: [], attachments: []), contentType: "text/plain"))
                texts[UInt32(uid)] = phrase(60)
            }
            try await store.insertMessages(folderID: inbox.id, headers)
            let ids = try await store.idsForUIDs(folderID: inbox.id, Array(texts.keys))
            try await store.saveTexts(ids.map { (messageID: $0.value, text: texts[$0.key], html: nil, state: BodyState.complete) })
        }
        let pinIDs = try await store.idsForUIDs(folderID: inbox.id, Array(1...1000).map(UInt32.init))
        for id in pinIDs.values { try await store.setPinned(id, true) }
        print("100k 封合成邮件写入耗时：\(ContinuousClock.now - started)")

        for query in ["报销单", "发票", "invoice", "报销 发票", "budget 项目", "发件人42", "user42@example.com", "deadline", "42", "zz"] {
            var samples: [Duration] = []
            for _ in 0..<20 {
                let t0 = ContinuousClock.now
                let page = try await store.page(scope: .allInboxes, query: query, offset: 0, limit: 200)
                samples.append(ContinuousClock.now - t0)
                if query != "zz" { #expect(!page.items.isEmpty, "「\(query)」应有结果") }
            }
            samples.sort()
            let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
            print("查询「\(query)」 p95 = \(p95)")
            #expect(p95 < .milliseconds(300), "「\(query)」p95 = \(p95)")
        }

        // Spec 010 SC-1004. Every message is read and has no attachment, so those two scan everything: the worst case.
        var early = MailFilter()
        early.setDays(from: base, through: base.addingTimeInterval(3 * 86_400))
        var unreadEarly = early
        unreadEarly.unreadOnly = true
        for (name, filter, query, found) in [
            ("日期", early, "", true), ("日期+关键词", early, "报销单", true), ("日期+短词", early, "42", true),
            ("账号", MailFilter(accountID: account.id), "", true), ("未读", MailFilter(unreadOnly: true), "", false),
            ("附件", MailFilter(attachmentsOnly: true), "", false), ("附件+关键词", MailFilter(attachmentsOnly: true), "发票", false),
            ("日期+未读", unreadEarly, "invoice", false),
        ] {
            var samples: [Duration] = []
            for _ in 0..<20 {
                let t0 = ContinuousClock.now
                let page = try await store.page(scope: .allInboxes, query: query, offset: 0, limit: 200, filter: filter)
                samples.append(ContinuousClock.now - t0)
                #expect(page.items.isEmpty != found, "筛选「\(name)」")
            }
            samples.sort()
            let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
            print("筛选「\(name)」 p95 = \(p95)")
            #expect(p95 < .milliseconds(300), "筛选「\(name)」p95 = \(p95)")
        }
    }
}
