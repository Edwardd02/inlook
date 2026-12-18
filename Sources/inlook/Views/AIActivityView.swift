import SwiftUI
import MyMailCore

/// AI 操作记录: batches, newest first (spec 008 contracts/ui.md).
struct AIActivityListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(model.ai.activity, selection: $model.aiBatchSelection) { batch in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Image(systemName: batch.kind == .junk ? "xmark.bin" : "doc.text")
                        .foregroundStyle(.secondary)
                    Text(AIText.batchTitle(batch)).fontWeight(.medium)
                    Spacer()
                    Text(batch.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                }
                Text(batch.clientName).font(.caption).foregroundStyle(.secondary)
                Text(AIText.batchSummary(batch)).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.vertical, 3)
            .tag(batch.id)
        }
        .listStyle(.inset)
        .navigationTitle(L10n.tr("AI 操作"))
        .overlay {
            if model.ai.activity.isEmpty {
                ContentUnavailableView(L10n.tr("还没有 AI 操作"), systemImage: "sparkles",
                                       description: Text(L10n.tr("AI 移入垃圾箱或起草的邮件会记录在这里，可以撤销。")))
            }
        }
        .task { await model.ai.reload() }
    }
}

/// One batch's items with undo (contracts/ui.md AI 操作记录).
struct AIBatchDetailView: View {
    @Environment(AppModel.self) private var model
    let batchID: Int64?
    @State private var undoRequest: UndoRequest?

    struct UndoRequest: Identifiable {
        var items: [Int64]
        var removeRules: Bool
        var ruleAddedByAI: Bool
        var id: String { items.map(String.init).joined(separator: ",") }
    }

    private var batch: AIActivityBatch? {
        model.ai.activity.first { $0.id == batchID }
    }

    var body: some View {
        if let batch {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AIText.batchTitle(batch)).font(.title3.weight(.semibold))
                        Text("\(batch.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(batch.clientName)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if batch.kind == .junk {
                        let undoable = batch.items.filter { $0.state.isUndoable }.map(\.id)
                        Button(L10n.tr("全部撤销…")) { ask(undoable) }
                            .disabled(undoable.isEmpty || !model.ai.undoing.isDisjoint(with: undoable))
                    }
                }
                .padding(16)
                if let error = model.ai.error {
                    Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 16).padding(.bottom, 8)
                }
                Divider()
                List(batch.items) { item in
                    if batch.kind == .junk { junkRow(item) } else { draftRow(item) }
                }
                .listStyle(.inset)
            }
            .sheet(item: $undoRequest) { request in
                UndoSheet(request: request) { removeRules in
                    undoRequest = nil
                    Task { await model.ai.undo(request.items, removeRules: removeRules) }
                } cancel: { undoRequest = nil }
            }
        } else {
            ContentUnavailableView(L10n.tr("选择一条 AI 操作查看"), systemImage: "sparkles")
        }
    }

    private func ask(_ items: [Int64]) {
        guard !items.isEmpty else { return }
        Task {
            let byAI = await model.ai.defaultRemovesRules(items)
            undoRequest = UndoRequest(items: items, removeRules: byAI, ruleAddedByAI: byAI)
        }
    }

    private func junkRow(_ item: AIActivityItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.category == .spam ? L10n.tr("垃圾") : L10n.tr("营销"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((item.category == .spam ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                    Text(item.senderName.isEmpty ? item.sender : "\(item.senderName) <\(item.sender)>")
                        .fontWeight(.medium).lineLimit(1)
                }
                Text(item.subject.isEmpty ? L10n.tr("（无主题）") : item.subject).lineLimit(1)
                if let reason = item.reason, !reason.isEmpty {
                    Text(L10n.tr("AI 理由：\(reason)")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = model.ai.undoFailures[item.id] {
                    HStack {
                        Text(failure).font(.caption).foregroundStyle(.red)
                        Button(L10n.tr("重试")) { ask([item.id]) }.controlSize(.small)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(AIText.state(item.state)).font(.caption).foregroundStyle(.secondary)
                if model.ai.undoing.contains(item.id) {
                    ProgressView().controlSize(.small)
                } else if item.state.isUndoable {
                    Button(L10n.tr("撤销…")) { ask([item.id]) }.controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func draftRow(_ item: AIActivityItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.subject.isEmpty ? L10n.tr("（无主题）") : item.subject).fontWeight(.medium)
                Text(item.sender.isEmpty ? L10n.tr("未填写公开收件人") : item.sender).font(.callout).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            Text(AIText.state(item.state)).font(.caption).foregroundStyle(.secondary)
            if let id = item.draftID, item.state != .discarded {
                Button(L10n.tr("打开草稿")) {
                    model.sidebarSelection = .drafts
                    model.resumeDraft(id)
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct UndoSheet: View {
    let request: AIBatchDetailView.UndoRequest
    let confirm: (Bool) -> Void
    let cancel: () -> Void
    @State private var removeRules: Bool

    init(request: AIBatchDetailView.UndoRequest, confirm: @escaping (Bool) -> Void, cancel: @escaping () -> Void) {
        self.request = request
        self.confirm = confirm
        self.cancel = cancel
        _removeRules = State(initialValue: request.removeRules)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.items.count == 1 ? L10n.tr("撤销这次移动？") : L10n.tr("撤销 \(request.items.count) 封邮件的移动？"))
                .font(.headline)
            Text(L10n.tr("邮件将移回收件箱。")).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Toggle(L10n.tr("同时移除发件人规则"), isOn: $removeRules)
                if !request.ruleAddedByAI {
                    Text(L10n.tr("其中有你自己添加的规则，或该发件人还有其他 AI 移动的邮件，默认保留。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(L10n.tr("取消"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L10n.tr("撤销")) { confirm(removeRules) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

enum AIText {
    static func batchTitle(_ batch: AIActivityBatch) -> String {
        switch batch.kind {
        case .junk: return L10n.tr("移入垃圾箱 \(batch.items.count) 封")
        case .draft:
            return batch.items.first?.state == .updated ? L10n.tr("修改草稿 1 封") : L10n.tr("起草 1 封")
        }
    }

    static func batchSummary(_ batch: AIActivityBatch) -> String {
        switch batch.kind {
        case .junk:
            let undone = batch.items.filter { $0.state == .undone }.count
            let pending = batch.items.filter { $0.state == .pending }.count
            var parts: [String] = []
            if pending > 0 { parts.append(L10n.tr("\(pending) 封等待同步")) }
            if undone > 0 { parts.append(L10n.tr("已撤销 \(undone) 封")) }
            return parts.isEmpty ? (batch.items.first?.subject ?? "") : parts.joined(separator: " · ")
        case .draft:
            return batch.items.first?.subject ?? ""
        }
    }

    static func state(_ state: AIItemState) -> String {
        switch state {
        case .pending: return L10n.tr("等待同步")
        case .done: return L10n.tr("已移动")
        case .undone: return L10n.tr("已撤销")
        case .unrecoverable: return L10n.tr("无法还原：服务器已删除")
        case .created, .updated: return L10n.tr("AI 可修改")
        case .userEdited: return L10n.tr("你已编辑")
        case .discarded: return L10n.tr("已丢弃")
        }
    }
}
