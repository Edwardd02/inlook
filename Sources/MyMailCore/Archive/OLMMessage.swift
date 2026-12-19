import Foundation

/// One `<email>` of an Outlook for Mac .olm export (spec 009 research R904). Element names follow what parsers of
/// real exports use; Microsoft publishes no specification. .olm keeps no original message source, so a standard
/// UTF-8 message is rebuilt from these fields and then handled exactly like any other imported message.
struct OLMMessage: Sendable, Equatable {
    struct Address: Sendable, Equatable {
        var address: String
        var name: String
    }

    struct Attachment: Sendable, Equatable {
        var name: String
        var contentType: String
        var contentID: String
        var url: String
    }

    var fields: [String: String] = [:]
    var addresses: [String: [Address]] = [:]
    var attachments: [Attachment] = []

    var subject: String { fields["OPFMessageCopySubject"] ?? "" }
    var messageID: String { fields["OPFMessageCopyMessageID"] ?? "" }

    /// `yyyy-MM-ddTHH:mm:ss` without a zone; read as UTC, as the known parsers do. Fractions and `Z` are accepted.
    static func parseTime(_ text: String?) -> Date? {
        guard var t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if t.hasSuffix("Z") { t.removeLast() }
        if let dot = t.firstIndex(of: ".") { t = String(t[..<dot]) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: t)
    }

    var sentTime: Date? { Self.parseTime(fields["OPFMessageCopySentTime"]) }
    var receivedTime: Date? { Self.parseTime(fields["OPFMessageCopyReceivedTime"]) }

