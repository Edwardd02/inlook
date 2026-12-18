import AppKit
import SwiftUI
import MyMailCore

/// Native field editor retains the caret and marked-text state, including Chinese IME composition.
struct AddressField: NSViewRepresentable {
    @Binding var text: String
    let title: String
    let placeholder: String
    let focused: Bool
    let onFocus: () -> Void
    let suggestions: (String) async -> [AddressSuggestion]

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = FocusableAddressTextField()
        field.isBordered = false; field.drawsBackground = false
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(title)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.field = field
        field.onWindowAvailable = { [weak coordinator = context.coordinator] in coordinator?.focusIfRequested() }
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        if focused { context.coordinator.focusIfRequested() }
    }
    static func dismantleNSView(_ view: NSTextField, coordinator: Coordinator) { coordinator.dismiss(); view.delegate = nil }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: AddressField
        weak var field: NSTextField?
        var request: Task<Void, Never>?
        var panel: SuggestionPanel?
        var results: [AddressSuggestion] = []
        var selected = -1
        init(_ owner: AddressField) { self.owner = owner }
        func focusIfRequested() {
            guard owner.focused, let field, field.window != nil, field.currentEditor() == nil else { return }
            DispatchQueue.main.async { [weak field, weak self] in
                guard let field, self?.owner.focused == true else { return }
                field.window?.makeFirstResponder(field)
            }
        }
        func controlTextDidBeginEditing(_ obj: Notification) { owner.onFocus() }
        func controlTextDidEndEditing(_ obj: Notification) { dismiss() }
        func controlTextDidChange(_ obj: Notification) {
            guard let field else { return }
            owner.text = field.stringValue
            request?.cancel()
            guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { dismiss(); return }
            let original = field.stringValue
            let selection = editor.selectedRange()
            let range = AddressCompletion.range(in: original, selection: selection)
            let query = (original as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { dismiss(); return }
            request = Task {
                let results = await owner.suggestions(query)
                guard !Task.isCancelled, field.stringValue == original, field.currentEditor() != nil else { return }
                self.results = results; selected = -1
                show()
            }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if selector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
            if panel?.isVisible == true, !results.isEmpty {
                if selector == #selector(NSResponder.moveDown(_:)) { selected = min(selected + 1, results.count - 1); show(); return true }
                if selector == #selector(NSResponder.moveUp(_:)) { selected = max(0, selected - 1); show(); return true }
                if selected >= 0, selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.insertTab(_:)) {
                    choose(selected); return true
                }
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let value = ComposeField.completingAddress(textView.string)
                textView.string = value; field?.stringValue = value; owner.text = value
                textView.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
                dismiss(); return true
            }
            return false
        }
        func choose(_ index: Int) {
            guard results.indices.contains(index), let field, let editor = field.currentEditor() as? NSTextView else { return }
            let edit = AddressCompletion.replacing(field.stringValue, selection: editor.selectedRange(), with: results[index].formatted)
            editor.string = edit.text; field.stringValue = edit.text; owner.text = edit.text
            editor.setSelectedRange(NSRange(location: edit.caret, length: 0))
            dismiss()
        }
        func show() {
            guard !results.isEmpty, let field, let window = field.window else { dismiss(); return }
            if panel == nil {
                let panel = SuggestionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isFloatingPanel = true; panel.hasShadow = true; panel.backgroundColor = .windowBackgroundColor
                panel.hidesOnDeactivate = true
                self.panel = panel
            }
            guard let panel else { return }
            let width = max(320, field.bounds.width)
            let height = CGFloat(results.count * 44 + 8)
            panel.contentView = NSHostingView(rootView: VStack(spacing: 0) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, suggestion in
                    Button { self.choose(index) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.name.isEmpty ? suggestion.address : suggestion.name).lineLimit(1)
                            Text(suggestion.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).padding(.horizontal, 8)
                        .background(index == self.selected ? Color.accentColor.opacity(0.18) : Color.clear)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(4).frame(width: width, height: height))
            let rect = window.convertToScreen(field.convert(field.bounds, to: nil))
            let floor = window.screen?.visibleFrame.minY ?? 0
            panel.setFrame(NSRect(x: rect.minX, y: max(floor, rect.minY - height - 3), width: width, height: height), display: true)
            if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
            panel.orderFront(nil)
        }
        func dismiss() {
            request?.cancel(); request = nil
            if let panel { panel.parent?.removeChildWindow(panel) }
            panel?.orderOut(nil); panel = nil
            results = []; selected = -1
        }
    }
}

@MainActor final class FocusableAddressTextField: NSTextField {
    var onWindowAvailable: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.onWindowAvailable?() } }
    }
}

final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
