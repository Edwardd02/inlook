import SwiftUI
import MyMailCore

/// The confirmation step before an import (spec 009 contracts/ui.md §2): what was found, where it goes,
/// and whether there is room.
struct ArchiveImportSheet: View {
    @Environment(AppModel.self) private var model
    let scan: ArchiveScan
    @State private var selected: Set<String> = []
    @State private var toExisting = false
    @State private var existingID: String?
    @State private var name = ""
    @State private var separate = true
    @State private var folderName = L10n.tr("导入的邮件")
    @State private var starting = false

    private var multipleMailboxes: Bool { scan.format == .olm && scan.mailboxes.count > 1 }
    private var chosenCount: Int {
        scan.mailboxes.filter { selected.contains($0.name) }.reduce(0) { $0 + $1.messageCount }
    }
    private var available: Int64 {
        guard let dir = model.service?.directory else { return Int64.max }
        return MailEnvironment.systemAvailableBytes(dir)
    }
    private var enoughSpace: Bool { scan.bytesNeeded <= available - 1024 * 1024 * 1024 }
    private var nameValid: Bool {
        toExisting ? existingID != nil : !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 100
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("导入邮件存档")).font(.title2.bold())
            source
            Divider()
            found
            Divider()
            target
            space
            if let error = model.archives.startError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button(L10n.tr("取消"), role: .cancel) { model.archives.cancelPending() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("开始导入")) { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(starting || !enoughSpace || !nameValid || (scan.format == .olm && selected.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: setUp)
    }

    private var source: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text(L10n.tr("来源")).foregroundStyle(.secondary)
                Text(scan.urls.count == 1 ? scan.urls[0].lastPathComponent : L10n.tr("\(scan.urls.count) 个文件")).lineLimit(1).truncationMode(.middle)
            }
            GridRow {
                Text(L10n.tr("格式")).foregroundStyle(.secondary)
                Text(formatName + " · " + ByteCountFormatter.string(fromByteCount: scan.sourceBytes, countStyle: .file))
            }
        }
    }

    private var formatName: String {
        switch scan.format {
        case .olm: return L10n.tr("Outlook for Mac 导出文件（.olm）")
        case .mbox: return L10n.tr("mbox 邮箱文件")
        case .eml: return scan.looseFiles ? L10n.tr("邮件文件（.eml）") : L10n.tr("邮件文件夹")
        }
    }

    private var found: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("识别到 \(scan.messageCount.formatted()) 封邮件")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(scan.mailboxes) { mailbox in
                        DisclosureGroup {
                            ForEach(mailbox.folders, id: \.self) { folder in
                                HStack {
                                    Text(folder.path.isEmpty ? L10n.tr("（顶层）") : folder.path.joined(separator: " / "))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(folder.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .font(.callout)
                                .padding(.leading, 4)
                            }
                        } label: {
                            if scan.format == .olm {
                                Toggle(isOn: Binding(get: { selected.contains(mailbox.name) },
                                                     set: { if $0 { selected.insert(mailbox.name) } else { selected.remove(mailbox.name) } })) {
                                    Text(L10n.tr("\(mailbox.name)（\(mailbox.messageCount.formatted()) 封）"))
                                }
                            } else {
                                Text(L10n.tr("\(mailbox.name)（\(mailbox.messageCount.formatted()) 封）"))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 180)
            if scan.nonMailItems > 0 {
                Text(L10n.tr("将跳过 \(scan.nonMailItems) 项联系人、日历等内容。")).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var target: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("导入到")).font(.headline)
            Picker("", selection: $toExisting) {
                Text(L10n.tr("新建存档账号")).tag(false)
                Text(L10n.tr("已有存档")).tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(model.archiveAccounts.isEmpty)
            if toExisting {
                Picker(L10n.tr("存档"), selection: $existingID) {
                    ForEach(model.archiveAccounts) { Text($0.displayName).tag(Optional($0.id)) }
                }
            } else if multipleMailboxes && selected.count > 1 {
                Picker("", selection: $separate) {
                    Text(L10n.tr("每个邮箱建立一个存档")).tag(true)
                    Text(L10n.tr("合并为一个存档")).tag(false)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if !separate { TextField(L10n.tr("名称"), text: $name) }
            } else {
                TextField(L10n.tr("名称"), text: $name)
            }
            if scan.looseFiles {
                TextField(L10n.tr("文件夹"), text: $folderName)
            }
        }
    }

    private var space: some View {
        let f = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return Group {
            if enoughSpace {
                Text(L10n.tr("预计需要 \(f(scan.bytesNeeded))，可用 \(f(available))")).font(.callout).foregroundStyle(.secondary)
            } else {
                Label(L10n.tr("磁盘空间不足：预计需要 \(f(scan.bytesNeeded))，可用 \(f(available))。请先清理磁盘空间。"),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
            }
        }
    }

    private func setUp() {
        selected = Set(scan.mailboxes.map(\.name))
        name = MailService.defaultArchiveName(scan)
        if let preferred = model.archives.preferredTarget, model.archiveAccounts.contains(where: { $0.id == preferred }) {
            toExisting = true
            existingID = preferred
        } else {
            existingID = model.archiveAccounts.first?.id
        }
    }

    private func start() {
        starting = true
        let target: ArchiveTarget = toExisting && existingID != nil ? .existing(accountID: existingID!) : .newArchive(name: name)
        let folder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ArchiveImportRequest(scan: scan, mailboxes: scan.format == .olm ? Array(selected) : [], target: target,
                                           separateArchives: separate, folder: folder.isEmpty ? [] : [folder])
        Task {
            if let id = await model.archives.start(request) {
                await model.reloadAccounts()
                model.sidebarSelection = .archive(id)
            }
            starting = false
        }
    }
}
