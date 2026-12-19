import Foundation

/// Every failure the user can see. Texts follow contracts/ui.md「错误信息对照表」(constitution principle IV).
public enum MailError: Error, Sendable, Equatable {
    case authenticationFailed(serverMessage: String, provider: String)
    case imapDisabled(provider: String)
    case cannotConnect(host: String, underlying: String)
    case timeout
    case connectionLost
    case server(String)
    case messageNotFound
    case diskFull(availableBytes: Int64)
    case credentialsMissing
    case invalidAccount(String)
    /// Google no longer accepts the saved sign-in (data-model.md MailError.reauthRequired)
    case reauthRequired(ReauthReason, detail: String = "")
    /// The organisation's admin does not allow inlook (data-model.md MailError.blockedByAdmin)
    case blockedByAdmin(domain: String, detail: String = "")
    /// The user did not grant mail access on Google's consent page (data-model.md MailError.googleScopeMissing)
    case microsoftSignInFailed(String)
    case microsoftReauth(String)
    case microsoftAccessDenied(String)
    case googleScopeMissing
    /// The sign-in did not complete (data-model.md MailError.googleSignInFailed)
    case googleSignInFailed(String)
    /// The action needs a mail server, but the account is a local archive (spec 009 FR-911)
    case archiveReadOnly

    public enum ReauthReason: String, Sendable, Equatable {
        /// invalid_grant: revoked, password changed, unused for a long time
        case revoked
        /// The saved grant came from another client ID (invalid_client / unauthorized_client)
        case clientChanged
        /// IMAP rejected the token even after renewing it
        case rejectedByServer
    }

    /// 发生了什么
    public var userMessage: String {
        switch self {
        case .authenticationFailed(_, let provider):
            switch provider {
            case "gmail": return L10n.tr("Gmail 拒绝登录")
            case "qq", "163", "126": return L10n.tr("邮箱拒绝登录")
            default: return L10n.tr("用户名或密码错误")
            }
        case .imapDisabled: return L10n.tr("该邮箱尚未开启 IMAP 服务")
        case .cannotConnect(let host, _): return L10n.tr("无法连接到服务器 \(host)")
        case .timeout: return L10n.tr("连接超时")
        case .connectionLost: return L10n.tr("连接中断")
        case .server(let text): return L10n.tr("服务器返回错误：\(text)")
        case .messageNotFound: return L10n.tr("服务器上找不到这封邮件")
        case .diskFull: return L10n.tr("磁盘空间不足，同步已暂停")
        case .credentialsMissing: return L10n.tr("钥匙串中找不到该账号的密码")
        case .invalidAccount(let reason): return reason
        case .reauthRequired: return L10n.tr("需要重新登录 Google 账号")
        case .blockedByAdmin(let domain, _): return L10n.tr("\(domain) 的管理员不允许 inlook 访问邮件")
        case .microsoftSignInFailed: return L10n.tr("Microsoft 登录没有完成")
        case .microsoftReauth: return L10n.tr("需要重新登录 Microsoft 账号")
        case .microsoftAccessDenied: return L10n.tr("Microsoft 邮箱访问受限")
        case .googleScopeMissing: return L10n.tr("没有获得访问邮件的权限")
        case .googleSignInFailed: return L10n.tr("Google 登录没有完成")
        case .archiveReadOnly: return L10n.tr("存档账号不支持此操作")
        }
    }

