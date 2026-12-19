import Foundation

/// Loose .eml files, or a folder of them with subfolders and .mbox files (spec 009 research R905,
/// contracts/import-formats.md §3). The selected folder is the top folder; each subfolder becomes a subfolder;
/// an .mbox inside becomes a folder at its level.
struct EMLSource: ArchiveSourceReader {
    enum Entry: Sendable {
        case eml(URL, folders: [String])
        case mbox(MboxSource)
    }

    let urls: [URL]
    let entries: [Entry]
    let isDirectory: Bool
    let rootName: String

    var format: ArchiveFormat { .eml }

    /// Positions: entry index in the upper bits, the offset inside an mbox in the lower 40 bits.
    static let shift: Int64 = 40

    init(files: [URL]) throws {
        urls = files
        isDirectory = false
        rootName = files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : L10n.tr("导入的邮件")
        entries = files.sorted { $0.path < $1.path }.map { .eml($0, folders: []) }
    }

    init(directory: URL) throws {
        urls = [directory]
        isDirectory = true
        rootName = directory.lastPathComponent
        var found: [Entry] = []
        try Self.walk(directory, folders: [directory.lastPathComponent], into: &found)
        guard !found.isEmpty else { throw ArchiveSourceError.unrecognized }
        entries = found
    }

    private static func walk(_ dir: URL, folders: [String], into out: inout [Entry]) throws {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            throw ArchiveSourceError.unreadable(dir.lastPathComponent)
        }
        for url in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let name = url.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix(".") { continue }
            let ext = url.pathExtension.lowercased()
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if ext == "mbox", fm.fileExists(atPath: url.appendingPathComponent("mbox").path) {
                    out.append(.mbox(MboxSource(url: url, parents: folders)))
                    // An Apple Mail package can hold nested mailboxes.
                    try? walkPackage(url, folders: folders + [MboxSource(url: url).name], into: &out)
                } else {
                    try walk(url, folders: folders + [name], into: &out)
                }
            } else if ext == "eml" {
                out.append(.eml(url, folders: folders))
            } else if ext == "mbox" || ext == "mbx", MboxSource.looksLikeMbox(url) {
                out.append(.mbox(MboxSource(url: url, parents: folders)))
            }
        }
    }

    private static func walkPackage(_ package: URL, folders: [String], into out: inout [Entry]) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: package, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        for url in items where url.pathExtension.lowercased() == "mbox" && fm.fileExists(atPath: url.appendingPathComponent("mbox").path) {
            out.append(.mbox(MboxSource(url: url, parents: folders)))
            try? walkPackage(url, folders: folders + [MboxSource(url: url).name], into: &out)
        }
    }

    func scan() throws -> ArchiveScan {
        var counts: [[String]: Int] = [:]
        var bytes: Int64 = 0
        for e in entries {
            switch e {
            case .eml(let url, let folders):
                counts[folders, default: 0] += 1
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            case .mbox(let m):
                counts[m.parents + [m.name], default: 0] += try m.count()
                bytes += Int64((try? m.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        let folders = counts.sorted { $0.key.joined(separator: "\u{1F}") < $1.key.joined(separator: "\u{1F}") }
            .map { ArchiveScan.Folder(path: $0.key, count: $0.value) }
        return ArchiveScan(format: .eml, urls: urls, sourceName: rootName, sourceBytes: bytes,
                           mailboxes: [ArchiveScan.Mailbox(name: rootName, folders: folders)], nonMailItems: 0,
                           bytesNeeded: Int64(Double(bytes) * 1.1), looseFiles: !isDirectory)
    }

    func cursor(from position: Int64, options: ArchiveImportOptions) throws -> any ArchiveCursor {
        Cursor(source: self, index: Int(position >> Self.shift), inner: position & ((1 << Self.shift) - 1))
    }

    final class Cursor: ArchiveCursor {
        let source: EMLSource
        var index: Int
        var inner: Int64
        var mbox: MboxSource.Cursor?

        init(source: EMLSource, index: Int, inner: Int64) {
            self.source = source
            self.index = index
            self.inner = inner
        }

        func next() throws -> ImportItem? {
            while index < source.entries.count {
                switch source.entries[index] {
                case .eml(let url, let folders):
                    index += 1
                    inner = 0
                    return EMLSource.item(url, folders: folders, position: Int64(index) << EMLSource.shift)
                case .mbox(let m):
                    if mbox == nil {
                        do {
                            let c = try MboxSource.Cursor(source: m, offset: inner)
                            let base = Int64(index) << EMLSource.shift
                            c.position = { base | $0 }
                            mbox = c
                        } catch {
                            index += 1
                            inner = 0
                            return ImportItem(content: .failure(.unreadable, subject: "", size: 0), folderPath: m.parents + [m.name],
                                              location: "mbox:" + m.url.lastPathComponent, position: Int64(index) << EMLSource.shift)
                        }
                    }
                    if let item = try mbox?.next() { return item }
                    mbox = nil
                    index += 1
                    inner = 0
                }
            }
            return nil
        }
    }

    static func item(_ url: URL, folders: [String], position: Int64) -> ImportItem {
        let location = "eml:" + url.path
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= archiveMaxMessageBytes else {
            return ImportItem(content: .failure(.tooLarge, subject: "", size: size), folderPath: folders, location: location, position: position)
        }
        guard let data = try? Data(contentsOf: url) else {
            return ImportItem(content: .failure(.unreadable, subject: "", size: size), folderPath: folders, location: location, position: position)
        }
        let raw = [UInt8](data)
        let flags = MailboxFlags.from(raw)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        return ImportItem(content: .mail(raw), folderPath: folders, location: location, position: position,
                          seen: flags.seen, flagged: flags.flagged, fallbackDates: [ArchiveDedupe.receivedDate(raw), modified].compactMap { $0 })
    }

    func rawItem(at location: String) throws -> [UInt8] {
        if location.hasPrefix("eml:") {
            guard let data = FileManager.default.contents(atPath: String(location.dropFirst(4))) else { throw ArchiveSourceError.missing }
            return [UInt8](data)
        }
        for case .mbox(let m) in entries where location.hasPrefix("mbox:\(m.url.lastPathComponent)@") {
            return try m.rawItem(at: location)
        }
        throw ArchiveSourceError.missing
    }
}
