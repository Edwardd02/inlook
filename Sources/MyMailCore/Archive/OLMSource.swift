import Foundation

/// An Outlook for Mac .olm export (spec 009 research R903, contracts/import-formats.md):
/// `Accounts/<mailbox>/com.microsoft.__Messages/<folder>/…/message_NNNNN.xml`, attachments as separate entries.
struct OLMSource: ArchiveSourceReader {
    let url: URL
    let zip: ZipReader
    /// Message entries in a stable order (mailbox, folder path, name); positions index into this list.
    let messages: [Message]
    let nonMail: [ZipReader.Entry]

    var format: ArchiveFormat { .olm }

    struct Message: Sendable {
        var entry: ZipReader.Entry
        var mailbox: String
        var folders: [String]
    }

    static let messagesMarker = "com.microsoft.__Messages"
    static let nonMailFiles: Set<String> = ["Contacts.xml", "Calendar.xml", "Tasks.xml", "Notes.xml", "Groups.xml", "Categories.xml"]

    init(url: URL) throws {
        self.url = url
        do { zip = try ZipReader(url: url) } catch { throw ArchiveSourceError.unrecognized }
        var messages: [Message] = []
        var nonMail: [ZipReader.Entry] = []
        for e in zip.entries where !e.isDirectory {
            let parts = e.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let last = parts.last else { continue }
            if Self.nonMailFiles.contains(last) { nonMail.append(e); continue }
            guard let marker = parts.firstIndex(of: Self.messagesMarker), Self.isMessageFile(last) else { continue }
            var mailbox = parts.first == "Accounts" && marker >= 2 ? parts[1] : (marker >= 1 ? parts[marker - 1] : "")
            if mailbox.isEmpty { mailbox = url.deletingPathExtension().lastPathComponent }
            let folders = Array(parts[(marker + 1)..<(parts.count - 1)])
            messages.append(Message(entry: e, mailbox: mailbox, folders: folders))
        }
        guard !messages.isEmpty || !nonMail.isEmpty || zip.entries.contains(where: { $0.name.contains(Self.messagesMarker) }) else {
            throw ArchiveSourceError.unrecognized
        }
        guard !messages.isEmpty else { throw ArchiveSourceError.noMailInOLM }
        messages.sort {
            ($0.mailbox, $0.folders.joined(separator: "\u{1F}"), $0.entry.name) < ($1.mailbox, $1.folders.joined(separator: "\u{1F}"), $1.entry.name)
        }
        self.messages = messages
        self.nonMail = nonMail
    }

    /// `message_NNNNN.xml` (five digits in the exports seen; any number of digits is accepted).
    static func isMessageFile(_ name: String) -> Bool {
        name.wholeMatch(of: #/message_\d+\.xml/#) != nil
    }

    func scan() throws -> ArchiveScan {
        var byMailbox: [String: [String: Int]] = [:]
        var order: [String] = []
        var bytes: UInt64 = 0
        for m in messages {
            if byMailbox[m.mailbox] == nil { order.append(m.mailbox) }
            byMailbox[m.mailbox, default: [:]][m.folders.joined(separator: "\u{1F}"), default: 0] += 1
            bytes += m.entry.uncompressedSize
        }
        let attachmentBytes = zip.entries.filter { !$0.name.hasSuffix(".xml") && !$0.isDirectory }.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
        let mailboxes = order.map { name in
            ArchiveScan.Mailbox(name: name,
                                folders: byMailbox[name]!.sorted { $0.key < $1.key }.map {
                                    ArchiveScan.Folder(path: $0.key.isEmpty ? [] : $0.key.components(separatedBy: "\u{1F}"), count: $0.value)
                                })
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? Int64(zip.fileSize)
        return ArchiveScan(format: .olm, urls: [url], sourceName: url.deletingPathExtension().lastPathComponent, sourceBytes: size,
                           mailboxes: mailboxes, nonMailItems: nonMail.count,
                           bytesNeeded: Int64(Double(bytes + attachmentBytes) * 1.4), looseFiles: false)
    }

    func cursor(from position: Int64, options: ArchiveImportOptions) throws -> any ArchiveCursor {
        Cursor(source: self, index: Int(max(0, position)), mailbox: options.mailbox, mailboxFolders: options.mailboxFolders,
               countNonMail: options.countNonMail)
    }

    /// Positions: 0..<messages.count are messages; after them come the non-mail files (counted once, by the job
    /// that reads all mailboxes or the first mailbox).
    struct Cursor: ArchiveCursor {
        let source: OLMSource
        var index: Int
        let mailbox: String?
        var mailboxFolders = false
        var countNonMail = true

        mutating func next() throws -> ImportItem? {
            while index < source.messages.count {
                let m = source.messages[index]
                index += 1
                if let mailbox, m.mailbox != mailbox { continue }
                var item = source.item(m, position: Int64(index))
                if mailboxFolders { item.folderPath = [m.mailbox] + item.folderPath }
                return item
            }
            guard countNonMail else { return nil }
            let n = index - source.messages.count
            guard n < source.nonMail.count else { return nil }
            index += 1
            return ImportItem(content: .nonMail, folderPath: [], location: "olm:" + source.nonMail[n].name, position: Int64(index))
        }
    }

    func item(_ m: Message, position: Int64) -> ImportItem {
        let location = "olm:" + m.entry.name
        let xml: [UInt8]
        do { xml = try zip.data(of: m.entry) } catch {
            return ImportItem(content: .failure(Self.reason(error), subject: "", size: Int(m.entry.uncompressedSize)),
                              folderPath: m.folders, location: location, position: position)
        }
        let parsed: OLMMessage?
        do { parsed = try OLMMessage.parse(xml) } catch {
            return ImportItem(content: .failure(.unreadable, subject: "", size: xml.count), folderPath: m.folders, location: location, position: position)
        }
        guard let message = parsed else {
            return ImportItem(content: .failure(.notMail, subject: "", size: xml.count), folderPath: m.folders, location: location, position: position)
        }
        let built = message.rfc822 { path in
            guard let entry = zip.entry(named: path) ?? zip.entry(named: path.hasPrefix("/") ? String(path.dropFirst()) : "/" + path) else { return nil }
            return try? zip.data(of: entry)
        }
        var item = ImportItem(content: .mail(built.raw), folderPath: m.folders, location: location, position: position,
                              seen: message.isRead, flagged: message.isFlagged,
                              fallbackDates: [message.receivedTime].compactMap { $0 })
        if !built.missing.isEmpty { item.warnings = [.missingAttachment] }
        return item
    }

    static func reason(_ error: Error) -> ArchiveFailureReason {
        switch error as? ZipReader.ZipError {
        case .encrypted?: return .encryptedEntry
        case .unsupportedMethod?: return .unsupportedCompression
        case .tooLarge?: return .tooLarge
        default: return .unreadable
        }
    }

    func rawItem(at location: String) throws -> [UInt8] {
        guard location.hasPrefix("olm:"), let e = zip.entry(named: String(location.dropFirst(4))) else { throw ArchiveSourceError.missing }
        return try zip.data(of: e)
    }
}
