import Foundation

public enum SMTPSecurity: String, Codable, Sendable, CaseIterable { case tls, startTLS }

public struct SMTPSettings: Codable, Sendable, Hashable {
    public var host: String
    public var port: Int
    public var security: SMTPSecurity
    public var username: String
    public var useAccountPassword: Bool
    public var copy: SentCopyPolicy
    public init(host: String, port: Int, security: SMTPSecurity, username: String, useAccountPassword: Bool, copy: SentCopyPolicy) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); self.port = port
        self.security = security; self.username = username; self.useAccountPassword = useAccountPassword; self.copy = copy
    }
    public func validate() throws {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, !labels.isEmpty, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }), (1...65535).contains(port), !username.isEmpty, !username.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ComposeError.invalidField(L10n.tr("发件服务器、端口或用户名"))
        }
    }
}

extension MailStore {
    public func signature(accountID: String) throws -> String {
        var value = ""
        try db.query("SELECT signature FROM compose_preferences WHERE account_id=?", [.text(accountID)]) { value = $0.text(0) }
        return value
    }
    func setSignature(_ value: String, accountID: String) throws {
        try db.run("INSERT INTO compose_preferences(account_id,signature) VALUES(?,?) ON CONFLICT(account_id) DO UPDATE SET signature=excluded.signature", [.text(accountID), .text(value)])
    }
    public func smtpSettings(accountID: String) throws -> SMTPSettings? {
        var result: SMTPSettings?
        try db.query("SELECT smtp FROM compose_preferences WHERE account_id=?", [.text(accountID)]) {
            result = $0.optionalText(0).flatMap { try? JSONDecoder().decode(SMTPSettings.self, from: Data($0.utf8)) }
        }
        return result
    }
    func setSMTPSettings(_ settings: SMTPSettings, accountID: String) throws {
        try settings.validate()
        let text = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        try db.run("INSERT INTO compose_preferences(account_id,smtp) VALUES(?,?) ON CONFLICT(account_id) DO UPDATE SET smtp=excluded.smtp", [.text(accountID), .text(text)])
    }
}

extension MailService {
    public func signature(accountID: String) async throws -> String { try await store.signature(accountID: accountID) }
    public func setSignature(_ value: String, accountID: String) async throws {
        guard !removingAccounts.contains(accountID), await account(accountID) != nil else { throw ComposeError.unavailableAccount }
        try await store.setSignature(value, accountID: accountID)
    }
    public func verifyAndSaveSMTP(_ settings: SMTPSettings, password: String, accountID: String) async throws {
        try settings.validate()
        guard let account = await account(accountID), account.auth == .password,
              !removingAccounts.contains(accountID), configuringSMTP.insert(accountID).inserted else { throw ComposeError.unavailableAccount }
        defer { configuringSMTP.remove(accountID) }
        let key = "SMTP." + accountID
        let old = env.credentials.password(for: key)
        if !settings.useAccountPassword && password.isEmpty && account.smtp?.host != settings.host { throw ComposeError.invalidField(L10n.tr("新服务器的发件密码，请重新填写")) }
        let secret = settings.useAccountPassword ? env.credentials.password(for: accountID) : (password.isEmpty ? old : password)
        guard let secret, !secret.isEmpty, let submitter = env.submitter else { throw ComposeError.invalidField(L10n.tr("发件密码或授权码")) }
        let request = SMTPRequest(endpoint: SMTPEndpoint(settings: settings), username: settings.username, secret: secret, oauth: false,
                                  from: account.email, recipients: [], file: URL(fileURLWithPath: "/dev/null"))
        switch await submitter.verify(request) {
        case .accepted: break
        case .rejected(let reason): throw ComposeError.configurationFailed(reason)
        case .uncertain: throw ComposeError.configurationFailed(L10n.tr("无法确认发件服务，请重试"))
        }
        guard !removingAccounts.contains(accountID), let current = await self.account(accountID), current.auth == .password else { throw ComposeError.unavailableAccount }
        if !settings.useAccountPassword { try env.credentials.setPassword(secret, for: key) }
        do { try await store.setSMTPSettings(settings, accountID: accountID) }
        catch {
            if !settings.useAccountPassword {
                let exists = await self.account(accountID) != nil
                if exists, !removingAccounts.contains(accountID), let old {
                    try? env.credentials.setPassword(old, for: key)
                } else { env.credentials.deletePassword(for: key) }
            }
            throw error
        }
        if settings.useAccountPassword { env.credentials.deletePassword(for: key) }
        emit(.accountsChanged)
    }
}

extension ComposeDraft {
    public mutating func applySignature(_ signature: String) {
        guard signatureEdited != true else { return }
        if let old = automaticSignature, let tail = signatureTail {
            let suffix = old.isEmpty ? tail : "\n\n" + old + tail
            guard body.hasSuffix(suffix) else { signatureEdited = true; return }
            body.removeLast(suffix.count)
            body += signature.isEmpty ? tail : "\n\n" + signature + tail
            automaticSignature = signature
        } else {
            let tail = kind == .new ? "" : body
            if kind != .new { body = "" }
            body += signature.isEmpty ? tail : "\n\n" + signature + tail
            automaticSignature = signature
            signatureTail = tail
        }
    }
}

public enum AddressCompletion {
    public static func range(in text: String, selection: NSRange) -> NSRange {
        let ns = text as NSString
        let caret = min(selection.location, ns.length)
        var start = 0; var end = ns.length; var quoted = false; var escaped = false
        for i in 0..<ns.length {
            let c = ns.character(at: i)
            if escaped { escaped = false; continue }
            if quoted && c == 92 { escaped = true; continue }
            if c == 34 { quoted.toggle() }
            if !quoted && [UInt16(44), 59, 65292, 65307].contains(c) {
                if i < caret { start = i + 1 } else { end = i; break }
            }
        }
        while start < end, let scalar = UnicodeScalar(ns.character(at: start)), CharacterSet.whitespaces.contains(scalar) { start += 1 }
        return NSRange(location: start, length: end - start)
    }
    public static func replacing(_ text: String, selection: NSRange, with address: String) -> (text: String, caret: Int) {
        let ns = text as NSString, range = range(in: text, selection: selection)
        let value = address + (NSMaxRange(range) == ns.length ? ", " : "")
        return (ns.replacingCharacters(in: range, with: value), range.location + (value as NSString).length)
    }
}
