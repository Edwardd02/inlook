import Foundation
import Security

/// Where app passwords live (FR-005). Production uses the macOS Keychain; tests use memory.
public protocol CredentialStore: Sendable {
    func setPassword(_ password: String, for accountID: String) throws
    func password(for accountID: String) -> String?
    func deletePassword(for accountID: String)
}

public struct KeychainCredentialStore: CredentialStore {
    private let service: String

    public init(service: String = "MyMail.IMAP") { self.service = service }

    public func setPassword(_ password: String, for accountID: String) throws {
        let match: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: accountID]
        let updated = SecItemUpdate(match as CFDictionary, [kSecValueData: Data(password.utf8)] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw MailError.invalidAccount(L10n.tr("无法更新钥匙串凭据（错误 \(updated)）")) }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
            kSecAttrLabel: L10n.tr("inlook 邮箱授权码"),
            kSecValueData: Data(password.utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw MailError.invalidAccount(L10n.tr("无法把密码保存到钥匙串（错误 \(status)）"))
        }
    }

    public func password(for accountID: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func deletePassword(for accountID: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func setPassword(_ password: String, for accountID: String) throws {
        lock.withLock { values[accountID] = password }
    }

    public func password(for accountID: String) -> String? {
        lock.withLock { values[accountID] }
    }

    public func deletePassword(for accountID: String) {
        _ = lock.withLock { values.removeValue(forKey: accountID) }
    }
}

// MARK: - Google sign-in grants (data-model.md GoogleGrant)

/// The long-lived part of a Google sign-in. Lives only in the Keychain (FR-210, constitution II).
public struct GoogleGrant: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// data-model.md GoogleGrant.refreshToken — required, never logged
    public var refreshToken: String
    /// data-model.md GoogleGrant.clientID — the client that issued it
    public var clientID: String
    /// data-model.md GoogleGrant.email — the signed-in account, lowercased
    public var email: String
    /// data-model.md GoogleGrant.scope — must include the mail scope
    public var scope: String
    /// data-model.md GoogleGrant.grantedAt
    public var grantedAt: Date

    public init(refreshToken: String, clientID: String, email: String, scope: String, grantedAt: Date) {
        self.refreshToken = refreshToken
        self.clientID = clientID
        self.email = email.lowercased()
        self.scope = scope
        self.grantedAt = grantedAt
    }

    /// The rules data-model.md GoogleGrant puts on its fields.
    func validated() throws -> GoogleGrant {
        guard !refreshToken.isEmpty, !clientID.isEmpty, email.contains("@"),
              GoogleOAuthClient.grants(scope, GoogleOAuthConfig.mailScope) else {
            throw MailError.googleSignInFailed(L10n.tr("登录凭据不完整，无法保存"))
        }
        return self
    }

    public var description: String { "GoogleGrant(\(email), ***)" }
    public var debugDescription: String { description }
}

public protocol GoogleGrantStore: Sendable {
    func setGrant(_ grant: GoogleGrant, for accountID: String) throws
    func grant(for accountID: String) -> GoogleGrant?
    func deleteGrant(for accountID: String)
}

public struct KeychainGoogleGrantStore: GoogleGrantStore {
    private let service: String

    public init(service: String = "MyMail.GoogleOAuth") { self.service = service }

    public func setGrant(_ grant: GoogleGrant, for accountID: String) throws {
        let data = try Self.encoder.encode(grant.validated())
        deleteGrant(for: accountID)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
            kSecAttrLabel: L10n.tr("inlook Google 登录授权"),
            kSecValueData: data,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw MailError.invalidAccount(L10n.tr("无法把 Google 登录授权保存到钥匙串（错误 \(status)）"))
        }
    }

    public func grant(for accountID: String) -> GoogleGrant? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? Self.decoder.decode(GoogleGrant.self, from: data)
    }

    public func deleteGrant(for accountID: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

public final class InMemoryGoogleGrantStore: GoogleGrantStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: GoogleGrant] = [:]

    public init() {}

    public func setGrant(_ grant: GoogleGrant, for accountID: String) throws {
        let grant = try grant.validated()
        lock.withLock { values[accountID] = grant }
    }

    public func grant(for accountID: String) -> GoogleGrant? {
        lock.withLock { values[accountID] }
    }

    public func deleteGrant(for accountID: String) {
        _ = lock.withLock { values.removeValue(forKey: accountID) }
    }
}
