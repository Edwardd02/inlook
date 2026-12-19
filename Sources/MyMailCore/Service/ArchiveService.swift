import Foundation

/// Where an import goes (spec 009 contracts/ui.md §2).
public enum ArchiveTarget: Sendable, Equatable {
    case newArchive(name: String)
    case existing(accountID: String)
}

/// What the confirmation step decided.
public struct ArchiveImportRequest: Sendable, Equatable {
    public var scan: ArchiveScan
    /// .olm: the mailboxes to import (by `ArchiveScan.Mailbox.name`); empty means all.
    public var mailboxes: [String]
    public var target: ArchiveTarget
    /// .olm with several mailboxes and a new archive: one archive per mailbox (true) or one merged archive.
    public var separateArchives: Bool
    /// Loose .eml files: the archive folder to put them in.
    public var folder: [String]

    public init(scan: ArchiveScan, mailboxes: [String] = [], target: ArchiveTarget, separateArchives: Bool = true, folder: [String] = []) {
        self.scan = scan
        self.mailboxes = mailboxes
        self.target = target
        self.separateArchives = separateArchives
        self.folder = folder
    }
}

/// One folder of an archive, for the sidebar tree (contracts/ui.md §4).
public struct ArchiveFolderInfo: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var parentID: Int64?
    public var name: String
    public var path: [String]
    public var count: Int
}

/// Keeps one disk-space margin for the rest of the Mac (contracts/import-formats.md §2).
let archiveSpaceMargin: Int64 = 1024 * 1024 * 1024

extension MailService {
    // MARK: Scanning and starting

    /// Recognizes the selection and reads its metadata without importing anything (contracts/import-formats.md §1–2).
    public func scanArchive(_ urls: [URL]) async throws -> ArchiveScan {
        try await Task.detached(priority: .userInitiated) {
            try ArchiveSources.open(urls).scan()
        }.value
    }

    /// The default name of a new archive (data-model.md Account.display_name): the mailbox address, else the file name.
    public nonisolated static func defaultArchiveName(_ scan: ArchiveScan, mailbox: String? = nil) -> String {
        let candidate = mailbox ?? (scan.format == .olm && scan.mailboxes.count == 1 ? scan.mailboxes[0].name : scan.sourceName)
        return MailStore.validArchiveName(candidate) ?? MailStore.validArchiveName(scan.sourceName) ?? L10n.tr("存档")
    }

    /// Creates the archive(s) and queues the jobs; the import runs in the background. Returns the archive ids.
    @discardableResult
    public func startArchiveImport(_ request: ArchiveImportRequest) async throws -> [String] {
        let scan = request.scan
        let available = env.availableDiskBytes(directory)
        if scan.bytesNeeded > available - archiveSpaceMargin {
            throw ArchiveSourceError.notEnoughSpace(needed: scan.bytesNeeded, available: max(0, available - archiveSpaceMargin))
        }
        let now = env.now()
        var created: [String] = []
        func existing(_ id: String) async throws -> String {
            guard let a = await account(id), a.isArchive else { throw MailError.invalidAccount(L10n.tr("找不到这个存档")) }
            return id
        }
        var jobs: [(account: String, mailbox: String, options: ArchiveImportOptions, total: Int)] = []
        switch scan.format {
        case .olm:
            let chosen = scan.mailboxes.filter { request.mailboxes.isEmpty || request.mailboxes.contains($0.name) }
            guard !chosen.isEmpty else { throw MailError.invalidAccount(L10n.tr("请至少选择一个邮箱")) }
            switch request.target {
            case .newArchive(let name) where chosen.count > 1 && request.separateArchives:
                for (i, m) in chosen.enumerated() {
                    let id = try await createArchive(i == 0 && name != Self.defaultArchiveName(scan) ? name : Self.defaultArchiveName(scan, mailbox: m.name),
                                                     address: m.name, at: now)
                    created.append(id)
                    jobs.append((id, m.name, ArchiveImportOptions(mailbox: m.name, countNonMail: i == 0), m.messageCount))
                }
            case .newArchive(let name):
                let id = try await createArchive(name, address: chosen.count == 1 ? chosen[0].name : "", at: now)
                created.append(id)
                for (i, m) in chosen.enumerated() {
                    jobs.append((id, m.name, ArchiveImportOptions(mailbox: m.name, mailboxFolders: chosen.count > 1, countNonMail: i == 0), m.messageCount))
                }
            case .existing(let accountID):
                let id = try await existing(accountID)
                for (i, m) in chosen.enumerated() {
                    jobs.append((id, m.name, ArchiveImportOptions(mailbox: m.name, mailboxFolders: chosen.count > 1, countNonMail: i == 0), m.messageCount))
                }
            }
        case .eml, .mbox:
            let id: String
            switch request.target {
            case .newArchive(let name):
                id = try await createArchive(name, address: "", at: now)
                created.append(id)
            case .existing(let accountID): id = try await existing(accountID)
            }
            var options = ArchiveImportOptions()
            if scan.looseFiles {
                options.flatten = true
                options.prefix = request.folder.isEmpty ? [L10n.tr("导入的邮件")] : request.folder
            }
            jobs.append((id, "", options, scan.messageCount))
        }
        for job in jobs {
            _ = try await store.createImport(accountID: job.account, format: scan.format, urls: scan.urls, mailbox: job.mailbox,
                                             options: job.options, total: job.total, bytesNeeded: scan.bytesNeeded, at: now)
        }
        for id in Set(jobs.map(\.account)) {
            try? await store.appendArchiveSource(id, format: scan.format, name: scan.sourceName, at: now)
        }
        if !created.isEmpty { emit(.accountsChanged) }
        await archiveImporter.kick()
        return created.isEmpty ? Array(Set(jobs.map(\.account))) : created
    }

