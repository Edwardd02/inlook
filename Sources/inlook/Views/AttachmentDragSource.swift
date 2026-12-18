import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MyMailCore

/// A native file promise lets Finder accept the drop before an uncached attachment finishes downloading.
struct AttachmentDragSource: NSViewRepresentable {
    let attachment: AttachmentInfo
    let service: MailService
    let status: (Bool, String?) -> Void
    func makeNSView(context: Context) -> DragView { DragView(attachment: attachment, service: service, status: status) }
    func updateNSView(_ view: DragView, context: Context) { view.status = status }

    @MainActor final class DragView: NSView, NSDraggingSource {
        let attachment: AttachmentInfo
        let service: MailService
        var status: (Bool, String?) -> Void
        var provider: NSFilePromiseProvider?
        var promise: AttachmentPromise?
        init(attachment: AttachmentInfo, service: MailService, status: @escaping (Bool, String?) -> Void) {
            self.attachment = attachment; self.service = service; self.status = status
            super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 24))
            toolTip = L10n.tr("拖出附件")
            setAccessibilityLabel(L10n.tr("拖出附件 \(attachment.filename)"))
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSImage(systemSymbolName: "arrow.up.doc", accessibilityDescription: L10n.tr("拖出附件"))?.draw(in: bounds.insetBy(dx: 2, dy: 4))
        }
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {
            let promise = AttachmentPromise(attachment: attachment, service: service, status: status)
            self.promise = promise
            let type = UTType(mimeType: attachment.mimeType) ?? .data
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
            self.provider = provider
            let item = NSDraggingItem(pasteboardWriter: provider)
            item.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "doc", accessibilityDescription: nil))
            beginDraggingSession(with: [item], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            if operation.isEmpty { promise?.releaseUnused() }
            provider = nil; promise = nil
        }
    }
}

@MainActor final class AttachmentPromise: NSObject, NSFilePromiseProviderDelegate {
    static var active: [UUID: AttachmentPromise] = [:]
    let id = UUID()
    let attachment: AttachmentInfo
    let service: MailService
    let status: (Bool, String?) -> Void
    var writing = false
    init(attachment: AttachmentInfo, service: MailService, status: @escaping (Bool, String?) -> Void) {
        self.attachment = attachment; self.service = service; self.status = status
        super.init()
        Self.active[id] = self
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            self?.releaseUnused()
        }
    }
    func releaseUnused() { if !writing { Self.active[id] = nil } }
    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }
    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        MainActor.assumeIsolated { MailService.safeFilename(attachment.filename) }
    }
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        let completion = PromiseCompletion(completionHandler)
        Task { @MainActor in
            writing = true; status(true, nil)
            defer { status(false, nil); Self.active[id] = nil }
            do {
                let source = try await service.attachmentFile(attachment.id)
                // copyItem refuses existing destinations; never silently overwrite.
                try await Task.detached {
                    try FileManager.default.copyItem(at: source, to: url)
                }.value
                completion.call(nil)
            } catch {
                status(false, L10n.tr("附件拖出失败：\(error.localizedDescription)"))
                completion.call(error)
            }
        }
    }
}
private final class PromiseCompletion: @unchecked Sendable {
    let callback: (Error?) -> Void
    init(_ callback: @escaping (Error?) -> Void) { self.callback = callback }
    func call(_ error: Error?) { callback(error) }
}
