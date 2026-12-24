import SwiftUI
import MyMailCore

enum ListDate {
    /// 今天 14:32 / 昨天 / 12月3日 / 2024/12/3 (contracts/ui.md 邮件列表).
    static func format(_ date: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
        if cal.isDateInYesterday(date) { return L10n.tr("昨天") }
        let c = cal.dateComponents([.year, .month, .day], from: date)
        if cal.component(.year, from: now) == c.year { return L10n.tr("\(c.month ?? 0)月\(c.day ?? 0)日") }
        return "\(c.year ?? 0)/\(c.month ?? 0)/\(c.day ?? 0)"
    }
}

/// Secondary text in lists. The system's `.secondary` is below 4.5:1 on some backgrounds; this stays above it in light
/// and dark, and turns white with `.primary` in a selected row (spec 010 FR-1011).
enum ListStyle {
    static let secondary = Color.primary.opacity(0.72)
}

struct MessageRow: View {
    let message: MessageSummary
    var accountLabel: String?
    var togglePin: (() -> Void)?
    @State private var hovering = false

    private var who: String {
        if message.folderRole == .sent {
            let to = message.toDisplay.split(separator: ",").first.map(String.init) ?? message.toDisplay
            let name = HeaderDecodingDisplay.name(of: to)
            return L10n.tr("致：\(name.isEmpty ? L10n.tr("（无收件人）") : name)")
        }
        return message.senderDisplay.isEmpty ? L10n.tr("（未知发件人）") : message.senderDisplay
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(message.seen ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(who)
                        .font(.system(size: 14))
                        .fontWeight(message.seen ? .regular : .semibold)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let togglePin {
                        Button(action: togglePin) {
                            Image(systemName: message.pinnedAt == nil ? "pin" : "pin.fill")
                        }
                        .buttonStyle(.borderless)
                        .opacity(hovering || message.pinnedAt != nil ? 1 : 0)
                        .help(message.pinnedAt == nil ? L10n.tr("置顶") : L10n.tr("取消置顶"))
                        .accessibilityLabel(message.pinnedAt == nil ? L10n.tr("置顶") : L10n.tr("取消置顶"))
                    }
                    if message.hasAttachments {
                        Image(systemName: "paperclip").font(.system(size: 12)).foregroundStyle(ListStyle.secondary)
                    }
                    Text(ListDate.format(message.date)).font(.system(size: 12)).foregroundStyle(ListStyle.secondary).fixedSize()
                }
                Text(message.subject.isEmpty ? L10n.tr("（无主题）") : message.subject)
                    .font(.system(size: 13, weight: message.seen ? .regular : .medium))
                    .lineLimit(1)
                if !message.snippet.isEmpty {
                    Text(message.snippet)
                        .font(.system(size: 12))
                        .foregroundStyle(ListStyle.secondary)
                        .lineLimit(2)
                }
                if let accountLabel {
                    Text(accountLabel).font(.system(size: 12)).foregroundStyle(ListStyle.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                        .help(accountLabel)
                }
            }
        }
        .padding(.vertical, 5)
        .onHover { hovering = $0 }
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