    /// 用户该怎么做
    public var advice: String {
        switch self {
        case .authenticationFailed(_, let provider):
            switch provider {
            case "gmail": return L10n.tr("请使用“应用专用密码”而不是 Google 账号密码：开启两步验证后，在 myaccount.google.com/apppasswords 生成。")
            case "qq", "163", "126": return L10n.tr("请使用“授权码”而不是登录密码，并确认已在网页版设置中开启 IMAP 服务。")
            default: return L10n.tr("请检查密码；很多邮箱要求使用授权码或应用专用密码。")
            }
        case .imapDisabled: return L10n.tr("请登录邮箱网页版，在设置中开启 IMAP 服务后重试。")
        case .cannotConnect: return L10n.tr("请检查网络连接，以及高级设置中的服务器地址和端口（通常为 993）。")
        case .timeout: return L10n.tr("网络较慢或服务器无响应，稍后会自动重试，也可以按 ⌘R 立即重试。")
        case .connectionLost: return L10n.tr("稍后会自动重试；已下载的邮件仍可阅读和搜索。")
        case .server: return L10n.tr("稍后会自动重试；如果持续出现，请检查邮箱网页版是否正常。")
        case .messageNotFound: return L10n.tr("它可能已在其他设备上被删除，下次同步后会从列表中移除。")
        case .diskFull: return L10n.tr("请清理磁盘空间（至少留出 500 MB），空间足够后会自动继续。")
        case .credentialsMissing: return L10n.tr("请删除此账号后重新添加。")
        case .invalidAccount: return L10n.tr("请检查填写的内容后重试。")
        case .reauthRequired(let reason, _):
            let why = switch reason {
            case .revoked: L10n.tr("你可能在 Google 账号里撤销了 inlook 的访问，或修改了密码。")
            case .clientChanged: L10n.tr("inlook 的 Google 登录配置已更改。")
            case .rejectedByServer: L10n.tr("Google 不再接受之前的登录。")
            }
            return why + L10n.tr("重新登录后会继续收信，已下载的邮件都在。")
        case .blockedByAdmin:
            return L10n.tr("这不是密码问题。请联系学校或公司的 IT 部门，请他们允许 inlook 访问邮件；如果他们允许应用专用密码，也可以改用应用专用密码。")
        case .microsoftSignInFailed(let detail), .microsoftReauth(let detail), .microsoftAccessDenied(let detail):
            return detail + L10n.tr("。已缓存的邮件和草稿会保留。")
        case .googleScopeMissing:
            return L10n.tr("在 Google 授权页面上需要勾选允许访问邮件，inlook 才能收信。inlook 只会执行你明确发起的操作。")
        case .googleSignInFailed: return L10n.tr("请重试；如果反复出现，请检查网络后再试。")
        case .archiveReadOnly: return L10n.tr("存档只保存在这台 Mac 上，不连接任何服务器，不能移动、标为垃圾或发信。")
        }
    }

    /// Failures that retrying on a timer cannot fix: the user has to sign in again or change something.
    public var needsUserAction: Bool {
        switch self {
        case .microsoftReauth, .microsoftAccessDenied, .reauthRequired, .blockedByAdmin, .googleScopeMissing, .credentialsMissing, .authenticationFailed: true
        default: false
        }
    }

    /// Server's own words, when there are any, for the details view.
    public var serverDetail: String? {
        switch self {
        case .authenticationFailed(let m, _): return m.isEmpty ? nil : m
        case .cannotConnect(_, let u): return u
        case .reauthRequired(_, let d), .blockedByAdmin(_, let d), .googleSignInFailed(let d): return d.isEmpty ? nil : d
        default: return nil
        }
    }

    /// Maps protocol and transport failures. LOGIN failures are mapped separately by the account session.
    public static func from(_ error: Error, host: String) -> MailError {
        switch error {
        case let e as MailError: return e
        case let e as IMAPError:
            switch e {
            case .timeout: return .timeout
            case .closed: return .connectionLost
            case .cannotConnect(let s): return .cannotConnect(host: host, underlying: s)
            case .no(let s), .bad(let s), .protocolError(let s): return .server(s)
            case .authChallenge(_, let text): return .reauthRequired(.rejectedByServer, detail: text)
            }
        case let e as TransportError:
            switch e {
            case .timeout: return .timeout
            case .closed: return .connectionLost
            case .cannotConnect(let s): return .cannotConnect(host: host, underlying: s)
            }
        default:
            return .server(String(describing: error))
        }
    }

    /// The server says the organisation's administrator turned access off (FR-215, FR-216).
    /// e.g. Gmail: "IMAP access is disabled for your domain. Please contact your domain administrator".
    public static func adminBlock(_ serverMessage: String, email: String) -> MailError? {
        let m = serverMessage.lowercased()
        let signs = ["disabled for your domain", "domain administrator", "your administrator", "contact your admin",
                     "admin_policy_enforced", "管理员"]
        guard signs.contains(where: { m.contains($0) }) else { return nil }
        return .blockedByAdmin(domain: GoogleAuthRequest.domain(of: email), detail: serverMessage)
    }

    /// LOGIN was refused: distinguish "the admin turned it off", "IMAP is switched off" and "wrong password".
    public static func loginRefused(_ serverMessage: String, provider: String, email: String = "") -> MailError {
        if !email.isEmpty, let blocked = adminBlock(serverMessage, email: email) { return blocked }
        let m = serverMessage.lowercased()
        let disabled = ["not enabled for imap", "imap is disabled", "imap disabled", "imap service is not open",
                        "未开启", "没有开启", "imap服务已关闭", "imap 服务已关闭", "please enable imap"]
        if disabled.contains(where: { m.contains($0) }) { return .imapDisabled(provider: provider) }
        return .authenticationFailed(serverMessage: serverMessage, provider: provider)
    }
}

extension MailError: LocalizedError {
    public var errorDescription: String? { userMessage }
    public var recoverySuggestion: String? { advice }
}