    private func createArchive(_ name: String, address: String, at now: Date) async throws -> String {
        guard let n = MailStore.validArchiveName(name) else { throw MailError.invalidAccount(L10n.tr("名称需要 1 到 100 个字符")) }
        let account = Account.archive(name: n, email: address.contains("@") ? address : "", createdAt: now)
        try await store.createArchive(account)
        return account.id
    }

    // MARK: Jobs

    public func cancelArchiveImport(_ id: Int64) async {
        await archiveImporter.cancel(id)
    }

    /// Continues a cancelled, interrupted, paused or failed job from where it stopped (FR-908).
    public func resumeArchiveImport(_ id: Int64) async throws {
        guard let job = try await store.archiveJob(id), job.state.canResume else { return }
        for url in job.urls where !FileManager.default.fileExists(atPath: url.path) { throw ArchiveSourceError.missing }
        try await store.setImportState(id, .running, at: env.now())
        await archiveImporter.kick()
    }

    public func archiveImports(accountID: String? = nil) async -> [ArchiveImportStatus] {
        var list = (try? await store.imports(accountID: accountID)) ?? []
        for i in list.indices where list[i].state == .running {
            list[i].currentFolder = await archiveImporter.folderName(of: list[i].id)
        }
        return list
    }

    public func archiveFailures(importID: Int64) async -> [ArchiveFailure] {
        (try? await store.failures(importID: importID)) ?? []
    }

    public func clearArchiveFailures(importID: Int64) async {
        try? await store.clearFailures(importID: importID)
    }

    /// The original bytes behind a failure, read again from the source (data-model.md ArchiveImportFailure).
    public func archiveFailureContent(_ failure: ArchiveFailure) async throws -> [UInt8] {
        guard let job = try await store.archiveJob(failure.importID) else { throw ArchiveSourceError.missing }
        let location = failure.location
        return try await Task.detached {
            try ArchiveSources.open(job.urls).rawItem(at: location)
        }.value
    }

    /// Waits until queued imports are done (tests).
    func waitForArchiveImports() async {
        await archiveImporter.waitUntilIdle()
    }

    // MARK: Archives

    public func archiveFolders(accountID: String) async -> [ArchiveFolderInfo] {
        guard let folders = try? await store.archiveFolders(accountID: accountID) else { return [] }
        let counts = (try? await store.archiveFolderCounts(accountID: accountID)) ?? [:]
        return folders.map {
            let path = $0.path.components(separatedBy: archivePathSeparator)
            return ArchiveFolderInfo(id: $0.id, parentID: $0.parentID, name: $0.displayName, path: path, count: counts[$0.id] ?? 0)
        }
    }

    public func renameArchive(_ accountID: String, to name: String) async throws {
        try await store.renameArchive(accountID, to: name)
        emit(.accountsChanged)
    }

    /// Deletes the archive's local copy: records, index, pins, AI records, originals and cached attachments (FR-913).
    /// A running import of it is stopped first. The user's original files are never touched.
    public func deleteArchive(_ accountID: String) async {
        guard let a = await account(accountID), a.isArchive, removingAccounts.insert(accountID).inserted else { return }
        defer { removingAccounts.remove(accountID) }
        for job in (try? await store.imports(accountID: accountID)) ?? [] where job.state == .running {
            await archiveImporter.cancelAndWait(job.id)
        }
        do { _ = try await store.deleteAccountAndDrafts(accountID) } catch { return }
        archiveBlobs.removeAll(account: accountID)
        await purgeOrphanedCache()
        emit(.accountsChanged)
        emit(.messagesChanged(accountID))
    }

    func archiveUsage() async -> [ArchiveUsage] {
        var out: [ArchiveUsage] = []
        for a in await accounts() where a.isArchive {
            let db = (try? await store.archiveDatabaseEstimate(accountID: a.id)) ?? 0
            let count = (try? await store.archiveMessageCount(accountID: a.id)) ?? 0
            out.append(ArchiveUsage(accountID: a.id, name: a.displayName, messageCount: count,
                                    originalBytes: archiveBlobs.size(account: a.id), databaseBytes: db))
        }
        return out
    }
}
