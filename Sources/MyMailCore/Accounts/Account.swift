import Foundation

/// How an account signs in to IMAP (data-model.md Account.auth).
public enum AuthMethod: String, Codable, Sendable, Hashable {
    /// App password or authorization code, kept in the Keychain
    case password
    /// Google sign-in (OAuth); the long-lived grant is kept in the Keychain
    case google
    case microsoft
}

/// IMAP mailbox or a local, read-only archive of imported mail (spec 009 data-model.md Account.kind).
public enum AccountKind: String, Codable, Sendable, Hashable {
    case imap
    case archive
}

/// A mailbox the user added (data-model.md Account). The password is never part of it.
public struct Account: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var email: String
    public var displayName: String
    public var provider: String
    public var host: String
    public var port: Int
    public var username: String
    public var createdAt: Date
    public var smtp: SMTPSettings? = nil
    public var auth: AuthMethod
    public var kind: AccountKind = .imap

    /// A local archive: never connects to a server and cannot send.
    public var isArchive: Bool { kind == .archive }

    public init(id: String, email: String, displayName: String, provider: String, host: String, port: Int,
                username: String, createdAt: Date, auth: AuthMethod = .password, kind: AccountKind = .imap) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.provider = provider
        self.host = host
        self.port = port
        self.username = username
        self.createdAt = createdAt
        self.auth = auth
        self.kind = kind
    }

    /// A new archive account (data-model.md Account: provider 'archive', no host, port 0, nothing in the Keychain).
    public static func archive(id: String = UUID().uuidString, name: String, email: String, createdAt: Date) -> Account {
        Account(id: id, email: email, displayName: name, provider: "archive", host: "", port: 0, username: "",
                createdAt: createdAt, kind: .archive)
    }

    private enum CodingKeys: String, CodingKey { case id, email, displayName, provider, host, port, username, createdAt, auth, smtp, kind }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), email: try c.decode(String.self, forKey: .email),
                  displayName: try c.decode(String.self, forKey: .displayName),
                  provider: try c.decode(String.self, forKey: .provider), host: try c.decode(String.self, forKey: .host),
                  port: try c.decode(Int.self, forKey: .port), username: try c.decode(String.self, forKey: .username),
                  createdAt: try c.decode(Date.self, forKey: .createdAt),
                  auth: try c.decodeIfPresent(AuthMethod.self, forKey: .auth) ?? .password)
        smtp = try c.decodeIfPresent(SMTPSettings.self, forKey: .smtp)
        kind = try c.decodeIfPresent(AccountKind.self, forKey: .kind) ?? .imap
    }
}

/// What the add-account form collects; `validated()` applies data-model.md's rules.
public struct AccountDraft: Sendable {
    public var email: String
    public var providerID: String
    public var host: String
    public var port: Int
    public var username: String
    public var displayName: String

    public init(email: String, providerID: String, host: String, port: Int = 993, username: String = "", displayName: String = "") {
        self.email = email
        self.providerID = providerID
        self.host = host
        self.port = port
        self.username = username
        self.displayName = displayName
    }

    public func validated(id: String = UUID().uuidString, now: Date = Date()) throws -> Account {
        let email = self.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !email.contains(where: { $0.isWhitespace }) else {
            throw MailError.invalidAccount(L10n.tr("邮箱地址格式不正确"))
        }
        let host = self.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains("://"), !host.contains(where: { $0.isWhitespace }) else {
            throw MailError.invalidAccount(L10n.tr("服务器地址格式不正确（例如 imap.example.com）"))
        }
        guard (1...65535).contains(port) else {
            throw MailError.invalidAccount(L10n.tr("端口应在 1 到 65535 之间（通常为 993）"))
        }
        let username = self.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = self.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return Account(id: id, email: email, displayName: displayName.isEmpty ? email : displayName,
                       provider: providerID, host: host, port: port,
                       username: username.isEmpty ? email : username, createdAt: now)
    }
}

