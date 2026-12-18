import Foundation

public enum AIPermission: Sendable {
    case read, draft, moveJunk
}

/// Decides each AI request from the settings as they are right now (spec 008 data-model.md 策略判定).
/// Never cached across requests, so a switch changed in Settings applies to the very next request (FR-802).
public struct AIAccessPolicy: Sendable {
    public let settings: AIAccessSettings

    public init(_ settings: AIAccessSettings) {
        self.settings = settings
    }

    /// Throws when AI access is off or the permission is not granted (FR-804).
    public func require(_ permission: AIPermission) throws {
        guard settings.enabled else {
            throw AIToolFailure(.accessDisabled, L10n.tr("AI 访问未开启。请在 inlook 的“设置 → AI 访问”中开启。"))
        }
        let granted: Bool
        let name: String
        switch permission {
        case .read: granted = settings.canRead; name = L10n.tr("读取邮件")
        case .draft: granted = settings.effectiveCanDraft; name = L10n.tr("起草邮件")
        case .moveJunk: granted = settings.effectiveCanMoveJunk; name = L10n.tr("移入垃圾箱")
        }
        guard granted else {
            throw AIToolFailure(.permissionDenied, L10n.tr("未授予“\(name)”权限。可在 inlook 的“设置 → AI 访问”中开启。"))
        }
    }

    public func allows(account accountID: String) -> Bool {
        settings.enabled && settings.accounts.contains(accountID)
    }

    /// Accounts the AI may see, in the order given.
    public func visible(_ accounts: [Account]) -> [Account] {
        accounts.filter { allows(account: $0.id) }
    }

    public enum Target: Sendable { case message, account, draft }

    /// The same answer for “does not exist” and “not opened to AI”, so nothing leaks about closed accounts.
    public static func notFound(_ what: Target = .message) -> AIToolFailure {
        switch what {
        case .message: return AIToolFailure(.notFound, L10n.tr("未找到该邮件，或它所在的账号未向 AI 开放。"))
        case .account: return AIToolFailure(.notFound, L10n.tr("未找到该账号，或它未向 AI 开放。"))
        case .draft: return AIToolFailure(.notFound, L10n.tr("未找到该草稿。AI 只能修改自己起草的草稿。"))
        }
    }

    public func requireAccount(_ accountID: String, what: Target = .message) throws {
        guard allows(account: accountID) else { throw Self.notFound(what) }
    }
}
