import Foundation

/// Buffered line reader over a file, tracking the file offset of each line.
struct LineReader {
    private let handle: FileHandle
    private var buffer: [UInt8] = []
    private var start = 0
    private(set) var offset: Int64
    private var eof = false
    static let chunk = 64 * 1024

    init(url: URL, offset: Int64) throws {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw ArchiveSourceError.missing }
        handle = h
        self.offset = offset
        try h.seek(toOffset: UInt64(max(0, offset)))
    }

    func close() { try? handle.close() }

    /// The next line including its terminator, and the offset where it starts. Nil at end of file.
    mutating func next() throws -> (line: ArraySlice<UInt8>, at: Int64)? {
        while true {
            if let nl = buffer[start...].firstIndex(of: 10) {
                let line = buffer[start...nl]
                let at = offset
                offset += Int64(line.count)
                start = nl + 1
                return (line, at)
            }
            if eof {
                guard start < buffer.count else { return nil }
                let line = buffer[start...]
                let at = offset
                offset += Int64(line.count)
                start = buffer.count
                return (line, at)
            }
            if start > 0 { buffer.removeFirst(start); start = 0 }
            guard let data = try handle.read(upToCount: Self.chunk), !data.isEmpty else { eof = true; continue }
            buffer.append(contentsOf: data)
        }
    }
}

/// Read and flag hints from mbox status headers (spec 009 research R905).
enum MailboxFlags {
    static func from(_ raw: [UInt8]) -> (seen: Bool?, flagged: Bool) {
        let end = MIMEParser.indexOf(raw, [13, 10, 13, 10]) ?? MIMEParser.indexOf(raw, [10, 10]) ?? min(raw.count, 64 * 1024)
        let text = String(decoding: raw[0..<min(end, raw.count)], as: UTF8.self)
        var seen: Bool?
        var flagged = false
        // "\r\n" is one Character in Swift, so split on scalars via CharacterSet.
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch name {
            case "status": if value.contains("R") { seen = true } else if seen == nil { seen = false }
            case "x-status": if value.contains("F") { flagged = true }
            case "x-mozilla-status":
                if let bits = Int(value, radix: 16) {
                    seen = bits & 0x0001 != 0
                    if bits & 0x0004 != 0 { flagged = true }
                }
            default: break
            }
        }
        return (seen, flagged)
    }
}

/// An mbox file, an Apple Mail .mbox package (its `mbox` file), or a Thunderbird folder file (spec 009 R905).
/// Messages are split at `From ` lines at the start of the file or after an empty line; one level of `>From `
/// quoting is removed. Positions are byte offsets of the next message's `From ` line.
struct MboxSource: ArchiveSourceReader {
    let url: URL
    /// Folder name of this mbox (file or package name without extension).
    let name: String
    /// Folders above this one when it sits inside an .eml directory.
    var parents: [String] = []

    var format: ArchiveFormat { .mbox }

    init(url: URL, parents: [String] = []) {
        self.url = url
        let base = url.deletingPathExtension().lastPathComponent
        name = base.isEmpty ? url.lastPathComponent : base
        self.parents = parents
    }

    /// The file holding the messages.
    var file: URL {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return isDirectory.boolValue ? url.appendingPathComponent("mbox") : url
    }

