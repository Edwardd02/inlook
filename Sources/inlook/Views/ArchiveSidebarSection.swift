import SwiftUI
import MyMailCore

/// The “存档” group of the sidebar (spec 009 contracts/ui.md §4): each archive with its folder tree, import
/// progress or state, and its right-click menu.
struct ArchiveSidebarSection: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: Account?
    @State private var newName = ""
    @State private var deleting: Account?

    var body: some View {
        if !model.archiveAccounts.isEmpty {
            Section {
                ForEach(model.archiveAccounts) { archive in
                    archiveRows(archive)
                }
            } header: {
                Text(L10n.tr("存档"))
            }
            .alert(L10n.tr("重命名存档"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { archive in
                TextField(L10n.tr("名称"), text: $newName)
                Button(L10n.tr("重命名")) {
                    let name = newName
                    Task { _ = await model.archives.rename(archive.id, to: name) }
                }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: { _ in
                Text(L10n.tr("名称需要 1 到 100 个字符。"))
            }
            .alert(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { archive in
                Button(L10n.tr("删除存档"), role: .destructive) { model.archives.delete(archive.id) }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: { archive in
                Text(deleteMessage(archive))
            }
        }
    }

    @ViewBuilder private func archiveRows(_ archive: Account) -> some View {
        let folders = model.archives.folders[archive.id] ?? []
        let total = folders.reduce(0) { $0 + $1.count }
        Label {
            HStack(spacing: 6) {
                Text(archive.displayName).lineLimit(1).truncationMode(.middle)
                Text(L10n.tr("存档"))
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "archivebox")
        }
        .badge(total)
        .help(archive.email.isEmpty ? archive.displayName : archive.email)
        .tag(SidebarItem.archive(archive.id))
        .contextMenu { actions(archive) }
        .dropDestination(for: URL.self) { urls, _ in
            model.archives.prepare(urls, target: archive.id)
            return true
        }
        ArchiveFolderRows(archiveID: archive.id, folders: folders, parent: nil, depth: 0, actions: { actions(archive) })
        ArchiveStatusLine(archive: archive)
            .selectionDisabled()
            .contextMenu { actions(archive) }
    }

    @ViewBuilder private func actions(_ archive: Account) -> some View {
        Button(L10n.tr("导入到此存档…")) { ArchiveImportPanel.choose { model.archives.prepare($0, target: archive.id) } }
        Button(L10n.tr("重命名…")) { newName = archive.displayName; renaming = archive }
        if let last = model.archives.latestImport(archive.id), last.state != .running {
            Button(L10n.tr("上次导入结果")) { model.archives.showResults(last.id) }
        }
        Divider()
        Button(L10n.tr("删除存档…"), role: .destructive) { deleting = archive }
    }

    private var deleteTitle: String {
        L10n.tr("删除存档“\(deleting?.displayName ?? "")”？")
    }

    private func deleteMessage(_ archive: Account) -> String {
        let usage = model.storage.archives.first { $0.accountID == archive.id }
        let count = usage?.messageCount ?? (model.archives.folders[archive.id] ?? []).reduce(0) { $0 + $1.count }
        let size = ByteCountFormatter.string(fromByteCount: usage?.bytes ?? 0, countStyle: .file)
        return L10n.tr("将删除 inlook 中这个存档的 \(count) 封邮件和附件（约 \(size)）。你的原始文件不受影响。删除后无法在 inlook 中恢复。")
    }
}

/// One level of an archive's folder tree, with its subfolders below.
struct ArchiveFolderRows: View {
    let archiveID: String
    let folders: [ArchiveFolderInfo]
    let parent: Int64?
    let depth: Int
    let actions: () -> AnyView

    init(archiveID: String, folders: [ArchiveFolderInfo], parent: Int64?, depth: Int, actions: @escaping () -> some View) {
        self.archiveID = archiveID
        self.folders = folders
        self.parent = parent
        self.depth = depth
        self.actions = { AnyView(actions()) }
    }

    var body: some View {
        ForEach(folders.filter { $0.parentID == parent }) { folder in
            Label(folder.name, systemImage: "folder")
                .lineLimit(1)
                .badge(folder.count)
                .padding(.leading, CGFloat(depth + 1) * 12)
                .help(folder.path.joined(separator: " / "))
                .tag(SidebarItem.archiveFolder(archiveID, folder.id))
                .contextMenu { actions() }
            ArchiveFolderRows(archiveID: archiveID, folders: folders, parent: folder.id, depth: depth + 1, actions: actions)
        }
    }
}

/// Import progress or the state of a stopped import, under the archive's folders (contracts/ui.md §3).
struct ArchiveStatusLine: View {
    @Environment(AppModel.self) private var model
    let archive: Account

    var body: some View {
        if model.archives.deleting.contains(archive.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("正在删除…")).font(.caption).foregroundStyle(.secondary)
            }
        } else if let job = model.archives.runningImport(archive.id) {
            Button { model.archives.shownImport = job.id } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("正在导入 \(job.processed.formatted()) / \(max(job.total, job.processed).formatted())"))
                        .font(.caption).foregroundStyle(.secondary)
                    ProgressView(value: Double(job.processed), total: Double(max(job.total, job.processed, 1)))
                        .controlSize(.mini)
                }
            }
            .buttonStyle(.plain)
            .help(L10n.tr("查看导入进度"))
        } else if let job = model.archives.latestImport(archive.id), job.state.canResume {
            VStack(alignment: .leading, spacing: 3) {
                Text(ArchiveText.state(job)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Button(L10n.tr("继续导入")) { model.archives.resume(job.id) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }
}

/// Shared wording for import states.
enum ArchiveText {
    static func state(_ job: ArchiveImportStatus) -> String {
        switch job.state {
        case .running: return L10n.tr("正在导入")
        case .completed: return L10n.tr("导入完成")
        case .cancelled: return L10n.tr("已取消，已导入 \(job.imported.formatted()) 封")
        case .interrupted: return L10n.tr("导入已中断，已导入 \(job.imported.formatted()) 封")
        case .pausedDisk: return job.error ?? L10n.tr("磁盘空间不足，导入已暂停")
        case .failed: return job.error ?? L10n.tr("导入失败")
        }
    }
}

/// The open panel for choosing what to import (contracts/ui.md §1).
enum ArchiveImportPanel {
    @MainActor static func choose(_ done: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入邮件存档")
        panel.message = L10n.tr("选择 Outlook for Mac 导出的 .olm、.mbox 或 .eml 文件，或包含它们的文件夹。")
        panel.prompt = L10n.tr("导入")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        done(panel.urls)
    }
}
