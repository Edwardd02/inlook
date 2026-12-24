import SwiftUI
import MyMailCore

/// 设置 →「AI 访问」(spec 008 contracts/ui.md). Every change is saved and applies to the next AI request.
struct AISettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingClear = false

    private var ai: AIAccessController { model.ai }

    var body: some View {
        Form {
            Section {
                Toggle(L10n.tr("允许 AI 访问邮件"), isOn: Binding(get: { ai.settings.enabled }, set: { ai.update(enabled: $0) }))
                    .fontWeight(.medium)
                Text(L10n.tr("开启后，你在本机 AI 客户端（如 Claude、Cursor）里提问时，AI 可以读取下面选中账号的邮件。邮件内容会由该 AI 客户端发送给它的模型服务商。inlook 自己不会上传任何邮件，AI 也不能发送或删除邮件。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = ai.listenError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                if let error = ai.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }

            Section(L10n.tr("账号")) {
                if model.accounts.isEmpty {
                    Text(L10n.tr("还没有添加邮箱")).foregroundStyle(.secondary)
                }
                ForEach(model.accounts) { account in
                    Toggle(account.email, isOn: Binding(get: { ai.settings.accounts.contains(account.id) },
                                                        set: { ai.setAccount(account.id, open: $0) }))
                }
                // Archives are listed too, off until the user ticks them (spec 009 contracts/ui.md §7).
                ForEach(model.archiveAccounts) { archive in
                    Toggle(isOn: Binding(get: { ai.settings.accounts.contains(archive.id) },
                                         set: { ai.setAccount(archive.id, open: $0) })) {
                        HStack(spacing: 6) {
                            Text(archive.displayName)
                            Text(L10n.tr("存档")).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(.quaternary)).foregroundStyle(.secondary)
                        }
                    }
                }
                if ai.settings.enabled && ai.settings.accounts.isEmpty && !model.accounts.isEmpty {
                    Text(L10n.tr("请至少选择一个账号，AI 才能看到邮件。")).font(.callout).foregroundStyle(.secondary)
                }
            }
            .disabled(!ai.settings.enabled)

            Section(L10n.tr("权限")) {
                Toggle(L10n.tr("读取邮件"), isOn: Binding(get: { ai.settings.canRead }, set: { ai.update(canRead: $0) }))
                permission(L10n.tr("起草邮件"), L10n.tr("草稿存入 inlook，由你自己发送。"),
                           isOn: Binding(get: { ai.settings.effectiveCanDraft }, set: { ai.update(canDraft: $0) }))
                permission(L10n.tr("移入垃圾箱"), L10n.tr("像“标为垃圾”一样移动并记住发件人，可在 AI 操作记录中撤销。"),
                           isOn: Binding(get: { ai.settings.effectiveCanMoveJunk }, set: { ai.update(canMoveJunk: $0) }))
                permission(L10n.tr("一次移动多封前先让我确认"), L10n.tr("先在 inlook 列出影响的账号、邮件和发件人，你确认后才移动。关闭后 AI 会直接移动，仍可撤销。"),
                           isOn: Binding(get: { ai.confirmsBatches }, set: { ai.setConfirmsBatches($0) }))
                    .disabled(!ai.settings.effectiveCanMoveJunk)
            }
            .disabled(!ai.settings.enabled)

            Section(L10n.tr("接入方式")) {
                Text(L10n.tr("在 AI 客户端的 MCP 设置中添加 inlook。大多数桌面客户端使用下面的 JSON："))
                    .font(.callout).foregroundStyle(.secondary)
                CopyBlock(text: ai.configJSON) { ai.copy(ai.configJSON) }
                Text(L10n.tr("Claude Code 在终端中运行：")).font(.callout).foregroundStyle(.secondary)
                CopyBlock(text: ai.claudeCodeCommand) { ai.copy(ai.claudeCodeCommand) }
                Text(L10n.tr("程序路径：")).font(.callout).foregroundStyle(.secondary)
                CopyBlock(text: ai.helperPath) { ai.copy(ai.helperPath) }
                if !ai.helperExists {
                    Label(L10n.tr("找不到 inlook-mcp。请使用打包好的 inlook.app（scripts/build-app.sh）。"), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                } else if !ai.isInstalled {
                    Label(L10n.tr("从此位置运行时，重新构建或移动 inlook 后需要重新复制。"), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Section(L10n.tr("最近访问")) {
                if ai.recent.isEmpty {
                    Text(L10n.tr("还没有 AI 连接过")).foregroundStyle(.secondary)
                }
                ForEach(ai.recent) { entry in
                    HStack {
                        Text(entry.clientName)
                        Spacer()
                        Text(entry.lastAt, style: .relative).foregroundStyle(.secondary)
                        Text(verbatim: "·").foregroundStyle(.secondary)
                        Text(L10n.tr("今日读取 \(entry.messagesToday) 封")).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                HStack {
                    Button(L10n.tr("查看 AI 操作记录")) {
                        model.sidebarSelection = .aiActivity
                        NSApp.activate()
                        NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true || $0.isMainWindow }?.makeKeyAndOrderFront(nil)
                    }
                    Spacer()
                    Button(L10n.tr("清除全部记录…"), role: .destructive) { confirmingClear = true }
                        .disabled(ai.recent.isEmpty && ai.activity.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .task { await ai.reload() }
        .alert(L10n.tr("清除全部 AI 记录？"), isPresented: $confirmingClear) {
            Button(L10n.tr("清除"), role: .destructive) { ai.clearRecords() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("将清除 AI 操作记录和访问记录，清除后无法再从记录中撤销。邮件、草稿和发件人规则不受影响。"))
        }
    }

    private func permission(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: isOn)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .disabled(!ai.settings.canRead)
    }
}

/// A selectable monospaced block with a copy button.
private struct CopyBlock: View {
    let text: String
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top) {
            Text(verbatim: text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? L10n.tr("已复制") : L10n.tr("复制")) {
                copy()
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}
