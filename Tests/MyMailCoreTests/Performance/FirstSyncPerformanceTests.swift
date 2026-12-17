import Foundation
import Testing
@testable import MyMailCore

struct FirstSyncPerformanceTests {
    /// SC-010. Stop the server at the second text batch to ensure the first 50 are readable offline.
    @Test func firstFiftyAreReadableBeforeHistoryAt50k() async throws {
        let server = FakeIMAPServer(options: .init(dropOnMatch: "BODY.PEEK[1]<", dropAfterMatches: 1))
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        server.addMessages(count: 50_000) { n in
            MessageSpec(subject: "主题 \(n)", date: base.addingTimeInterval(Double(n)), text: "内容 \(n)")
        }
        let h = try ServiceHarness(server)
        let start = ContinuousClock.now
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let folder = try await h.folder(account, .inbox)
        #expect(folder.phase == .backfilling)
        #expect(folder.serverCount == 50_000)
        #expect(try await h.store.messageCount(folderID: folder.id) == 200)
        server.options = .init(refuseConnections: true)
        let firstPage = try await h.inboxPage(limit: 50)
        #expect(firstPage.count == 50)
        for (index, item) in firstPage.enumerated() {
            let message = try await h.service.message(item.id)
            #expect(message.text == "内容 \(50_000 - index)")
        }
        let elapsed = ContinuousClock.now - start
        print("模拟 5 万封邮箱添加到离线读完前 50 封耗时 \(elapsed)")
        #expect(elapsed < .seconds(15))
    }
}
