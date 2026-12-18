import AppKit

/// 精简菜单栏：去掉系统默认塞进来、但对“只想查个邮件”没有用的菜单项。
///
/// SwiftUI 只能替换它自己管理的命令组（服务、帮助），听写、表情、自动填充、全屏、
/// 窗口平铺这些是 AppKit 在运行时追加的，而且 SwiftUI 每次刷新命令都会重建菜单，
/// 所以这里在菜单每次有新增项之后重新清理一遍。
@MainActor
final class MenuPruner {
    static let shared = MenuPruner()

    /// 必须在应用启动、菜单建立之前调用：AppKit 读这些开关决定是否追加对应菜单项
    nonisolated static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            "NSDisabledDictationMenuItem": true,        // 编辑 › 开始听写…
            "NSDisabledCharacterPaletteMenuItem": true, // 编辑 › 表情与符号
            "NSFullScreenMenuItemEverywhere": false,    // 显示 › 进入全屏幕（绿色按钮仍可全屏）
        ])
    }

    private static let removedActions: Set<String> = [
        "startDictation:", "orderFrontCharacterPalette:", "toggleFullScreen:",
        "toggleSidebar:", "showHelp:", "_removeWindowFromStageManagerSet:",
    ]
    private static let removedIdentifiers: Set<String> = ["_NSMenuItemAutoFillIdentifier"]

    private var scheduled = false
    private var observer: NSObjectProtocol?

    func start() {
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didAddItemNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { MenuPruner.shared.schedule() }
        }
        prune()
    }

    /// 合并同一轮里的多次新增，等 AppKit / SwiftUI 建完菜单后再清理（菜单打开时也要跑，所以包含 eventTracking 模式）
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        RunLoop.main.perform(inModes: [.common, .eventTracking]) {
            MainActor.assumeIsolated {
                MenuPruner.shared.scheduled = false
                MenuPruner.shared.prune()
            }
        }
    }

    func prune() {
        // 没有 windowsMenu，AppKit 就不会往“窗口”里追加平铺、移动与调整大小、窗口列表
        if NSApp.windowsMenu != nil { NSApp.windowsMenu = nil }
        guard let main = NSApp.mainMenu else { return }
        for (index, top) in main.items.enumerated().reversed() {
            guard let menu = top.submenu else { continue }
            clean(menu)
            // 第一个是应用菜单，永远保留；其余菜单清空后整个去掉（显示、帮助）
            if index > 0, !hasContent(menu) { main.removeItem(top) }
        }
    }

    private func clean(_ menu: NSMenu) {
        for item in menu.items.reversed() {
            if shouldRemove(item) {
                menu.removeItem(item)
            } else if let sub = item.submenu, sub !== NSApp.servicesMenu {
                clean(sub)
                if !hasContent(sub) { menu.removeItem(item) }
            }
        }
        tidySeparators(menu)
    }

    private func shouldRemove(_ item: NSMenuItem) -> Bool {
        if let id = item.identifier?.rawValue, Self.removedIdentifiers.contains(id) { return true }
        if let sub = item.submenu, sub === NSApp.servicesMenu { return true }
        guard let action = item.action.map(NSStringFromSelector) else { return false }
        if Self.removedActions.contains(action) { return true }
        // 窗口平铺：_zoomFill:、_zoomLeft:、_tileLeft: 等
        return action.hasPrefix("_zoom") || action.hasPrefix("_tile")
    }

    private func hasContent(_ menu: NSMenu) -> Bool {
        // 小标题（如“移动与调整大小”里的“二等分”）不算内容
        menu.items.contains { !$0.isSeparatorItem && !$0.isSectionHeader }
    }

    /// 删掉开头、结尾和连续的分隔线
    private func tidySeparators(_ menu: NSMenu) {
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem {
                if previousWasSeparator { menu.removeItem(item) } else { previousWasSeparator = true }
            } else if !item.isHidden {
                previousWasSeparator = false
            }
        }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task { @MainActor in
            let saved = await model.flushDrafts()
            if saved {
                await model.attention.stop()
                await model.ai.stop()
            }
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false  // 不要“显示标签页栏”等标签页菜单项
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            MenuPruner.shared.start()
            EditShortcuts.install()
        }
        if let path = ProcessInfo.processInfo.environment["MYMAIL_MENU_DUMP"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MenuDump.dump(to: path) }
        }
    }
}

/// 调试用：MYMAIL_MENU_DUMP=<文件> 时把菜单结构写到文件，便于核对精简结果
@MainActor
enum MenuDump {
    static func dump(to path: String) {
        guard let main = NSApp.mainMenu else { return }
        var out = ""
        func walk(_ menu: NSMenu, _ depth: Int) {
            for item in menu.items {
                let pad = String(repeating: "  ", count: depth)
                let action = item.action.map(NSStringFromSelector) ?? "-"
                out += "\(pad)\(item.isSeparatorItem ? "---" : item.title) [\(action)\(item.isAlternate ? ", alt" : "")]\n"
                if let sub = item.submenu { walk(sub, depth + 1) }
            }
        }
        walk(main, 0)
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// 没有“编辑”菜单时，文本框里的 ⌘X / ⌘C / ⌘V / ⌘A / ⌘Z / ⇧⌘Z 也要照常可用：
/// 这些快捷键原本靠菜单项触发，这里直接把对应动作发给当前焦点（文本框、邮件正文等）。
@MainActor
enum EditShortcuts {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event  // 本地监视器本来就在主线程回调
            return MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let shift = flags.contains(.shift)
        let action: Selector? = switch (key, shift) {
        case ("x", false): #selector(NSText.cut(_:))
        case ("c", false): #selector(NSText.copy(_:))
        case ("v", false): #selector(NSText.paste(_:))
        case ("a", false): #selector(NSText.selectAll(_:))
        case ("z", false): Selector(("undo:"))
        case ("z", true): Selector(("redo:"))
        default: nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: nil)
    }
}
