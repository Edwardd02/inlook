import Foundation

public enum ComposeKind: String, Codable, Sendable {
    case new, reply, replyAll, forward
    public var isReply: Bool { self == .reply || self == .replyAll }
}

public enum SubmissionState: String, Codable, Sendable {
    case editable, submitting, uncertain
}

public struct ComposeSource: Codable, Equatable, Sendable {
    public var id: Int64
    public var accountID: String
    public var folderPath: String
    public var uidValidity: UInt32
    public var uid: UInt32
    public var messageID: String?
    public var references: [String]
}

public struct DraftAttachment: Codable, Identifiable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case preparing, ready, failed }
    public var id = UUID()
    public var filename: String
    public var mimeType = "application/octet-stream"
    public var size: Int64 = 0
    public var state: State = .preparing
    public var originalAttachmentID: Int64?
    public var failureReason: String?
}

extension DraftAttachment {
    public static func pending(_ url: URL) -> DraftAttachment { DraftAttachment(filename: url.lastPathComponent) }
}

public struct ComposeDraft: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var revision = 0
    public var updatedAt = Date()
    public var accountID: String
    public var kind: ComposeKind
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    public var body = ""
    public var automaticSignature: String?
    public var signatureTail: String?
    public var signatureEdited: Bool?
    public var source: ComposeSource?
    public var attachments: [DraftAttachment] = []
    public var missingReplyAddress = false
    public var incompleteBody = false
    public var submissionState: SubmissionState = .editable

    /// Something is typed into 收件人, 抄送 or 密送; whether it is valid is checked when sending (spec 010 FR-1004).
    public var hasRecipients: Bool {
        (to + cc + bcc).contains { !$0.isWhitespace && !",;，；".contains($0) }
    }

    public init(accountID: String, kind: ComposeKind = .new) {
        self.accountID = accountID
        self.kind = kind
    }
}

public struct DraftSummary: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var accountID: String
    public var to: String
    public var cc: String
    public var subject: String
    public var updatedAt: Date
    public var hasAttachments: Bool
}

public enum ComposeError: Error, Equatable, LocalizedError {
    case configurationFailed(String), invalidField(String), missingAttachment(String), unavailableAccount, archiveCannotSend, staleDraft, busy, saveFailed

    public var errorDescription: String? {
        switch self {
        case .configurationFailed(let reason): reason
        case .invalidField(let field): L10n.tr("请检查\(field)格式")
        case .missingAttachment(let name): L10n.tr("无法读取“\(name)”，请移除或重新选择")
        case .unavailableAccount: L10n.tr("此账号无法发信，请切换发件人或检查登录状态")
        case .archiveCannotSend: L10n.tr("存档账号不能发信。请先添加一个可以发信的邮箱账号，再回复或转发。")
        case .staleDraft: L10n.tr("草稿已更改或已移除，请检查草稿列表")
        case .busy: L10n.tr("邮件正在处理，请稍候")
        case .saveFailed: L10n.tr("草稿未保存，请检查磁盘空间后重试")
        }
    }
}

public enum SendOutcome: Sendable, Equatable {
    case accepted, acceptedCopyWarning, uncertain, rejected(String)
}
