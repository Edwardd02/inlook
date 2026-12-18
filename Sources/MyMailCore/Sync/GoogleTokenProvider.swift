import Foundation

/// Short-lived access tokens for one Google account (research.md R204).
///
/// The token lives only in memory (data-model.md AccessToken.value). It is renewed when less than five minutes
/// remain (data-model.md AccessToken.expiresAt) or after IMAP rejected it; concurrent callers share one renewal.
actor GoogleTokenProvider {
    private let accountID: String
    private let client: GoogleOAuthClient?
    private let grants: any GoogleGrantStore
    private let now: @Sendable () -> Date
    private var token: AccessToken?
    private var renewal: Task<AccessToken, any Error>?

    init(accountID: String, client: GoogleOAuthClient?, grants: any GoogleGrantStore,
         now: @escaping @Sendable () -> Date, initial: AccessToken? = nil) {
        self.accountID = accountID
        self.client = client
        self.grants = grants
        self.now = now
        token = initial
    }

    /// A token valid for at least five more minutes.
    func accessToken() async throws(MailError) -> String {
        if let token, token.isFresh(at: now()) { return token.value }
        return try await renew().value
    }

    /// IMAP refused the current token: the next request renews it.
    func invalidate() {
        token = nil
    }

    private func renew() async throws(MailError) -> AccessToken {
        if let renewal { return try await Self.value(of: renewal) }
        guard let client else {
            throw .reauthRequired(.clientChanged, detail: L10n.tr("此版本的 inlook 没有配置 Google 登录"))
        }
        guard let grant = grants.grant(for: accountID) else {
            throw .reauthRequired(.revoked, detail: L10n.tr("钥匙串中找不到 Google 登录授权"))
        }
        let task = Task { () async throws -> AccessToken in try await client.refresh(grant) }
        renewal = task
        defer { renewal = nil }
        let fresh = try await Self.value(of: task)
        token = fresh
        return fresh
    }

    private static func value(of task: Task<AccessToken, any Error>) async throws(MailError) -> AccessToken {
        do {
            return try await task.value
        } catch let e as MailError {
            throw e
        } catch {
            throw MailError.from(error, host: GoogleOAuthClient.host)
        }
    }
}