    /// 1/true/yes (any case) is read; anything else is unknown.
    var isRead: Bool? {
        guard let v = fields["OPFMessageGetIsRead"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else { return nil }
        if ["1", "true", "yes"].contains(v) { return true }
        if ["0", "false", "no"].contains(v) { return false }
        return nil
    }

    var isFlagged: Bool {
        guard let v = fields["OPFMessageCopyGetFlagStatus"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return !v.isEmpty && !["0", "false", "no"].contains(v)
    }

    var from: Address? {
        addresses["OPFMessageCopyFromAddresses"]?.first ?? addresses["OPFMessageCopySenderAddress"]?.first
    }

    // MARK: Parsing

    enum ParseError: Error { case invalid }

    /// Parses an `emails` document. Returns nil when it holds no `<email>` (not a message file).
    static func parse(_ xml: [UInt8]) throws -> OLMMessage? {
        let delegate = Delegate()
        let parser = XMLParser(data: Data(xml))
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw ParseError.invalid }
        return delegate.message
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var message: OLMMessage?
        private var depth = 0
        private var emailDepth: Int?
        private var current: OLMMessage?
        private var field: String?
        private var text = ""
        private var container: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            depth += 1
            if emailDepth == nil {
                if name == "email", message == nil { emailDepth = depth; current = OLMMessage() }
                return
            }
            guard let e = emailDepth else { return }
            if depth == e + 1 {
                field = name
                text = ""
                container = name
            } else if name == "emailAddress", let c = container {
                let a = Address(address: attributes["OPFContactEmailAddressAddress"] ?? "",
                                name: attributes["OPFContactEmailAddressName"] ?? "")
                if !a.address.isEmpty || !a.name.isEmpty { current?.addresses[c, default: []].append(a) }
            } else if name == "messageAttachment" {
                current?.attachments.append(Attachment(name: attributes["OPFAttachmentName"] ?? "",
                                                       contentType: attributes["OPFAttachmentContentType"] ?? "",
                                                       contentID: attributes["OPFAttachmentContentID"] ?? "",
                                                       url: attributes["OPFAttachmentURL"] ?? ""))
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if field != nil { text += string }
        }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            if field != nil { text += String(decoding: block, as: UTF8.self) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            guard let e = emailDepth else { return }
            if depth == e + 1, let f = field {
                if current?.addresses[f] == nil, f != "OPFMessageCopyAttachmentList" {
                    current?.fields[f] = text
                }
                field = nil
                container = nil
            } else if depth == e {
                message = current
                emailDepth = nil
            }
        }
    }

    // MARK: Rebuilding a message

    /// A standard message with `X-Inlook-Archive-Source: olm`. `attachment(url)` returns the bytes of an attachment
    /// entry, or nil when it is missing; missing names are returned so the import can list them.
    func rfc822(attachment: (String) -> [UInt8]?) -> (raw: [UInt8], missing: [String]) {
        var out = ""
        func line(_ s: String = "") { out += s + "\r\n" }
        func list(_ key: String) -> String? {
            let a = (addresses[key] ?? []).filter { Self.safe($0.address) && !$0.address.isEmpty }
            guard !a.isEmpty else { return nil }
            return a.map { MIMEWriting.address(name: Self.safe($0.name) ? $0.name : "", email: $0.address) }.joined(separator: ",\r\n ")
        }
        let id = messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        if !id.isEmpty, Self.safe(id) { line("Message-ID: <\(id)>") }
        if let date = sentTime ?? receivedTime { line("Date: " + MIMEWriting.date(date)) }
        if let f = from, Self.safe(f.address), !f.address.isEmpty {
            line("From: " + MIMEWriting.address(name: Self.safe(f.name) ? f.name : "", email: f.address))
        }
        if let to = list("OPFMessageCopyToAddresses") { line("To: " + to) }
        if let cc = list("OPFMessageCopyCCAddresses") { line("Cc: " + cc) }
        if let bcc = list("OPFMessageCopyBCCAddresses") { line("Bcc: " + bcc) }
        if let replyTo = list("OPFMessageCopyReplyToAddresses") { line("Reply-To: " + replyTo) }
        if !subject.isEmpty { line("Subject: " + MIMEWriting.words(subject.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " "))) }
        for (key, header) in [("OPFMessageCopyInReplyTo", "In-Reply-To"), ("OPFMessageCopyReferences", "References")] {
            if let v = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, Self.safe(v) { line("\(header): \(v)") }
        }
        line("MIME-Version: 1.0")
        line("X-Inlook-Archive-Source: olm")

        var missing: [String] = []
        var inline: [(Attachment, [UInt8])] = []
        var regular: [(Attachment, [UInt8])] = []
        for a in attachments {
            guard !a.url.isEmpty, let data = attachment(a.url) else {
                missing.append(a.name.isEmpty ? a.url : a.name)
                continue
            }
            if !a.contentID.isEmpty { inline.append((a, data)) } else { regular.append((a, data)) }
        }
        var plain = fields["OPFMessageCopyBody"] ?? ""
        var html = fields["OPFMessageCopyHTMLBody"] ?? ""
        if !missing.isEmpty {
            let note = missing.map { L10n.tr("附件“\($0)”在导出文件中找不到。") }.joined(separator: "\n")
            if !plain.isEmpty || html.isEmpty { plain += (plain.isEmpty ? "" : "\n\n") + note }
            if !html.isEmpty { html += "<p>" + note.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") + "</p>" }
        }
        if html.isEmpty {
            // Inline images only make sense inside HTML.
            regular = inline + regular
            inline = []
        }

        func textPart(_ subtype: String, _ s: String) -> String {
            "Content-Type: text/\(subtype); charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
                + MIMEWriting.base64Lines(Array(s.replacingOccurrences(of: #"\r\n?|\n"#, with: "\r\n", options: .regularExpression).utf8))
        }
        func filePart(_ a: Attachment, _ data: [UInt8], inline: Bool) -> String {
            let name = a.name.isEmpty ? BodyPartInfo.defaultFilename(forMimeType: a.contentType) : a.name
            let type = Self.validType(a.contentType) ? a.contentType : "application/octet-stream"
            var s = "Content-Type: \(type);\r\n " + MIMEWriting.filenameParameter(name, name: "name") + "\r\n"
            s += "Content-Disposition: \(inline ? "inline" : "attachment");\r\n " + MIMEWriting.filenameParameter(name) + "\r\n"
            if inline, Self.safe(a.contentID) { s += "Content-ID: <\(a.contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))>\r\n" }
            s += "Content-Transfer-Encoding: base64\r\n\r\n" + MIMEWriting.base64Lines(data)
            return s
        }
        func multipart(_ subtype: String, _ parts: [String]) -> String {
            let boundary = "inlook-olm-\(UUID().uuidString)"
            var s = "Content-Type: multipart/\(subtype);\r\n boundary=\"\(boundary)\"\r\n\r\n"
            for p in parts { s += "--\(boundary)\r\n" + p + "\r\n" }
            return s + "--\(boundary)--\r\n"
        }

        var body: String
        switch (plain.isEmpty, html.isEmpty) {
        case (false, false): body = multipart("alternative", [textPart("plain", plain), textPart("html", html)])
        case (true, false): body = textPart("html", html)
        default: body = textPart("plain", plain)
        }
        if !inline.isEmpty { body = multipart("related", [body] + inline.map { filePart($0.0, $0.1, inline: true) }) }
        if !regular.isEmpty { body = multipart("mixed", [body] + regular.map { filePart($0.0, $0.1, inline: false) }) }
        out += body
        return (Array(out.utf8), missing)
    }

    /// Header values must not carry line breaks (they would add headers).
    static func safe(_ s: String) -> Bool { !s.contains("\r") && !s.contains("\n") }

    static func validType(_ s: String) -> Bool {
        s.wholeMatch(of: #/[a-zA-Z0-9!#$&^_.+-]{1,127}/[a-zA-Z0-9!#$&^_.+-]{1,127}/#) != nil
    }
}
