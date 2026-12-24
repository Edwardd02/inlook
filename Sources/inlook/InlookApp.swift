import SwiftUI
import MyMailCore

/// Initial dimensions in macOS points. The native split view owns subsequent divider changes.
enum MailWindowLayout {
    static func initialSize(in available: CGSize) -> CGSize {
        CGSize(width: min(available.width, max(960, (available.width * 0.85).rounded())),
               height: min(available.height, max(600, (available.height * 0.90).rounded())))
    }

    static func columns(for width: CGFloat) -> (sidebar: CGFloat, list: CGFloat) {
        (max(200, (width * 0.15875).rounded()), max(280, (width * 0.18875).rounded()))
    }
}

@main
struct InlookApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    init() {
        LegacySettings.migrate()
        MenuPruner.registerDefaults()
    }

    var body: some Scene {
        // Give the proportional layout its own restoration key, independent of the old fixed frame.
        Window("inlook", id: "proportionalMailReader") {
            GeometryReader { geometry in
                ContentView(columns: MailWindowLayout.columns(for: geometry.size.width))
            }
            .environment(model)
            .frame(minWidth: 844, minHeight: 480)
            .onAppear {
                appDelegate.model = model
                model.openMainWindow = { [openWindow] in openWindow(id: "proportionalMailReader") }
                model.openComposer = { [openWindow] id in openWindow(id: "compose", value: id) }
            }
            .onOpenURL { model.googleSignIn.receive($0) }
        }
        .defaultWindowPlacement { _, context in
            let size = MailWindowLayout.initialSize(in: context.defaultDisplay.visibleRect.size)
            return WindowPlacement(.center, size: size)
        }
        .commands {
            // 精简默认菜单：服务、帮助、侧边栏开关（其余由 MenuPruner 处理）
            CommandGroup(replacing: .systemServices) {}
            CommandGroup(replacing: .help) {}
            CommandGroup(replacing: .sidebar) {}
            // 暂不要“编辑”菜单；⌘X/C/V/A/Z 由 AppDelegate 里的 EditShortcuts 接管
            CommandGroup(replacing: .undoRedo) {}
            CommandGroup(replacing: .pasteboard) {}
            CommandGroup(replacing: .textEditing) {}
            CommandGroup(replacing: .newItem) {
                Button(L10n.tr("写邮件")) {
                    if model.accounts.isEmpty { openWindow(id: "proportionalMailReader") }
                    model.compose()
                }
                .keyboardShortcut("n")
                Button(L10n.tr("添加账号…")) { model.showingAddAccount = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button(L10n.tr("导入邮件存档…")) {
                    openWindow(id: "proportionalMailReader")
                    ArchiveImportPanel.choose { model.archives.prepare($0) }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandMenu(L10n.tr("邮件")) {
                Button(L10n.tr("搜索邮件")) { model.searchFocusRequest += 1 }
                    .keyboardShortcut("f")
                    .disabled(model.showingAddAccount)
                Button(L10n.tr("立即收信")) { model.refresh() }
                    .keyboardShortcut("r")
                Divider()
                Button(model.selectedMessage?.pinnedAt == nil ? L10n.tr("置顶邮件") : L10n.tr("取消置顶")) {
                    if let id = model.selectedMessageID { model.togglePin(id) }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.selectedMessage == nil || model.sidebarSelection == .drafts)
                Button(L10n.tr("全部标为已读")) { model.requestMarkAllRead() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(!model.canMarkAllRead)
                Button(spamTitle) {
                    if let id = model.selectedMessageID { model.toggleSpam(id) }
                }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(model.selectedMessage == nil || model.selectedMessage?.folderRole == .sent || model.selectedMessage?.folderRole == .archive)
            }
        }

        WindowGroup(L10n.tr("写邮件"), id: "compose", for: UUID.self) { $id in
            ComposeWindow(id: id).environment(model)
        }
        .defaultSize(width: 650, height: 500)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView().environment(model)
                .onOpenURL { model.googleSignIn.receive($0) }
        }
    }

    private var spamTitle: String {
        model.category == .other || model.selectedMessage?.folderRole == .junk ? L10n.tr("不是垃圾邮件") : L10n.tr("标为垃圾邮件")
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    let columns: (sidebar: CGFloat, list: CGFloat)

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: columns.sidebar)
        } content: {
            Group {
                if model.sidebarSelection == .drafts { DraftListView() }
                else if model.sidebarSelection == .aiActivity { AIActivityListView() }
                else { MessageListView() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { NoticeBars() }
            .navigationSplitViewColumnWidth(min: 280, ideal: columns.list)
        } detail: {
            Group {
                if model.sidebarSelection == .aiActivity {
                    AIBatchDetailView(batchID: model.aiBatchSelection)
                } else if let id = model.selectedMessageID {
                    ReaderView(messageID: id).id(id)
                } else {
                    ContentUnavailableView(L10n.tr("选择一封邮件阅读"), systemImage: "envelope.open")
                }
            }
            .frame(minWidth: 360)
        }
        .onKeyPress("/") {
            guard !model.showingAddAccount,
                  !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
            model.searchFocusRequest += 1
            return .handled
        }
        .toolbar {
            ToolbarItem {
                Button { model.compose() } label: {
                    Label(L10n.tr("写邮件"), systemImage: "square.and.pencil").hoverTip(L10n.tr("写邮件（⌘N）"))
                }
            }
            ToolbarItem {
                Button { model.requestMarkAllRead() } label: {
                    Label(L10n.tr("全部标为已读"), systemImage: "envelope.open")
                        .hoverTip(L10n.tr("全部标为已读（⇧⌘A）"))
                }
                .disabled(!model.canMarkAllRead)
            }
            ToolbarItem {
                Button {
                    model.refresh()
                } label: {
                    // 图标固定不换，收信时转动；换成 ProgressView 会让工具栏项失去标题和悬浮提示
                    Label(L10n.tr("收信"), systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.isSyncing)
                        .hoverTip(model.isSyncing ? L10n.tr("正在收信…") : L10n.tr("立即收信（⌘R）"))
                }
            }
        }
        .alert(L10n.tr("邮件"), isPresented: Binding(get: { model.composeNotice != nil },
                                          set: { if !$0 { model.composeNotice = nil } })) {
            Button(L10n.tr("知道了")) { model.composeNotice = nil }
        } message: { Text(model.composeNotice ?? "") }
        .sheet(isPresented: $model.showingAddAccount) {
            AddAccountView()
        }
        // Archive import (spec 009 contracts/ui.md §2–3).
        .sheet(item: Binding(get: { model.archives.pendingScan.map(PendingScan.init) },
                             set: { if $0 == nil { model.archives.cancelPending() } })) { pending in
            ArchiveImportSheet(scan: pending.scan)
        }
        .sheet(item: Binding(get: { model.archives.shownImport.map(ShownImport.init) },
                             set: { if $0 == nil { model.archives.shownImport = nil } })) { shown in
            ArchiveProgressView(importID: shown.id)
        }
        .alert(L10n.tr("无法导入"), isPresented: Binding(get: { model.archives.scanError != nil },
                                          set: { if !$0 { model.archives.scanError = nil } })) {
            Button(L10n.tr("知道了")) { model.archives.scanError = nil }
        } message: { Text(model.archives.scanError ?? "") }
        .alert(L10n.tr("存档"), isPresented: Binding(get: { model.archives.error != nil && model.archives.shownImport == nil },
                                         set: { if !$0 { model.archives.error = nil } })) {
            Button(L10n.tr("知道了")) { model.archives.error = nil }
        } message: { Text(model.archives.error ?? "") }
        .overlay(alignment: .bottom) {
            if model.archives.scanning {
                Label(L10n.tr("正在读取存档…"), systemImage: "archivebox")
                    .padding(10).background(.regularMaterial, in: Capsule()).padding()
            }
        }
        .alert(L10n.tr("全部标为已读？"), isPresented: Binding(get: { model.markAllReadCount != nil },
                                               set: { if !$0 { model.markAllReadCount = nil } })) {
            Button(L10n.tr("标为已读")) { model.confirmMarkAllRead() }
                .keyboardShortcut(.defaultAction)
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("将 \(model.markAllReadCount ?? 0) 封邮件标为已读，网页版和手机上也会同步。"))
        }
        .overlay {
            if let error = model.startupError {
                ContentUnavailableView(L10n.tr("无法启动"), systemImage: "exclamationmark.triangle", description: Text(error))
                    .background(.background)
            }
        }
        .task { await model.start() }
    }
}

private struct PendingScan: Identifiable {
    let scan: ArchiveScan
    var id: String { scan.urls.map(\.path).joined(separator: "|") }
}

private struct ShownImport: Identifiable {
    let id: Int64
}
