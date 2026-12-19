import Foundation
import Compression
@testable import MyMailCore

/// Builds archive sources for tests (spec 009 research R914): synthetic .olm files with the documented layout,
/// mbox files, Apple Mail .mbox packages and .eml folders. Real exports never go into the repository.
enum ArchiveFixtures {
    // MARK: ZIP writing

    struct ZipItem {
        var name: String
        var data: [UInt8]
        var deflate = true
        var utf8Flag = true
        var encrypted = false
        var method: UInt16? = nil
    }

    /// Writes a ZIP. `zip64` forces ZIP64 fields (sizes and offsets in the extra field, ZIP64 end records).
    static func writeZip(_ items: [ZipItem], to url: URL, zip64: Bool = false, rawName: [UInt8]? = nil) throws {
        var out = [UInt8]()
        var central = [UInt8]()
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt64) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        for (index, item) in items.enumerated() {
            let nameBytes = index == 0 && rawName != nil ? rawName! : Array(item.name.utf8)
            let payload = item.deflate ? deflate(item.data) : item.data
            let method = item.method ?? (item.deflate ? 8 : 0)
            var flags = item.utf8Flag ? 0x800 : 0
            if item.encrypted { flags |= 1 }
            let crc = crc32(item.data)
            let offset = UInt64(out.count)
            out += [0x50, 0x4B, 0x03, 0x04] + le16(zip64 ? 45 : 20) + le16(flags) + le16(Int(method)) + le16(0) + le16(0) + le32(UInt64(crc))
            out += le32(UInt64(payload.count)) + le32(UInt64(item.data.count)) + le16(nameBytes.count) + le16(0)
            out += nameBytes + payload
            var extra = [UInt8]()
            if zip64 { extra = le16(1) + le16(24) + le64(UInt64(item.data.count)) + le64(UInt64(payload.count)) + le64(offset) }
            central += [0x50, 0x4B, 0x01, 0x02] + le16(zip64 ? 45 : 20) + le16(zip64 ? 45 : 20) + le16(flags) + le16(Int(method))
            central += le16(0) + le16(0) + le32(UInt64(crc))
            central += zip64 ? le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) : le32(UInt64(payload.count)) + le32(UInt64(item.data.count))
            central += le16(nameBytes.count) + le16(extra.count) + le16(0) + le16(0) + le16(0) + le32(0)
            central += zip64 ? le32(0xFFFF_FFFF) : le32(offset)
            central += nameBytes + extra
        }
        let centralOffset = UInt64(out.count)
        out += central
        if zip64 {
            let z64 = UInt64(out.count)
            out += [0x50, 0x4B, 0x06, 0x06] + le64(44) + le16(45) + le16(45) + le32(0) + le32(0)
            out += le64(UInt64(items.count)) + le64(UInt64(items.count)) + le64(UInt64(central.count)) + le64(centralOffset)
            out += [0x50, 0x4B, 0x06, 0x07] + le32(0) + le64(z64) + le32(1)
            out += [0x50, 0x4B, 0x05, 0x06] + le16(0) + le16(0) + le16(0xFFFF) + le16(0xFFFF) + le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le16(0)
        } else {
            out += [0x50, 0x4B, 0x05, 0x06] + le16(0) + le16(0) + le16(items.count) + le16(items.count)
            out += le32(UInt64(central.count)) + le32(centralOffset) + le16(0)
        }
        try Data(out).write(to: url)
    }

    static func deflate(_ data: [UInt8]) -> [UInt8] {
        guard !data.isEmpty else { return [] }
        let capacity = data.count + 1024
        var dst = [UInt8](repeating: 0, count: capacity)
        let n = dst.withUnsafeMutableBufferPointer { d in
            data.withUnsafeBufferPointer { s in
                compression_encode_buffer(d.baseAddress!, capacity, s.baseAddress!, s.count, nil, COMPRESSION_ZLIB)
            }
        }
        return Array(dst[0..<n])
    }

    static func crc32(_ data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = crc & 1 != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    // MARK: .olm

    struct OLMMail {
        var folders: [String]
        var subject: String
        var messageID: String? = nil
        var sent: String? = "2021-05-26T17:55:40"
        var received: String? = nil
        var from: (String, String)? = ("王老师", "teacher@school.edu")
        var to: [(String, String)] = [("我", "me@school.edu")]
        var cc: [(String, String)] = []
        var text: String? = "正文"
        var html: String? = nil
        var read: String? = "1"
        var flag: String? = nil
        /// (name, content type, content id, bytes or nil = missing entry)
        var attachments: [(String, String, String, [UInt8]?)] = []
        var rawXML: String? = nil
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func olmXML(_ m: OLMMail, attachmentURLs: [String]) -> String {
        if let raw = m.rawXML { return raw }
        func addresses(_ tag: String, _ list: [(String, String)]) -> String {
            guard !list.isEmpty else { return "" }
            return "<\(tag)>" + list.map {
                "<emailAddress OPFContactEmailAddressAddress=\"\(escape($0.1))\" OPFContactEmailAddressName=\"\(escape($0.0))\" OPFContactEmailAddressType=\"0\"/>"
            }.joined() + "</\(tag)>"
        }
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<emails elementCount=\"1\"><email xml:space=\"preserve\">"
        x += "<OPFMessageCopySubject>\(escape(m.subject))</OPFMessageCopySubject>"
        if let id = m.messageID { x += "<OPFMessageCopyMessageID>\(escape(id))</OPFMessageCopyMessageID>" }
        if let s = m.sent { x += "<OPFMessageCopySentTime>\(s)</OPFMessageCopySentTime>" }
        if let r = m.received { x += "<OPFMessageCopyReceivedTime>\(r)</OPFMessageCopyReceivedTime>" }
        if let f = m.from { x += addresses("OPFMessageCopyFromAddresses", [f]) }
        x += addresses("OPFMessageCopyToAddresses", m.to)
        x += addresses("OPFMessageCopyCCAddresses", m.cc)
        if let t = m.text { x += "<OPFMessageCopyBody>\(escape(t))</OPFMessageCopyBody>" }
        if let h = m.html { x += "<OPFMessageCopyHTMLBody>\(escape(h))</OPFMessageCopyHTMLBody>" }
        if let r = m.read { x += "<OPFMessageGetIsRead>\(r)</OPFMessageGetIsRead>" }
        if let f = m.flag { x += "<OPFMessageCopyGetFlagStatus>\(f)</OPFMessageCopyGetFlagStatus>" }
        if !m.attachments.isEmpty {
            x += "<OPFMessageCopyAttachmentList>"
            for (i, a) in m.attachments.enumerated() {
                x += "<messageAttachment OPFAttachmentName=\"\(escape(a.0))\" OPFAttachmentContentType=\"\(a.1)\" "
                x += "OPFAttachmentContentID=\"\(escape(a.2))\" OPFAttachmentURL=\"\(attachmentURLs[i])\" OPFAttachmentContentFileSize=\"\(a.3?.count ?? 0)\"/>"
            }
            x += "</OPFMessageCopyAttachmentList>"
        }
        return x + "</email></emails>"
    }

    /// An .olm with the documented layout. `mailboxes` maps a mailbox name to its messages.
    @discardableResult
    static func makeOLM(at url: URL, mailboxes: [(String, [OLMMail])], nonMail: [String] = [], deflate: Bool = true, zip64: Bool = false) throws -> URL {
        var items: [ZipItem] = []
        var n = 0
        for (mailbox, mails) in mailboxes {
            for m in mails {
                n += 1
                var urls: [String] = []
                for (i, a) in m.attachments.enumerated() {
                    let path = "Accounts/\(mailbox)/com.microsoft.__Attachments/\(n)-\(i)-\(a.0)"
                    urls.append(path)
                    if let data = a.3 { items.append(ZipItem(name: path, data: data, deflate: deflate)) }
                }
                let folder = m.folders.joined(separator: "/")
                let name = "Accounts/\(mailbox)/com.microsoft.__Messages/\(folder)/message_\(String(format: "%05d", n)).xml"
                items.append(ZipItem(name: name, data: Array(olmXML(m, attachmentURLs: urls).utf8), deflate: deflate))
            }
        }
        for name in nonMail {
            items.append(ZipItem(name: "Accounts/\(mailboxes.first?.0 ?? "x")/\(name)", data: Array("<contacts/>".utf8), deflate: deflate))
        }
        try writeZip(items, to: url, zip64: zip64)
        return url
    }

    // MARK: Plain messages

    static func message(subject: String, id: String? = nil, from: String = "a@example.com", date: String? = "Tue, 18 Mar 2008 12:00:00 +0800",
                        body: String = "hello", extraHeaders: [String] = []) -> String {
        var lines: [String] = []
        if let id { lines.append("Message-ID: <\(id)>") }
        if let date { lines.append("Date: \(date)") }
        lines.append("From: \(from)")
        lines.append("To: me@example.com")
        lines.append("Subject: \(subject)")
        lines += extraHeaders
        lines.append("Content-Type: text/plain; charset=utf-8")
        lines.append("")
        lines.append(body)
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// An mbox from complete messages, quoting body lines that start with `From `.
    static func mbox(_ messages: [String], separatorDate: String = "Tue Mar 18 12:00:00 2008") -> [UInt8] {
        var out = ""
        for m in messages {
            out += "From sender@example.com \(separatorDate)\n"
            for line in m.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
                // mboxrd: any line of the form >*From gets one more ">".
                let quoted = line.drop(while: { $0 == ">" }).hasPrefix("From ")
                out += (quoted ? ">" : "") + line + "\n"
            }
            out += "\n"
        }
        return Array(out.utf8)
    }

    @discardableResult
    static func write(_ bytes: [UInt8], to url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
        return url
    }
}
