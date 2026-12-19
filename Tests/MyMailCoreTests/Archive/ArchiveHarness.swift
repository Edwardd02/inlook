import Foundation
@testable import MyMailCore

/// A MailService for archive tests, plus helpers to import a source and wait for it.
struct ArchiveHarness {
    let harness: ServiceHarness
    let server: FakeIMAPServer
    var service: MailService { harness.service }
    var store: MailStore { harness.store }
    var directory: URL { harness.directory }
    let sources: URL

    init(disk: @escaping @Sendable (URL) -> Int64 = { _ in Int64.max }, now: @escaping @Sendable () -> Date = { Date() }) throws {
        server = FakeIMAPServer()
        harness = try ServiceHarness(server, disk: disk, now: now)
        sources = makeTempDirectory()
    }

    /// Scans, starts and waits for the import. Returns the archive id.
    @discardableResult
    func importArchive(_ urls: [URL], name: String = "测试存档", into existing: String? = nil, mailboxes: [String] = [],
                       separate: Bool = true, folder: [String] = []) async throws -> String {
        let scan = try await service.scanArchive(urls)
        let target: ArchiveTarget = existing.map { .existing(accountID: $0) } ?? .newArchive(name: name)
        let ids = try await service.startArchiveImport(ArchiveImportRequest(scan: scan, mailboxes: mailboxes, target: target,
                                                                            separateArchives: separate, folder: folder))
        await service.waitForArchiveImports()
        return ids[0]
    }

    func latestImport(_ accountID: String) async -> ArchiveImportStatus? {
        await service.archiveImports(accountID: accountID).first
    }

    func messages(_ accountID: String, query: String = "") async throws -> [MessageSummary] {
        try await store.page(scope: .archive(accountID), query: query, offset: 0, limit: 10_000).items
    }

    func folderPaths(_ accountID: String) async -> [String: Int] {
        var out: [String: Int] = [:]
        for f in await service.archiveFolders(accountID: accountID) { out[f.path.joined(separator: "/")] = f.count }
        return out
    }

    func file(_ name: String) -> URL { sources.appendingPathComponent(name) }
}

extension MailService {
    /// Test helper: writes the given raw messages as .eml files under `folder/` and imports them as a new archive.
    func importTestArchive(_ messages: [(path: String, raw: String)], name: String = "旧邮箱") async throws -> String {
        let dir = makeTempDirectory().appendingPathComponent(name)
        for (i, m) in messages.enumerated() {
            try ArchiveFixtures.write(Array(m.raw.utf8), to: dir.appendingPathComponent("\(m.path)/\(i).eml"))
        }
        let scan = try await scanArchive([dir])
        let id = try await startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: name)))[0]
        await waitForArchiveImports()
        return id
    }
}
