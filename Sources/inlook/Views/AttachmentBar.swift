import AppKit
import SwiftUI
import MyMailCore

/// File name + size; click to open (downloaded on demand), or save a copy (FR-023).
struct AttachmentBar: View {
    @Environment(AppModel.self) private var model
    let attachments: [AttachmentInfo]
    @State private var downloading: Set<Int64> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 8) {
                    ForEach(attachments) { a in
                        HStack(spacing: 3) {
                        Button { open(a) } label: {
                            HStack(spacing: 6) {
                                if downloading.contains(a.id) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "paperclip")
                                }
                                Text(a.filename).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(a.approximateSize), countStyle: .file))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.quaternary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(downloading.contains(a.id))
                        .help(L10n.tr("点击打开"))
                        .contextMenu {
                            Button(L10n.tr("打开")) { open(a) }
                            Button(L10n.tr("存储…")) { save(a) }
                        }
                        if let service = model.service {
                            AttachmentDragSource(attachment: a, service: service) { busy, message in
                                if busy { downloading.insert(a.id) } else { downloading.remove(a.id) }
                                if let message { error = message }
                            }.frame(width: 20, height: 24)
                        }
                        }
                    }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func fetch(_ a: AttachmentInfo) async -> URL? {
        guard let service = model.service else { return nil }
        downloading.insert(a.id)
        defer { downloading.remove(a.id) }
        do {
            error = nil
            let url = try await service.attachmentFile(a.id)
            model.updateStorage()
            return url
        } catch let e as MailError {
            error = "\(e.userMessage)：\(e.advice)"
        } catch {
            self.error = error.localizedDescription
        }
        return nil
    }

    private func open(_ a: AttachmentInfo) {
        Task {
            if let url = await fetch(a) { NSWorkspace.shared.open(url) }
        }
    }

    private func save(_ a: AttachmentInfo) {
        Task {
            guard let source = await fetch(a) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = source.lastPathComponent
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: source, to: dest)
            } catch {
                self.error = L10n.tr("保存失败：\(error.localizedDescription)")
            }
        }
    }
}

/// Lays chips out left to right and wraps onto new lines, so every attachment stays visible.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width?.isFinite == true ? proposal.width! : width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let w = min(size.width, width)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + w > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + w
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
