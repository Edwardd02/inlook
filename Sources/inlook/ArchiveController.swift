import AppKit
import Foundation
import Observation
import MyMailCore

/// Archives from the app's side (spec 009 contracts/ui.md): the confirmation step, import progress and results,
/// each archive's folder tree, rename and delete.
@MainActor @Observable
final class ArchiveController {
    /// The confirmation sheet's source, once scanned; `scanning` while it is being read.
    var pendingScan: ArchiveScan?
    var scanning = false
    /// Archive preselected when the import was started from an archive (right-click or drop on it).
    var preferredTarget: String?
    var scanError: String?
    var startError: String?
    /// Every job, newest first.
    var imports: [ArchiveImportStatus] = []
    /// Folder trees by archive id.
    var folders: [String: [ArchiveFolderInfo]] = [:]
    /// The job whose progress or results panel is open.
    var shownImport: Int64?
    var failures: [ArchiveFailure] = []
    var deleting = Set<String>()
    var error: String?

    private var service: MailService?
    private var reloadTask: Task<Void, Never>?
    /// Jobs whose summary was shown automatically once.
    private var announced = Set<Int64>()
    private var progressStarted: [Int64: (date: Date, processed: Int)] = [:]

    func start(service: MailService) async {
        guard self.service == nil else { return }
        self.service = service
        await reload()
    }

    func reload() async {
        guard let service else { return }
        imports = await service.archiveImports()
        var trees: [String: [ArchiveFolderInfo]] = [:]
        for a in await service.accounts() where a.isArchive {
            trees[a.id] = await service.archiveFolders(accountID: a.id)
        }
        folders = trees
    }

    func importChanged(_ status: ArchiveImportStatus) {
        if let i = imports.firstIndex(where: { $0.id == status.id }) { imports[i] = status } else { imports.insert(status, at: 0) }
        if status.state == .running, progressStarted[status.id] == nil { progressStarted[status.id] = (Date(), status.processed) }
        if status.state != .running, !announced.contains(status.id), progressStarted[status.id] != nil {
            announced.insert(status.id)
            if status.state == .completed, NSApp.isActive { shownImport = status.id }
        }
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            guard let service else { return }
            folders[status.accountID] = await service.archiveFolders(accountID: status.accountID)
        }
    }

    // MARK: Queries for the interface

    /// The latest job of an archive.
    func latestImport(_ accountID: String) -> ArchiveImportStatus? {
        imports.first { $0.accountID == accountID }
    }

    func runningImport(_ accountID: String) -> ArchiveImportStatus? {
        imports.first { $0.accountID == accountID && $0.state == .running }
    }

    /// Seconds left, from the rate since this job started in this session; nil until there is enough to go on.
    func remainingSeconds(_ s: ArchiveImportStatus) -> Double? {
        guard let start = progressStarted[s.id] else { return nil }
        let done = s.processed - start.processed
        let elapsed = Date().timeIntervalSince(start.date)
        guard done >= 20, elapsed >= 3, s.total > s.processed else { return nil }
        return Double(s.total - s.processed) * elapsed / Double(done)
    }

    // MARK: Import flow

    /// Scans the selection and opens the confirmation sheet, or shows why it cannot be imported.
    func prepare(_ urls: [URL], target: String? = nil) {
        guard let service, !urls.isEmpty else { return }
        scanning = true
        scanError = nil
        startError = nil
        preferredTarget = target
        Task {
            defer { scanning = false }
            do {
                pendingScan = try await service.scanArchive(urls)
            } catch let e as ArchiveSourceError {
                scanError = e.userMessage
            } catch {
                scanError = ArchiveSourceError.unrecognized.userMessage
            }
        }
    }

    func cancelPending() {
        pendingScan = nil
        preferredTarget = nil
        startError = nil
    }

    /// Starts the import; returns the archive to select in the sidebar.
    func start(_ request: ArchiveImportRequest) async -> String? {
        guard let service else { return nil }
        do {
            let ids = try await service.startArchiveImport(request)
            pendingScan = nil
            preferredTarget = nil
            await reload()
            return ids.first
        } catch let e as ArchiveSourceError {
            startError = e.userMessage
        } catch let e as MailError {
            startError = e.userMessage
        } catch {
            startError = error.localizedDescription
        }
        return nil
    }

    func cancel(_ id: Int64) {
        guard let service else { return }
        Task { await service.cancelArchiveImport(id) }
    }

    func resume(_ id: Int64) {
        guard let service else { return }
        Task {
            do {
                try await service.resumeArchiveImport(id)
                progressStarted[id] = nil
                announced.remove(id)
                await reload()
            } catch let e as ArchiveSourceError {
                error = e.userMessage
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func showResults(_ id: Int64) {
        shownImport = id
        loadFailures(id)
    }

    func loadFailures(_ id: Int64) {
        guard let service else { return }
        Task { failures = await service.archiveFailures(importID: id) }
    }

    func clearFailures(_ id: Int64) {
        guard let service else { return }
        Task {
            await service.clearArchiveFailures(importID: id)
            failures = []
            await reload()
        }
    }

    /// Saves a failure's original bytes where the user chooses.
    func saveOriginal(_ failure: ArchiveFailure) {
        guard let service else { return }
        Task {
            do {
                let bytes = try await service.archiveFailureContent(failure)
                let panel = NSSavePanel()
                let base = URL(fileURLWithPath: String(failure.location.split(separator: ":", maxSplits: 1).last ?? "")).lastPathComponent
                panel.nameFieldStringValue = MailService.safeFilename(base.isEmpty ? "message" : base)
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try Data(bytes).write(to: url, options: .atomic)
            } catch let e as ArchiveSourceError {
                error = e.userMessage
            } catch {
                self.error = L10n.tr("无法另存：\(error.localizedDescription)")
            }
        }
    }

    // MARK: Managing archives

    func rename(_ accountID: String, to name: String) async -> Bool {
        guard let service else { return false }
        do {
            try await service.renameArchive(accountID, to: name)
            return true
        } catch let e as MailError {
            error = e.userMessage
        } catch {
            self.error = error.localizedDescription
        }
        return false
    }

    func delete(_ accountID: String) {
        guard let service else { return }
        deleting.insert(accountID)
        Task {
            await service.deleteArchive(accountID)
            deleting.remove(accountID)
            folders[accountID] = nil
            await reload()
        }
    }
}
