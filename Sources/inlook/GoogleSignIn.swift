import AppKit
import AuthenticationServices
import MyMailCore

/// Opens Google's own sign-in page and returns the callback URL; nil when the user closed it (research.md R201).
@MainActor
protocol GoogleAuthorizing: AnyObject {
    func authorize(_ request: GoogleAuthRequest) async throws -> URL?
    func cancel()
}

/// The system's secure sign-in window. It shares Safari's sign-in state, so school single sign-on, two-step
/// verification and passkeys work as they do in the browser; inlook never sees the Google password (FR-202).
@MainActor
final class SystemGoogleSignIn: NSObject, GoogleAuthorizing, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    var isActive: Bool { session != nil }

    func authorize(_ request: GoogleAuthRequest) async throws -> URL? {
        // One sign-in at a time.
        guard session == nil else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: request.url,
                                                     callback: .customScheme(request.callbackScheme)) { [weak self] url, error in
                Task { @MainActor in self?.session = nil }
                if let url {
                    continuation.resume(returning: url)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(returning: nil)
                } else if let error {
                    continuation.resume(throwing: MailError.googleSignInFailed(error.localizedDescription))
                } else {
                    continuation.resume(returning: nil)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: MailError.googleSignInFailed("无法打开 Google 登录窗口"))
            }
        }
    }

    func cancel() {
        session?.cancel()
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
        }
    }
}
