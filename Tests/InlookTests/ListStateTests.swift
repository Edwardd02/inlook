import Foundation
import Testing
import MyMailCore
@testable import inlook

@Suite("列表状态与筛选")
struct ListStateTests {
    private func key(_ scope: Scope = .allInboxes, _ query: String = "", _ filter: MailFilter = .init()) -> ListKey {
        ListKey(scope: scope, query: query, filter: filter, pinsCollapsed: false)
    }

    @Test func emptyIsOnlySaidAboutTheListThatWasRead() {
        let primary = key(), other = key(.other(nil))
        #expect(ListPhase.of(current: primary, displayed: nil, count: 0, failed: false) == .loading)
        #expect(ListPhase.of(current: other, displayed: primary, count: 0, failed: false) == .loading)
        #expect(ListPhase.of(current: key(.allInboxes, "a"), displayed: primary, count: 0, failed: false) == .loading)
        #expect(ListPhase.of(current: key(.allInboxes, "", .init(unreadOnly: true)), displayed: primary, count: 0, failed: false) == .loading)
        #expect(ListPhase.of(current: other, displayed: other, count: 0, failed: false) == .empty)
        #expect(ListPhase.of(current: other, displayed: other, count: 0, failed: true) == .failed)
        #expect(ListPhase.of(current: other, displayed: other, count: 3, failed: false) == .content)
    }

    @Test func relativeRangesAreWholeLocalDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 15)))
        func days(_ r: ListFilter.DateRange) -> (DateComponents, DateComponents) {
            let f = ListFilter(dates: r).resolved(now: now, calendar: calendar)
            return (calendar.dateComponents([.month, .day, .hour], from: f.since!), calendar.dateComponents([.month, .day, .hour], from: f.before!))
        }
        let end = DateComponents(month: 3, day: 6, hour: 0)
        #expect(days(.today) == (DateComponents(month: 3, day: 5, hour: 0), end))
        #expect(days(.week) == (DateComponents(month: 2, day: 27, hour: 0), end))
        #expect(days(.month) == (DateComponents(month: 2, day: 4, hour: 0), end))
        #expect(days(.year) == (DateComponents(month: 1, day: 1, hour: 0), end))
        #expect(!ListFilter().isActive && ListFilter().resolved().isEmpty)
    }

    /// Switching views, with real queries behind it, never passes through “empty” when there is mail (SC-1002),
    /// also while sync keeps asking for reloads.
    @MainActor @Test func switchingNeverClaimsEmpty() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = try MailService(directory: dir)
        let model = AppModel(service: service)
        model.reload()
        #expect(model.listPhase == .loading)
        for _ in 0..<200 where model.listPhase == .loading { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.listPhase == .empty)
        model.category = .other
        model.categoryChanged()
        #expect(model.listPhase == .loading)
        for _ in 0..<200 where model.listPhase == .loading {
            model.reload() // must not restart the query that is running
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(model.listPhase == .empty)
        model.filter.unreadOnly = true
        #expect(model.listPhase == .loading)
    }
}
