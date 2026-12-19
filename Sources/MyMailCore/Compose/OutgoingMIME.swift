import Foundation

enum OutgoingMIME {
    static func write(_ draft: ComposeDraft, sender: Account, recipients: Recipients,
                      directory: URL, file: URL) throws -> String {
        guard Mailbox.validEmail(sender.email), Mailbox.safeHeader(sender.displayName) else {
            throw ComposeError.invalidField(L10n.tr("发件人"))
        }
        guard Mailbox.safeHeader(draft.subject) else { throw ComposeError.invalidField(L10n.tr("主题")) }
        let domain = sender.email.split(separator: "@")[1]
        let id = "<\(UUID().uuidString)@\(domain)>"
        let boundary = "inlook-\(UUID().uuidString)"
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: file)
        func line(_ text: String = "") throws {
            try output.write(contentsOf: Data((text + "\r\n").utf8))
        }

        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        try line("Date: \(date.string(from: Date()))")
        try line("Message-ID: \(id)")
        let name = sender.displayName == sender.email ? "" : sender.displayName
        try line("From: \(address(Mailbox(name: name, email: sender.email)))")
        if !recipients.to.isEmpty { try line("To: " + recipients.to.map(address).joined(separator: ",\r\n ")) }
        if !recipients.cc.isEmpty { try line("Cc: " + recipients.cc.map(address).joined(separator: ",\r\n ")) }
        try line("Subject: " + words(draft.subject))
        if draft.kind.isReply, let source = draft.source, let parent = source.messageID, ReplyContext.validID(parent) {
            try line("In-Reply-To: \(parent)")
            let references = source.references.filter { ReplyContext.validID($0) && $0 != parent } + [parent]
            try line("References: " + references.joined(separator: "\r\n "))
        }
        try line("MIME-Version: 1.0")
        if !draft.attachments.isEmpty {
            try line("Content-Type: multipart/mixed;\r\n boundary=\"\(boundary)\"")
            try line()
            try line("--\(boundary)")
        }
        try line("Content-Type: text/plain; charset=utf-8")
        try line("Content-Transfer-Encoding: base64")
        try line()
        let text = draft.body.replacingOccurrences(of: #"\r\n?|\n"#, with: "\r\n", options: .regularExpression)
        try line(Data(text.utf8).base64EncodedString(options: .lineLength76Characters))

        for attachment in draft.attachments {
            guard attachment.state == .ready, !attachment.filename.isEmpty, Mailbox.safeHeader(attachment.filename),
                  attachment.mimeType.wholeMatch(of: #/[a-zA-Z0-9!#$&^_.+-]{1,127}/[a-zA-Z0-9!#$&^_.+-]{1,127}/#) != nil
            else { throw ComposeError.missingAttachment(attachment.filename) }
            try line("--\(boundary)")
            try line("Content-Type: \(attachment.mimeType)")
            try line("Content-Disposition: attachment;\r\n " + filenameParameter(attachment.filename))
            try line("Content-Transfer-Encoding: base64")
            try line()
            try writeAttachment(attachment, in: directory, to: output)
        }
        if !draft.attachments.isEmpty { try line("--\(boundary)--") }
        try output.close()
        return id
    }

    private static func address(_ mailbox: Mailbox) -> String {
        MIMEWriting.address(name: mailbox.name, email: mailbox.email)
    }

    private static func words(_ value: String) -> String { MIMEWriting.words(value) }

    private static func filenameParameter(_ filename: String) -> String { MIMEWriting.filenameParameter(filename) }

    private static func writeAttachment(_ attachment: DraftAttachment, in directory: URL, to output: FileHandle) throws {
        let missing = ComposeError.missingAttachment(attachment.filename)
        let file = directory.appending(path: attachment.id.uuidString)
        guard let input = try? FileHandle(forReadingFrom: file) else { throw missing }
        defer { try? input.close() }
        // 57 bytes encode to one 76-character MIME line. Buffer short reads so
        // padding only occurs at EOF, even if the filesystem splits a chunk.
        let chunkSize = 57 * 1024
        var total: Int64 = 0
        while true {
            var chunk = Data()
            do {
                while chunk.count < chunkSize, let next = try input.read(upToCount: chunkSize - chunk.count),
                      !next.isEmpty {
                    chunk.append(next)
                }
            } catch { throw missing }
            if chunk.isEmpty && total > 0 { break }
            total += Int64(chunk.count)
            guard total <= attachment.size else { throw missing }
            try output.write(contentsOf: chunk.base64EncodedData(options: .lineLength76Characters))
            try output.write(contentsOf: Data("\r\n".utf8))
            if chunk.count < chunkSize { break }
        }
        guard total == attachment.size else { throw missing }
    }
}
