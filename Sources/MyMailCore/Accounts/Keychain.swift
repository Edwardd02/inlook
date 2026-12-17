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
        deletePassword(for: accountID)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID,
            kSecAttrLabel: "inlook 邮箱授权码",
            kSecValueData: Data(password.utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw MailError.invalidAccount("无法把密码保存到钥匙串（错误 \(status)）")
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
