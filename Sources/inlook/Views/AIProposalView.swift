import SwiftUI
import MyMailCore

/// What an AI request would change, before anything changes (spec 010 FR-1017～FR-1019).
struct AIProposalView: View {
    @Environment(AppModel.self) private var model
    let proposal: AIJunkProposal
    @State private var selected: Set<Int64>
    @State private var working = false

    init(proposal: AIJunkProposal) {
        self.proposal = proposal
        _selected = State(initialValue: Set(proposal.items.map(\.id)))
    }

    var body: some View {
        let impact = proposal.impact(of: selected)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("\(proposal.clientName) 想把 \(proposal.items.count) 封邮件移入垃圾箱")).font(.title3.weight(.semibold))
                Text(L10n.tr("还没有移动任何邮件。确认后会发生：")).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(impact.byAccount.sorted { $0.key < $1.key }, id: \.key) { id, count in
                        Label(L10n.tr("\(model.account(id)?.email ?? id)：\(count) 封移入垃圾箱"), systemImage: "xmark.bin")
                    }
                    if !impact.newSenders.isEmpty {
                        Label(L10n.tr("记住 \(impact.newSenders.count) 个发件人，以后的来信归入“其它”：\(impact.newSenders.prefix(5).joined(separator: ", "))\(impact.newSenders.count > 5 ? "…" : "")"),
                              systemImage: "person.crop.circle.badge.xmark")
                            .help(impact.newSenders.joined(separator: "\n"))
                    }
                    if impact.alsoFiled > 0 {
                        Label(L10n.tr("收件箱里这些发件人的另外 \(impact.alsoFiled) 封邮件也会归入“其它”"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("移动后可在 AI 操作记录中逐封或整批撤销。")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(L10n.tr("不移动")) { model.ai.decline(proposal.id) }
                    Button(L10n.tr("移动 \(selected.count) 封")) {
                        working = true
                        Task {
                            if let batch = await model.ai.approve(proposal.id, messages: selected) { model.aiBatchSelection = batch }
                            working = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty)
                    if working { ProgressView().controlSize(.small) }
                }
                .disabled(working)
                if let error = model.ai.error { Text(error).font(.callout).foregroundStyle(.red) }
            }
            .padding(16)
            Divider()
            List(proposal.items) { item in
                Toggle(isOn: Binding(get: { selected.contains(item.id) },
                                     set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } })) {
                    AIJunkText(category: item.category, sender: item.sender, senderName: item.senderName,
                               subject: item.subject, reason: item.reason)
                }
                .toggleStyle(.checkbox)
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
            .disabled(working)
        }
    }
}

/// Category, sender, subject and the AI's reason, shared by requests and records.
struct AIJunkText: View {
    let category: AIJunkCategory?
    let sender: String
    let senderName: String
    let subject: String
    let reason: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(category == .spam ? L10n.tr("垃圾") : L10n.tr("营销"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background((category == .spam ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                Text(senderName.isEmpty ? sender : "\(senderName) <\(sender)>")
                    .fontWeight(.medium).lineLimit(1)
            }
            Text(subject.isEmpty ? L10n.tr("（无主题）") : subject).lineLimit(1)
            if let reason, !reason.isEmpty {
                Text(L10n.tr("AI 理由：\(reason)")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
