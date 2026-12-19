import Foundation

/// The three source formats (spec 009 contracts/import-formats.md; data-model.md ArchiveImport.format).
public enum ArchiveFormat: String, Codable, Sendable, Hashable {
    case olm, eml, mbox
}

/// Why one source item could not be imported (data-model.md ArchiveImportFailure.reason).
public enum ArchiveFailureReason: String, Codable, Sendable, Hashable, CaseIterable {
    case unreadable
    case notMail = "not_mail"
    case tooLarge = "too_large"
    case encryptedEntry = "encrypted_entry"
    case unsupportedCompression = "unsupported_compression"
    case missingAttachment = "missing_attachment"
    case writeFailed = "write_failed"

    public var userText: String {
        switch self {
        case .unreadable: return L10n.tr("无法读取：内容损坏或不是邮件格式")
        case .notMail: return L10n.tr("不是邮件")
        case .tooLarge: return L10n.tr("邮件过大（超过 200 MB）")
        case .encryptedEntry: return L10n.tr("文件中的这一项已加密，无法读取")
        case .unsupportedCompression: return L10n.tr("文件使用了不支持的压缩方式")
        case .missingAttachment: return L10n.tr("部分导入：找不到附件文件")
        case .writeFailed: return L10n.tr("无法写入本机存储")
        }
    }
}

/// Largest single message read into memory (contracts/import-formats.md §5 too_large).
let archiveMaxMessageBytes = 200 * 1024 * 1024

/// One item read from a source, in source order.
struct ImportItem: Sendable {
    enum Content: Sendable {
        /// A complete RFC 822 message.
        case mail([UInt8])
        /// Contacts, calendars and other non-mail content: counted, never imported.
        case nonMail
        /// The item could not be read at all.
        case failure(ArchiveFailureReason, subject: String, size: Int)
    }

    var content: Content
    /// Folder names from the top of the archive down; may be empty (then the job's target folder is used).
    var folderPath: [String]
    /// Where the item came from, for the failure list and troubleshooting (data-model.md ArchiveMessage.source).
    var location: String
    /// Resume position after this item (data-model.md ArchiveImport.resume_after).
    var position: Int64
    var seen: Bool?
    var flagged = false
    /// Dates to use when the message has no plausible Date header, best first (research R908).
    var fallbackDates: [Date] = []
    /// Problems that did not stop the import of this message (an .olm attachment that is missing).
    var warnings: [ArchiveFailureReason] = []
}

/// Reads items one by one, never the whole source at once.
protocol ArchiveCursor {
    mutating func next() throws -> ImportItem?
}

/// What the confirmation step shows about a source (contracts/import-formats.md §2).
public struct ArchiveScan: Sendable, Equatable {
    public struct Folder: Sendable, Equatable, Hashable {
        public var path: [String]
        public var count: Int
        public init(path: [String], count: Int) { self.path = path; self.count = count }
    }

    public struct Mailbox: Sendable, Equatable, Hashable, Identifiable {
        /// The `Accounts/<name>` segment of an .olm; the file or folder name otherwise.
        public var name: String
        public var folders: [Folder]
        public var id: String { name }
        public var messageCount: Int { folders.reduce(0) { $0 + $1.count } }
        public init(name: String, folders: [Folder]) { self.name = name; self.folders = folders }
    }

    public var format: ArchiveFormat
    public var urls: [URL]
    /// Name shown for the source (file name without extension, or the folder name).
    public var sourceName: String
    public var sourceBytes: Int64
    public var mailboxes: [Mailbox]
    public var nonMailItems: Int
    public var bytesNeeded: Int64
    /// True when the source is a set of loose .eml files without folders of their own.
    public var looseFiles: Bool

    public var messageCount: Int { mailboxes.reduce(0) { $0 + $1.messageCount } }
}

/// Where to put what a job reads (stored as JSON in archive_import.options).
struct ArchiveImportOptions: Codable, Sendable, Equatable {
    /// .olm: the `Accounts/<name>` mailbox this job reads; nil reads all.
    var mailbox: String?
    /// Prepended to every item's folder path (a merged .olm puts each mailbox in its own top folder).
    var prefix: [String] = []
    /// Loose .eml files: every item goes to `prefix`, whatever its own path.
    var flatten = false
    /// .olm merged into one archive: each mailbox becomes a top-level folder (contracts/import-formats.md §3).
    var mailboxFolders = false
    /// .olm: this job also counts the contacts, calendars and other non-mail files (only one job per file does).
    var countNonMail = true
}

/// A source the importer can read from any position, and from which a single item can be read again.
protocol ArchiveSourceReader: Sendable {
    var format: ArchiveFormat { get }
    func scan() throws -> ArchiveScan
    func cursor(from position: Int64, options: ArchiveImportOptions) throws -> any ArchiveCursor
    /// The raw bytes behind a failure's location (for “save original”), if the source still has them.
    func rawItem(at location: String) throws -> [UInt8]
}

/// A source that is missing, unreadable or of an unknown kind.
public enum ArchiveSourceError: Error, Equatable, Sendable {
    case unrecognized
    case pst
    case noMailInOLM
    case missing
    case unreadable(String)
    case notEnoughSpace(needed: Int64, available: Int64)

    public var userMessage: String {
        switch self {
        case .unrecognized: return L10n.tr("无法识别此文件。支持 Outlook for Mac 导出的 .olm、.mbox 与 .eml 文件，以及包含它们的文件夹。")
        case .pst: return L10n.tr("暂不支持 Windows Outlook 的 .pst 文件。")
        case .noMailInOLM: return L10n.tr("这个 .olm 文件中没有邮件。")
        case .missing: return L10n.tr("找不到原文件，请把文件放回原处后继续。")
        case .unreadable(let detail): return L10n.tr("无法读取此文件：\(detail)")
        case .notEnoughSpace(let needed, let available):
            let f = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return L10n.tr("磁盘空间不足：预计需要 \(f(needed))，可用 \(f(available))。")
        }
    }
}

enum ArchiveSources {
    /// Opens the selected files or folders as one source (contracts/import-formats.md §1). Several loose .eml files
    /// form one source; anything else must be selected on its own.
    static func open(_ urls: [URL]) throws -> any ArchiveSourceReader {
        guard let first = urls.first else { throw ArchiveSourceError.unrecognized }
        let fm = FileManager.default
        for url in urls where !fm.fileExists(atPath: url.path) { throw ArchiveSourceError.missing }
        if urls.count > 1 {
            guard urls.allSatisfy({ $0.pathExtension.lowercased() == "eml" }) else { throw ArchiveSourceError.unrecognized }
            return try EMLSource(files: urls)
        }
        let ext = first.pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        fm.fileExists(atPath: first.path, isDirectory: &isDirectory)
        if ext == "pst" || ext == "ost" { throw ArchiveSourceError.pst }
        if isDirectory.boolValue {
            if ext == "mbox", fm.fileExists(atPath: first.appendingPathComponent("mbox").path) {
                return MboxSource(url: first)
            }
            return try EMLSource(directory: first)
        }
        if ext == "olm" { return try OLMSource(url: first) }
        if ext == "eml" { return try EMLSource(files: [first]) }
        if MboxSource.looksLikeMbox(first) { return MboxSource(url: first) }
        throw ArchiveSourceError.unrecognized
    }
}
