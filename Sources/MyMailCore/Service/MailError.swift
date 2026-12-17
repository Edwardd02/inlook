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

    /// 发生了什么
    public var userMessage: String {
        switch self {
        case .authenticationFailed(_, let provider):
            switch provider {
            case "gmail": return "Gmail 拒绝登录"
            case "qq", "163", "126": return "邮箱拒绝登录"
            default: return "用户名或密码错误"
            }
        case .imapDisabled: return "该邮箱尚未开启 IMAP 服务"
        case .cannotConnect(let host, _): return "无法连接到服务器 \(host)"
        case .timeout: return "连接超时"
        case .connectionLost: return "连接中断"
        case .server(let text): return "服务器返回错误：\(text)"
        case .messageNotFound: return "服务器上找不到这封邮件"
        case .diskFull: return "磁盘空间不足，同步已暂停"
        case .credentialsMissing: return "钥匙串中找不到该账号的密码"
        case .invalidAccount(let reason): return reason
        }
    }

    /// 用户该怎么做
    public var advice: String {
        switch self {
        case .authenticationFailed(_, let provider):
            switch provider {
            case "gmail": return "请使用“应用专用密码”而不是 Google 账号密码：开启两步验证后，在 myaccount.google.com/apppasswords 生成。"
            case "qq", "163", "126": return "请使用“授权码”而不是登录密码，并确认已在网页版设置中开启 IMAP 服务。"
            default: return "请检查密码；很多邮箱要求使用授权码或应用专用密码。"
            }
        case .imapDisabled: return "请登录邮箱网页版，在设置中开启 IMAP 服务后重试。"
        case .cannotConnect: return "请检查网络连接，以及高级设置中的服务器地址和端口（通常为 993）。"
        case .timeout: return "网络较慢或服务器无响应，稍后会自动重试，也可以按 ⌘R 立即重试。"
        case .connectionLost: return "稍后会自动重试；已下载的邮件仍可阅读和搜索。"
        case .server: return "稍后会自动重试；如果持续出现，请检查邮箱网页版是否正常。"
        case .messageNotFound: return "它可能已在其他设备上被删除，下次同步后会从列表中移除。"
        case .diskFull: return "请清理磁盘空间（至少留出 500 MB），空间足够后会自动继续。"
        case .credentialsMissing: return "请删除此账号后重新添加。"
        case .invalidAccount: return "请检查填写的内容后重试。"
        }
    }

    /// Server's own words, when there are any, for the details view.
    public var serverDetail: String? {
        switch self {
        case .authenticationFailed(let m, _): return m.isEmpty ? nil : m
        case .cannotConnect(_, let u): return u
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

    /// LOGIN was refused: distinguish "IMAP is switched off" from "wrong password".
    public static func loginRefused(_ serverMessage: String, provider: String) -> MailError {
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
