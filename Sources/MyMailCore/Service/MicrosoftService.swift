import Foundation

extension MailEnvironment {
    var microsoftClient: MicrosoftOAuthClient? {
        microsoftConfig.map { MicrosoftOAuthClient(config: $0, http: http, now: now) }
    }
}

extension MailService {
    public nonisolated var microsoftConfig: MicrosoftOAuthConfig? { env.microsoftConfig }
    public func completeMicrosoftSignIn(code: String, request: MicrosoftAuthRequest) async throws -> MicrosoftAuthorization {
        guard let client = env.microsoftClient else { throw MailError.microsoftSignInFailed(L10n.tr("此版本尚未配置 Microsoft 登录")) }
        return try await client.exchange(code, request: request)
    }
    public func addMicrosoftAccount(_ authorization: MicrosoftAuthorization, startSync: Bool = true) async throws -> Account {
        guard env.microsoftConfig?.clientID == authorization.grant.clientID else { throw MailError.microsoftSignInFailed(L10n.tr("客户端配置不匹配")) }
        let grant = authorization.grant
        guard MicrosoftOAuthClient.permits(grant.scope, MicrosoftOAuthConfig.imapScope) else { throw MailError.microsoftAccessDenied(L10n.tr("缺少收信权限")) }
        var a = try AccountDraft(email: grant.email, providerID: grant.tenant == MicrosoftOAuthConfig.consumerTenant ? "outlook" : "microsoft365",
                                 host: "outlook.office365.com", username: grant.email).validated(now: env.now())
        a.auth = .microsoft
        try await ensureNew(a)
        let provider = MicrosoftTokenProvider(accountID: a.id, client: env.microsoftClient, credentials: env.credentials, now: env.now, initial: authorization.token)
        return try await register(a, probe: AccountSession(account: a, credential: .microsoft(provider), env: env), startSync: startSync,
                                  save: { try grant.save(a.id, to: self.env.credentials) },
                                  discard: { self.env.credentials.deletePassword(for: MicrosoftGrant.key(a.id)) })
    }
    public func reauthorizeMicrosoft(_ id: String, with authorization: MicrosoftAuthorization) async throws {
        guard configuringSMTP.insert(id).inserted else { throw ComposeError.busy }
        defer { configuringSMTP.remove(id) }
        guard let a = await account(id), a.host.lowercased() == "outlook.office365.com", a.port == 993,
              env.microsoftConfig?.clientID == authorization.grant.clientID else { throw MailError.microsoftSignInFailed(L10n.tr("这个账号无法切换到 Microsoft 登录")) }
        let old = MicrosoftGrant.load(id, from: env.credentials)
        guard old.map({ $0.identity == authorization.grant.identity }) ?? (a.email.lowercased() == authorization.email.lowercased()) else {
            throw MailError.microsoftSignInFailed(L10n.tr("你登录的不是原来的 Microsoft 邮箱，请重新选择账号"))
        }
        var updated = a
        updated.auth = .microsoft
        updated.provider = authorization.grant.tenant == MicrosoftOAuthConfig.consumerTenant ? "outlook" : "microsoft365"
        // Preserve a previously working mailbox username when its stable identity matches.
        let tokens = MicrosoftTokenProvider(accountID: id, client: env.microsoftClient, credentials: env.credentials, now: env.now, initial: authorization.token)
        let probe = AccountSession(account: updated, credential: .microsoft(tokens), env: env)
        do {
            let conn = try await probe.syncConnection()
            _ = try await probe.select(conn, "INBOX")
            await probe.closeAll()
        } catch { await probe.closeAll(); throw error }
        guard !removingAccounts.contains(id), await account(id) != nil else { throw ComposeError.unavailableAccount }
        await engine.resetSession(id)
        guard !removingAccounts.contains(id), await account(id) != nil else { throw ComposeError.unavailableAccount }
        try authorization.grant.save(id, to: env.credentials)
        do { try await store.setMicrosoftAuth(id, provider: updated.provider) }
        catch {
            let exists = await account(id) != nil
            if exists, !removingAccounts.contains(id), let old { try? old.save(id, to: env.credentials) }
            else { env.credentials.deletePassword(for: MicrosoftGrant.key(id)) }
            throw error
        }
        env.credentials.deletePassword(for: "SMTP." + id)
        env.credentials.deletePassword(for: id)
        emit(.accountsChanged)
        refresh(id)
    }
}

extension MailStore {
    func setMicrosoftAuth(_ id: String, provider: String) throws {
        try db.transaction {
            guard try db.run("UPDATE account SET auth='microsoft', provider=? WHERE id=?", [.text(provider), .text(id)]) == 1 else { throw ComposeError.unavailableAccount }
            try db.run("UPDATE compose_preferences SET smtp=NULL WHERE account_id=?", [.text(id)])
        }
    }
}