/// Preset mail services with Chinese instructions for getting an app password (FR-001～FR-003).
public struct Provider: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var host: String
    public var port: Int
    public var domains: [String]
    public var passwordLabel: String
    public var instructions: String

    public static let all: [Provider] = [
        Provider(id: "gmail", name: "Gmail", host: "imap.gmail.com", port: 993,
                 domains: ["gmail.com", "googlemail.com"], passwordLabel: L10n.tr("应用专用密码"),
                 instructions: L10n.tr("Gmail 不接受你的 Google 账号密码。请先为 Google 账号开启两步验证，然后打开 myaccount.google.com/apppasswords 生成一个 16 位的“应用专用密码”，填在下面。")),
        Provider(id: "outlook", name: "Outlook.com", host: "outlook.office365.com", port: 993, domains: ["outlook.com", "hotmail.com", "live.com", "msn.com"], passwordLabel: L10n.tr("Microsoft 登录"), instructions: L10n.tr("请使用 Microsoft 网页登录。")),
        Provider(id: "microsoft365", name: "Microsoft 365", host: "outlook.office365.com", port: 993, domains: [], passwordLabel: L10n.tr("Microsoft 登录"), instructions: L10n.tr("请使用 Microsoft 网页登录；组织可能需要管理员批准。")),
        Provider(id: "qq", name: L10n.tr("QQ 邮箱"), host: "imap.qq.com", port: 993,
                 domains: ["qq.com", "foxmail.com", "vip.qq.com"], passwordLabel: L10n.tr("授权码"),
                 instructions: L10n.tr("在 QQ 邮箱网页版：设置 → 账号 → 开启“IMAP/SMTP 服务”，按提示生成授权码，在下面填授权码（不是 QQ 密码）。")),
        Provider(id: "163", name: L10n.tr("网易 163 邮箱"), host: "imap.163.com", port: 993,
                 domains: ["163.com", "vip.163.com"], passwordLabel: L10n.tr("客户端授权码"),
                 instructions: L10n.tr("在 163 邮箱网页版：设置 → POP3/SMTP/IMAP → 开启 IMAP/SMTP 服务，并新增一个授权密码，在下面填授权密码。")),
        Provider(id: "126", name: L10n.tr("网易 126 邮箱"), host: "imap.126.com", port: 993,
                 domains: ["126.com", "vip.126.com"], passwordLabel: L10n.tr("客户端授权码"),
                 instructions: L10n.tr("在 126 邮箱网页版：设置 → POP3/SMTP/IMAP → 开启 IMAP/SMTP 服务，并新增一个授权密码，在下面填授权密码。")),
        Provider(id: "icloud", name: L10n.tr("iCloud 邮件"), host: "imap.mail.me.com", port: 993,
                 domains: ["icloud.com", "me.com", "mac.com"], passwordLabel: L10n.tr("App 专用密码"),
                 instructions: L10n.tr("打开 account.apple.com → 登录与安全 → App 专用密码，生成一个填在下面。")),
        Provider(id: "exmail", name: L10n.tr("腾讯企业邮箱"), host: "imap.exmail.qq.com", port: 993,
                 domains: [], passwordLabel: L10n.tr("密码或客户端专用密码"),
                 instructions: L10n.tr("如果开启了微信安全登录，需要在企业邮箱网页版“设置 → 客户端专用密码”中生成专用密码。")),
        Provider(id: "custom", name: L10n.tr("其他 IMAP 邮箱"), host: "", port: 993,
                 domains: [], passwordLabel: L10n.tr("密码"),
                 instructions: L10n.tr("填写邮箱服务商提供的 IMAP 服务器地址（通常形如 imap.example.com，SSL 端口 993）。很多服务商要求用“授权码”或“应用专用密码”代替登录密码。")),
    ]

    public static func find(id: String) -> Provider? { all.first { $0.id == id } }

    public static func guess(forEmail email: String) -> Provider? {
        guard let at = email.lastIndex(of: "@") else { return nil }
        let domain = email[email.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased()
        return all.first { $0.domains.contains(domain) }
    }
}
