import AppKit
import AuthenticationServices
import MyMailCore

@MainActor
final class MicrosoftSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var pending: (UUID, CheckedContinuation<URL?, Error>)?
    var isActive: Bool { pending != nil }
    func authorize(_ request: MicrosoftAuthRequest) async throws -> URL? {
        guard !isActive else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            pending = (id, continuation)
            let session = ASWebAuthenticationSession(url: request.url, callback: .customScheme("msauth.local.inlook.app")) { @Sendable [weak self] url, error in
                Task { @MainActor in
                    if let url { self?.finish(id, .success(url)) }
                    else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        self?.finish(id, .failure(MailError.microsoftSignInFailed(L10n.tr("无法完成系统登录，请重试"))))
                    } else { self?.finish(id, .success(nil)) }
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(id, .failure(MailError.microsoftSignInFailed(L10n.tr("无法打开系统登录窗口")))) }
        }
    }
    private func finish(_ id: UUID, _ result: Result<URL?, Error>) {
        guard let pending, pending.0 == id else { return }
        self.pending = nil; session = nil
        pending.1.resume(with: result)
    }
    func cancel() {
        guard let id = pending?.0 else { return }
        session?.cancel()
        finish(id, .success(nil))
    }
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.mainWindow ?? NSWindow() }
    }
}

extension AppModel {
    var microsoftSignInAvailable: Bool { service?.microsoftConfig != nil }
    func authorizeWithMicrosoft(hint: String, accountID: String? = nil) async throws -> MicrosoftAuthorization? {
        guard !microsoftSignIn.isActive else { return nil }
        guard let service, let config = service.microsoftConfig else { throw MailError.microsoftSignInFailed(L10n.tr("此版本未配置 Microsoft 登录，请按项目设置说明配置客户端")) }
        waitingForMicrosoftAccountID = accountID
        defer { waitingForMicrosoftAccountID = nil }
        let request = MicrosoftAuthRequest(config: config, loginHint: hint)
        guard let callback = try await microsoftSignIn.authorize(request), let code = try request.authorizationCode(from: callback) else { return nil }
        NSApp.activate()
        return try await service.completeMicrosoftSignIn(code: code, request: request)
    }
    func addMicrosoftAccount(_ authorization: MicrosoftAuthorization) async throws {
        guard let service else { return }
        let account = try await service.addMicrosoftAccount(authorization)
        await added(account)
    }
    func signInMicrosoftAgain(_ account: Account) {
        guard !signingIn.contains(account.id), let service else { return }
        signingIn.insert(account.id)
        Task {
            defer { signingIn.remove(account.id) }
            do {
                guard let authorization = try await authorizeWithMicrosoft(hint: account.email, accountID: account.id) else { return }
                try await service.reauthorizeMicrosoft(account.id, with: authorization)
                await reloadAccounts()
            } catch { Self.present(MailError.from(error, host: account.host)) }
        }
    }
}
