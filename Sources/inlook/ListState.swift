import Foundation
import MyMailCore

/// What a loaded list belongs to (spec 010 data-model.md ListKey).
struct ListKey: Equatable, Sendable {
    var scope: Scope
    var query: String
    var filter: MailFilter
    var pinsCollapsed: Bool
}

/// “Empty” may only be said about the list that was actually read (FR-1005).
enum ListPhase: Equatable {
    case loading, content, empty, failed

    static func of(current: ListKey, displayed: ListKey?, count: Int, failed: Bool) -> ListPhase {
        if count > 0 { return .content }
        if current != displayed { return .loading }
        return failed ? .failed : .empty
    }
}

/// The filter as the user picks it. Relative ranges are resolved when used, so “today” stays today after midnight.
struct ListFilter: Equatable {
    enum DateRange: Hashable {
        case today, week, month, year
        case custom(from: Date, through: Date)
    }

    var accountID: String?
    var dates: DateRange?
    var unreadOnly = false
    var attachmentsOnly = false

    var isActive: Bool { self != ListFilter() }

    func resolved(now: Date = .now, calendar: Calendar = .current) -> MailFilter {
        var out = MailFilter(accountID: accountID, unreadOnly: unreadOnly, attachmentsOnly: attachmentsOnly)
        func back(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now) ?? now }
        switch dates {
        case nil: break
        case .today: out.setDays(from: now, through: now, calendar: calendar)
        case .week: out.setDays(from: back(6), through: now, calendar: calendar)
        case .month: out.setDays(from: back(29), through: now, calendar: calendar)
        case .year: out.setDays(from: calendar.dateInterval(of: .year, for: now)?.start ?? now, through: now, calendar: calendar)
        case .custom(let from, let through): out.setDays(from: from, through: through, calendar: calendar)
        }
        return out
    }
}
