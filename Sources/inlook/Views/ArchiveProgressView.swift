import SwiftUI
import MyMailCore

/// Import progress while running; the summary and failure list afterwards (spec 009 contracts/ui.md §3).
struct ArchiveProgressView: View {
    @Environment(AppModel.self) private var model
    let importID: Int64
    @State private var stopping = false
    @State private var showingFailures = false
    @State private var selectedFailure: ArchiveFailure.ID?

    private var job: ArchiveImportStatus? { model.archives.imports.first { $0.id == importID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let job {
                header(job)
                if job.state == .running { running(job) } else { summary(job) }
            } else {
                Text(L10n.tr("找不到这次导入的记录")).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if let job, job.state.canResume {
                    Button(L10n.tr("继续导入")) { model.archives.resume(job.id) }
                }
                Button(L10n.tr("完成")) { model.archives.shownImport = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: showingFailures ? 620 : 460)
        .onAppear { model.archives.loadFailures(importID) }
        .onChange(of: job?.state) { if job?.state != .running { stopping = false; model.archives.loadFailures(importID) } }
    }

    private func header(_ job: ArchiveImportStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.state == .running ? L10n.tr("正在导入") : L10n.tr("导入结果")).font(.title2.bold())
            Text(L10n.tr("\(job.sourceName) → \(model.account(job.accountID)?.displayName ?? L10n.tr("存档"))"))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }

    private func running(_ job: ArchiveImportStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: Double(job.processed), total: Double(max(job.total, job.processed, 1)))
            HStack {
                Text(L10n.tr("已处理 \(job.processed.formatted()) / \(max(job.total, job.processed).formatted())")).monospacedDigit()
                Spacer()
                if let seconds = model.archives.remainingSeconds(job) {
                    Text(L10n.tr("预计还需 \(Self.duration(seconds))")).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            if let folder = job.currentFolder, !folder.isEmpty {
                Text(L10n.tr("当前文件夹：\(folder)")).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text(L10n.tr("可以关闭此窗口，导入会在后台继续；导入期间可以正常使用 inlook。")).font(.caption).foregroundStyle(.secondary)
            Button(stopping ? L10n.tr("正在停止…") : L10n.tr("取消导入"), role: .destructive) {
                stopping = true
                model.archives.cancel(job.id)
            }
            .disabled(stopping)
        }
    }

    private func summary(_ job: ArchiveImportStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if job.state != .completed {
                Label(ArchiveText.state(job), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                if job.state == .cancelled || job.state == .interrupted {
                    Text(L10n.tr("已导入 \(job.imported.formatted()) 封。再次导入同一文件可继续，已导入的邮件不会重复。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if job.imported == 0 && job.duplicates > 0 && job.failed == 0 {
                Label(L10n.tr("全部 \(job.duplicates.formatted()) 封已存在"), systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row(L10n.tr("新导入"), job.imported)
                row(L10n.tr("已存在（跳过）"), job.duplicates)
                row(L10n.tr("非邮件内容（跳过）"), job.skippedNonMail)
                row(L10n.tr("失败"), job.failed)
                row(L10n.tr("部分导入"), job.partial)
                row(L10n.tr("日期不确定"), job.dateUncertain)
            }
            .font(.callout)
            if !model.archives.failures.isEmpty {
                DisclosureGroup(L10n.tr("查看失败清单（\(model.archives.failures.count)）"), isExpanded: $showingFailures) {
                    failureList
                }
            }
        }
    }

    @ViewBuilder private func row(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value.formatted()).monospacedDigit()
        }
    }

    private var failureList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Table(model.archives.failures, selection: $selectedFailure) {
                TableColumn(L10n.tr("位置")) { Text(Self.location($0.location)).lineLimit(1).truncationMode(.middle).help($0.location) }
                TableColumn(L10n.tr("主题")) { Text($0.subject.isEmpty ? "—" : $0.subject).lineLimit(1) }
                TableColumn(L10n.tr("原因")) { Text($0.reason.userText).lineLimit(2) }
            }
            .frame(height: 180)
            HStack {
                Button(L10n.tr("另存原始内容…")) {
                    if let f = model.archives.failures.first(where: { $0.id == selectedFailure }) { model.archives.saveOriginal(f) }
                }
                .disabled(selectedFailure == nil)
                Spacer()
                Button(L10n.tr("清除记录")) { model.archives.clearFailures(importID) }
            }
            if let error = model.archives.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    /// The readable part of a location: the file or entry name.
    static func location(_ l: String) -> String {
        let value = l.split(separator: ":", maxSplits: 1).last.map(String.init) ?? l
        return value.split(separator: "/").suffix(2).joined(separator: "/")
    }

    static func duration(_ seconds: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .short
        f.maximumUnitCount = 2
        return f.string(from: max(1, seconds)) ?? ""
    }
}
