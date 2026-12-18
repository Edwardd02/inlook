import SwiftUI
import MyMailCore

struct ComposeWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID?

    var body: some View {
        Group {
            if let id, let editor = model.editors[id] {
                ComposeView(editor: editor, inline: false)
                    .background(CloseGuard(editor: editor))
                    .navigationTitle(editor.draft.kind == .forward ? L10n.tr("转发邮件") : L10n.tr("写邮件"))
            } else {
                Color.clear.task { dismiss() }
            }
        }
        .frame(minWidth: 450, minHeight: 360)
    }
}

/// SwiftUI owns its window delegate. Forward its callbacks and delay the native close
/// until the editor finishes saving. An unsuccessful write leaves the same window open.
private struct CloseGuard: NSViewRepresentable {
    let editor: ComposeModel

    func makeNSView(context: Context) -> GuardView { GuardView(editor: editor) }
    func updateNSView(_ view: GuardView, context: Context) {}
    static func dismantleNSView(_ view: GuardView, coordinator: ()) { view.detach() }

    final class GuardView: NSView, NSWindowDelegate {
        let editor: ComposeModel
        nonisolated(unsafe) private weak var original: (any NSWindowDelegate)?
        private var closing = false

        init(editor: ComposeModel) {
            self.editor = editor
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, window.delegate !== self {
                original = window.delegate
                window.delegate = self
            }
        }

        func detach() {
            if window?.delegate === self { window?.delegate = original }
        }

        override nonisolated func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            return original?.responds(to: selector) == true
        }

        override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if editor.finished { return true }
            guard !closing, !editor.sending else { return false }
            closing = true
            Task {
                _ = await editor.close()
                closing = false
            }
            return false
        }
    }
}
