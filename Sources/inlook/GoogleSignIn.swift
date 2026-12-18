import AppKit
import AuthenticationServices
import MyMailCore

/// Opens Google's own sign-in page and returns the callback URL, or nil on cancellation.
@MainActor
protocol GoogleAuthorizing: AnyObject {
    func authorize(_ request: GoogleAuthRequest) async throws -> URL?
    func cancel()
}

/// Packaged builds open the user's default browser. A bare SwiftPM executable
/// cannot register a URL scheme, so it needs the system authentication session.
@MainActor
final class SystemGoogleSignIn: NSObject, GoogleAuthorizing, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var browserRequest: GoogleAuthRequest?

    private var pending: (id: UUID, continuation: CheckedContinuation<URL?, Error>)?
    var isActive: Bool { pending != nil }

    func authorize(_ request: GoogleAuthRequest) async throws -> URL? {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        if types?.contains(where: {
            ($0["CFBundleURLSchemes"] as? [String])?.contains(request.callbackScheme) == true
        }) == true {
            return try await openInBrowser(request) { NSWorkspace.shared.open($0) }
        }
        return try await runSession { completion in
            let session = ASWebAuthenticationSession(url: request.url,
                                                     callback: .customScheme(request.callbackScheme),
                                                     completionHandler: completion)
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            return session.start()
        }
    }

    func openInBrowser(_ request: GoogleAuthRequest, open: (URL) -> Bool) async throws -> URL? {
        try await runSession { _ in
            browserRequest = request
            return open(request.url)
        }
    }

    func receive(_ url: URL) {
        guard let id = pending?.id, browserRequest?.matchesCallback(url) == true else { return }
        finish(id, .success(url))
    }

    // Safari can reply on an XPC queue. The callback itself must be Sendable so that
    // Swift 6 doesn't check MainActor isolation before we can hop to the main actor.
    func runSession(_ start: (@escaping @Sendable (URL?, Error?) -> Void) -> Bool) async throws -> URL? {
        guard !isActive else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            pending = (id, continuation)
            let started = start { @Sendable [weak self] url, error in
                Task { @MainActor in
                    if let url {
                        self?.finish(id, .success(url))
                    } else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        self?.finish(id, .failure(.googleSignInFailed(error.localizedDescription)))
                    } else {
                        self?.finish(id, .success(nil))
                    }
                }
            }
            if !started {
                finish(id, .failure(.googleSignInFailed(L10n.tr("无法打开 Google 登录窗口"))))
            }
        }
    }

    private func finish(_ id: UUID, _ result: Result<URL?, MailError>) {
        // A callback can arrive after cancellation or after another attempt has begun.
        guard let pending, pending.id == id else { return }
        self.pending = nil
        browserRequest = nil
        session = nil
        pending.continuation.resume(with: result)
    }

    func cancel() {
        guard let id = pending?.id else { return }
        session?.cancel()
        finish(id, .success(nil))
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
        }
    }
}
