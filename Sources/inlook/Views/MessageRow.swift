import SwiftUI
import MyMailCore

enum ListDate {
    /// 今天 14:32 / 昨天 / 12月3日 / 2024/12/3 (contracts/ui.md 邮件列表).
    static func format(_ date: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
        if cal.isDateInYesterday(date) { return "昨天" }
        let c = cal.dateComponents([.year, .month, .day], from: date)
        if cal.component(.year, from: now) == c.year { return "\(c.month ?? 0)月\(c.day ?? 0)日" }
        return "\(c.year ?? 0)/\(c.month ?? 0)/\(c.day ?? 0)"
    }
}

struct MessageRow: View {
    let message: MessageSummary
    var accountLabel: String?

    private var who: String {
        if message.folderRole == .sent {
            let to = message.toDisplay.split(separator: ",").first.map(String.init) ?? message.toDisplay
            let name = HeaderDecodingDisplay.name(of: to)
            return "致：\(name.isEmpty ? "（无收件人）" : name)"
        }
        return message.senderDisplay.isEmpty ? "（未知发件人）" : message.senderDisplay
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(message.seen ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(who)
                        .fontWeight(message.seen ? .regular : .semibold)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if message.hasAttachments {
                        Image(systemName: "paperclip").foregroundStyle(.secondary).imageScale(.small)
                    }
                    Text(ListDate.format(message.date)).font(.caption).foregroundStyle(.secondary)
                }
                Text(message.subject.isEmpty ? "（无主题）" : message.subject)
                    .font(.callout)
                    .lineLimit(1)
                if !message.snippet.isEmpty {
                    Text(message.snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let accountLabel {
                    Text(accountLabel).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// Shows the name part of `Name <addr>` (or the address when there is no name).
enum HeaderDecodingDisplay {
    static func name(of address: String) -> String {
        let s = address.trimmingCharacters(in: .whitespaces)
        if let lt = s.firstIndex(of: "<") {
            let n = s[..<lt].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if !n.isEmpty { return n }
            return s[s.index(after: lt)...].trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        }
        return s
    }
}
