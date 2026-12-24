import SwiftUI
import MyMailCore

/// Things waiting for the user, under the list column: undo for discarded drafts and AI requests (spec 010 contracts/ui.md).
struct NoticeBars: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let request = model.ai.proposals.first, model.sidebarSelection != .aiActivity {
                bar(L10n.tr("\(request.clientName) 想把 \(request.items.count) 封邮件移入垃圾箱"), icon: "sparkles") {
                    Button(L10n.tr("查看")) {
                        model.sidebarSelection = .aiActivity
                        // The selection is cleared when the sidebar changes; choose after that.
                        Task { model.aiBatchSelection = request.id }
                    }
                }
            }
            if let last = model.discardedDrafts.last {
                let count = model.discardedDrafts.count
                bar(count > 1 ? L10n.tr("已丢弃 \(count) 封草稿")
                              : last.subject.isEmpty ? L10n.tr("已丢弃草稿") : L10n.tr("已丢弃草稿“\(last.subject)”"), icon: "trash") {
                    Button(L10n.tr("撤销")) { model.undoDiscard() }
                        .help(L10n.tr("恢复最近丢弃的草稿"))
                    Button { model.dismissDiscarded() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .help(L10n.tr("关闭后不能再撤销"))
                        .accessibilityLabel(L10n.tr("关闭"))
                }
            }
        }
        .background(.bar)
    }

    private func bar<Actions: View>(_ text: String, icon: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(text).font(.callout).lineLimit(2).help(text)
            Spacer(minLength: 4)
            actions().fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
    }
}
