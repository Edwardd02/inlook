import AppKit
import SwiftUI

extension View {
    /// 鼠标停留约半秒后，在控件下方显示一行说明。
    ///
    /// 窗口工具栏里的按钮用 `.help` 不出系统提示（新版 macOS 上实测鼠标停住也没有），
    /// 所以这里自己跟踪鼠标、自己画提示，不依赖系统的提示机制；按钮变灰时也能显示。
    func hoverTip(_ text: String) -> some View {
        background(HoverTipAnchor(text: text)).accessibilityHint(text)
    }
}

private struct HoverTipAnchor: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> HoverTipView { HoverTipView() }

    func updateNSView(_ view: HoverTipView, context: Context) { view.text = text }
}

final class HoverTipView: NSView {
    var text = "" {
        didSet { if text != oldValue, HoverTipPanel.shared.owner === self { HoverTipPanel.shared.show(text, below: self) } }
    }
    private var timer: Timer?

    /// 不参与点击，点击照常落到按钮上
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, !self.text.isEmpty else { return }
                HoverTipPanel.shared.show(self.text, below: self)
            }
        }
    }

    override func mouseExited(with event: NSEvent) { dismiss() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { dismiss() }
    }

    private func dismiss() {
        timer?.invalidate()
        timer = nil
        HoverTipPanel.shared.hide(from: self)
    }
}

/// 全应用共用一个提示小窗：不抢焦点、不接收鼠标
@MainActor
private final class HoverTipPanel {
    static let shared = HoverTipPanel()

    private(set) weak var owner: NSView?
    private var clickMonitor: Any?
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }()

    func show(_ text: String, below anchor: NSView) {
        guard let window = anchor.window else { return }
        owner = anchor
        let host = NSHostingView(rootView: TipLabel(text: text))
        panel.contentView = host
        let size = host.fittingSize
        let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var origin = NSPoint(x: anchorRect.midX - size.width / 2, y: anchorRect.minY - size.height - 6)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            if origin.y < visible.minY { origin.y = anchorRect.maxY + 6 }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFront(nil)
        // 点一下就收起，和系统提示一样
        if clickMonitor == nil {
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
                MainActor.assumeIsolated { HoverTipPanel.shared.hide(from: nil) }
                return event
            }
        }
    }

    /// `from` 为 nil 时无条件收起；否则只有当前提示属于它时才收起
    func hide(from view: NSView?) {
        guard view == nil || owner === view else { return }
        owner = nil
        panel.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }
}

private struct TipLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5))
            .padding(1)
    }
}