    static func looksLikeMbox(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ext == "mbox" || ext == "mbx" || ext.isEmpty else { return false }
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 5)).map { [UInt8]($0) == Array("From ".utf8) } ?? false
    }

    static func isSeparator(_ line: ArraySlice<UInt8>) -> Bool {
        line.count >= 5 && line.prefix(5).elementsEqual("From ".utf8)
    }

    static func isBlank(_ line: ArraySlice<UInt8>) -> Bool {
        line.allSatisfy { $0 == 10 || $0 == 13 }
    }

    /// Date in the separator line: `From sender Tue Mar 18 12:00:00 2008` (asctime, local time).
    static func separatorDate(_ line: ArraySlice<UInt8>) -> Date? {
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count >= 7 else { return nil }
        let tail = words.suffix(5).joined(separator: " ")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // The separator carries no zone; read it as UTC, like .olm times, so results do not depend on this Mac's zone.
        f.timeZone = TimeZone(identifier: "UTC")
        for format in ["EEE MMM d HH:mm:ss yyyy", "EEE MMM dd HH:mm:ss yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: tail) { return d }
        }
        return nil
    }

    /// Number of messages (reads the whole file once).
    func count() throws -> Int {
        var reader = try LineReader(url: file, offset: 0)
        defer { reader.close() }
        var n = 0
        var previousBlank = true
        while let (line, _) = try reader.next() {
            if previousBlank, Self.isSeparator(line) { n += 1 }
            previousBlank = Self.isBlank(line)
        }
        return n
    }

    func scan() throws -> ArchiveScan {
        let n = try count()
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return ArchiveScan(format: .mbox, urls: [url], sourceName: name, sourceBytes: size,
                           mailboxes: [ArchiveScan.Mailbox(name: name, folders: [ArchiveScan.Folder(path: parents + [name], count: n)])],
                           nonMailItems: 0, bytesNeeded: Int64(Double(size) * 1.1), looseFiles: false)
    }

    func cursor(from position: Int64, options: ArchiveImportOptions) throws -> any ArchiveCursor {
        try Cursor(source: self, offset: position)
    }

    final class Cursor: ArchiveCursor {
        let source: MboxSource
        var reader: LineReader
        /// A separator line already read (the start of the next message).
        var pending: (line: ArraySlice<UInt8>, at: Int64)?
        var done = false
        /// Maps an inner offset to the position reported to the job (an .eml directory wraps mbox positions).
        var position: (Int64) -> Int64 = { $0 }

        init(source: MboxSource, offset: Int64) throws {
            self.source = source
            reader = try LineReader(url: source.file, offset: offset)
        }

        deinit { reader.close() }

        func next() throws -> ImportItem? {
            guard !done else { return nil }
            // Find the separator that starts the next message.
            var separator = pending
            pending = nil
            var previousBlank = true
            while separator == nil {
                guard let l = try reader.next() else { done = true; return nil }
                if previousBlank, MboxSource.isSeparator(l.line) { separator = l } else { previousBlank = MboxSource.isBlank(l.line) }
            }
            let start = separator!.at
            let fallback = MboxSource.separatorDate(separator!.line)
            var raw: [UInt8] = []
            var tooLarge = false
            var blankHeld: ArraySlice<UInt8>?
            previousBlank = false
            var end: Int64 = start
            while true {
                guard let l = try reader.next() else { done = true; end = reader.offset; break }
                if previousBlank, MboxSource.isSeparator(l.line) { pending = l; end = l.at; break }
                previousBlank = MboxSource.isBlank(l.line)
                // The empty line before a separator belongs to the mbox format, not the message: hold it back.
                if let held = blankHeld { if !tooLarge { raw += held }; blankHeld = nil }
                if previousBlank { blankHeld = l.line; continue }
                var line = l.line
                if line.first == UInt8(ascii: ">") {
                    let rest = line.drop { $0 == UInt8(ascii: ">") }
                    if rest.prefix(5).elementsEqual("From ".utf8) { line = line.dropFirst() }
                }
                if !tooLarge {
                    raw += line
                    if raw.count > archiveMaxMessageBytes { tooLarge = true; raw = [] }
                }
            }
            let location = "mbox:\(source.url.lastPathComponent)@\(start)"
            let folder = source.parents + [source.name]
            if tooLarge {
                return ImportItem(content: .failure(.tooLarge, subject: "", size: Int(end - start)), folderPath: folder,
                                  location: location, position: position(end))
            }
            let flags = MailboxFlags.from(raw)
            return ImportItem(content: .mail(raw), folderPath: folder, location: location, position: position(end),
                              seen: flags.seen, flagged: flags.flagged, fallbackDates: [fallback].compactMap { $0 })
        }
    }

    func rawItem(at location: String) throws -> [UInt8] {
        guard let at = location.split(separator: "@").last.flatMap({ Int64($0) }) else { throw ArchiveSourceError.missing }
        let c = try Cursor(source: self, offset: at)
        guard let item = try c.next(), case .mail(let raw) = item.content else { throw ArchiveSourceError.missing }
        return raw
    }
}
