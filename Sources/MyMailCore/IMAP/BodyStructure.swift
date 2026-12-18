import Foundation

/// One leaf of a message's MIME tree, as described by BODYSTRUCTURE (or by our own MIME parser).
public struct BodyPartInfo: Codable, Sendable, Equatable, Hashable {
    public var partID: String
    public var type: String
    public var subtype: String
    public var parameters: [String: String]
    public var contentID: String?
    public var encoding: String
    public var size: Int
    public var disposition: String?
    public var filename: String?

    public init(partID: String, type: String, subtype: String, parameters: [String: String], contentID: String?,
                encoding: String, size: Int, disposition: String?, filename: String?) {
        self.partID = partID
        self.type = type.lowercased()
        self.subtype = subtype.lowercased()
        self.parameters = parameters
        self.contentID = contentID
        self.encoding = encoding.lowercased()
        self.size = size
        self.disposition = disposition?.lowercased()
        self.filename = filename
    }

    public var mimeType: String { "\(type)/\(subtype)" }
    public var charset: String? { parameters["charset"] }

    /// Plain-text or HTML body (not something the sender attached).
    public var isTextBody: Bool {
        type == "text" && (subtype == "plain" || subtype == "html") && disposition != "attachment"
    }

    /// An image referenced from the HTML body via `cid:`; not shown in the attachment bar.
    /// Images marked inline but without Content-ID (e.g. Apple Mail photos) stay visible attachments.
    public var isInline: Bool {
        type == "image" && contentID != nil && disposition != "attachment"
    }

    public static func defaultFilename(forMimeType mime: String) -> String {
        switch mime.lowercased() {
        case "message/rfc822": return L10n.tr("邮件.eml")
        case "text/calendar": return L10n.tr("日程.ics")
        default: return L10n.tr("未命名附件")
        }
    }
}

/// Which parts hold the readable body and which are attachments (research.md R6).
public struct MessageLayout: Codable, Sendable, Equatable {
    public var textParts: [BodyPartInfo]
    public var attachments: [BodyPartInfo]

    public init(textParts: [BodyPartInfo], attachments: [BodyPartInfo]) {
        self.textParts = textParts
        self.attachments = attachments
    }

    public var hasVisibleAttachments: Bool { attachments.contains { !$0.isInline } }
}

public enum BodyStructure {
    /// Parses a BODYSTRUCTURE value. Returns nil when it is malformed (the caller then falls back to
    /// downloading the whole message).
    public static func parse(_ value: IMAPValue) -> MessageLayout? {
        guard case .list(let items) = value, !items.isEmpty else { return nil }
        var text: [BodyPartInfo] = []
        var attachments: [BodyPartInfo] = []
        guard walk(items, partID: nil, &text, &attachments, depth: 0) else { return nil }
        return MessageLayout(textParts: text, attachments: attachments)
    }

    private static func walk(_ items: [IMAPValue], partID: String?, _ text: inout [BodyPartInfo],
                             _ attachments: inout [BodyPartInfo], depth: Int) -> Bool {
        guard depth < 30 else { return false }
        if case .list = items.first {
            var index = 0
            var child = 1
            while index < items.count, case .list(let c) = items[index] {
                let id = partID.map { "\($0).\(child)" } ?? "\(child)"
                guard walk(c, partID: id, &text, &attachments, depth: depth + 1) else { return false }
                index += 1
                child += 1
            }
            return true
        }
        guard items.count >= 7, let type = items[0].asString, let subtype = items[1].asString else { return false }
        let params = parameters(items[2])
        var contentID = items[3].asString?.trimmingCharacters(in: .whitespaces)
        if let c = contentID, c.hasPrefix("<"), c.hasSuffix(">") { contentID = String(c.dropFirst().dropLast()) }
        let encoding = items[5].asString ?? "7bit"
        let size = items[6].asString.flatMap { Int($0) } ?? 0
        let t = type.lowercased(), st = subtype.lowercased()
        let dispositionIndex = t == "text" ? 9 : (t == "message" && st == "rfc822" ? 11 : 8)
        var disposition: String?
        var dispositionParams: [String: String] = [:]
        if dispositionIndex < items.count, case .list(let d) = items[dispositionIndex], let dv = d.first?.asString {
            disposition = dv
            if d.count > 1 { dispositionParams = parameters(d[1]) }
        }
        let info = BodyPartInfo(partID: partID ?? "1", type: t, subtype: st, parameters: params,
                                contentID: (contentID?.isEmpty ?? true) ? nil : contentID,
                                encoding: encoding, size: size, disposition: disposition,
                                filename: dispositionParams["filename"] ?? params["name"])
        if info.isTextBody { text.append(info) } else { attachments.append(info) }
        return true
    }

    private static func parameters(_ v: IMAPValue) -> [String: String] {
        guard case .list(let l) = v else { return [:] }
        var pairs: [(String, String)] = []
        var i = 0
        while i + 1 < l.count {
            if let k = l[i].asString, let value = l[i + 1].asString { pairs.append((k, value)) }
            i += 2
        }
        return HeaderDecoding.decodeParameters(pairs)
    }
}
