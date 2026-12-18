import SwiftUI
import MyMailCore

struct DraftListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.drafts) { item in
            Button { model.resumeDraft(item.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        let addresses = [item.to, item.cc].filter { !$0.isEmpty }.joined(separator: ", ")
                        Text(addresses.isEmpty ? L10n.tr("未填写公开收件人") : addresses)
                            .fontWeight(.medium)
                        Spacer()
                        if let client = model.ai.draftClients[item.id] {
                            Text(verbatim: "AI")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .help(L10n.tr("由 \(client) 起草"))
                        }
                        if item.hasAttachments { Image(systemName: "paperclip") }
                        Text(item.updatedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.subject.isEmpty ? L10n.tr("（无主题）") : item.subject)
                    Text(model.account(item.accountID)?.email ?? L10n.tr("账号已移除"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(model.draftSelection == item.id ? Color.accentColor.opacity(0.14) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(L10n.tr("丢弃草稿"), role: .destructive) { model.discardDraft(item.id) }
                    .disabled(model.editors[item.id]?.sending == true)
            }
        }
        .listStyle(.inset)
        .navigationTitle(L10n.tr("草稿"))
        .overlay {
            if model.drafts.isEmpty { ContentUnavailableView(L10n.tr("没有本机草稿"), systemImage: "doc.text") }
        }
    }
}
