import AuthenticationServices
import Foundation
import MyMailCore
import Testing
@testable import inlook

@MainActor
@Suite("Google 登录窗口回调")
struct GoogleSignInTests {
    @Test func defaultBrowserRoundTripOnlyAcceptsCurrentRedirect() async throws {
        let config = try #require(GoogleOAuthConfig(clientID: "123-test.apps.googleusercontent.com"))
        let request = GoogleAuthRequest(config: config, loginHint: nil, state: "good")
        let base = request.redirectURI
        let callback = try #require(URL(string: base + "?state=good&code=sample"))
        let signIn = SystemGoogleSignIn()
        signIn.receive(callback)
        let result = try await signIn.openInBrowser(request) { url in
            #expect(url == request.url)
            #expect(signIn.isActive)
            for invalid in ["other:/oauth2redirect?state=good&code=a",
                            request.callbackScheme + "://other/oauth2redirect?state=good&code=b",
                            base + "/other?state=good&code=c", base + "?state=old&error=access_denied",
                            base + "?state=old&state=good&code=d", base + "?code=e"] {
                signIn.receive(URL(string: invalid)!)
                #expect(signIn.isActive)
            }
            signIn.receive(callback)
            signIn.receive(callback)
            return true
        }
        #expect(result == callback)
        #expect(!signIn.isActive)
    }

    @Test func cannotOpenBrowserAndCancelledTabAllowRetry() async throws {
        let config = try #require(GoogleOAuthConfig(clientID: "123-test.apps.googleusercontent.com"))
        let request = GoogleAuthRequest(config: config, loginHint: nil)
        let signIn = SystemGoogleSignIn()
        do {
            _ = try await signIn.openInBrowser(request) { _ in false }
            Issue.record("Expected open failure")
        } catch {
            #expect(error as? MailError == .googleSignInFailed("无法打开 Google 登录窗口"))
        }
        #expect(!signIn.isActive)
        let result = try await signIn.openInBrowser(request) { _ in
            signIn.cancel()
            return true
        }
        #expect(result == nil)
        #expect(!signIn.isActive)
    }

    @Test func backgroundCallbackReachesCodeExchange() async throws {
        let signIn = SystemGoogleSignIn()
        let config = try #require(GoogleOAuthConfig(clientID: "123-test.apps.googleusercontent.com"))
        let request = GoogleAuthRequest(config: config, loginHint: nil, state: "test")
        let url = try #require(URL(string: request.redirectURI + "?code=sample&state=test"))
        let result = try await signIn.runSession { completion in
            DispatchQueue(label: "test.browser.reply").async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                completion(url, nil)
            }
            return true
        }
        let callback = try #require(result)
        #expect(try request.authorizationCode(from: callback) == "sample")
        #expect(!signIn.isActive)
    }

    @Test func browserCancellationAndFailureAllowRetry() async throws {
        let signIn = SystemGoogleSignIn()
        let result = try await signIn.runSession { completion in
            DispatchQueue.global().async {
                completion(nil, ASWebAuthenticationSessionError(.canceledLogin))
            }
            return true
        }
        #expect(result == nil)
        #expect(!signIn.isActive)
        do {
            _ = try await signIn.runSession { completion in
                DispatchQueue.global().async { completion(nil, URLError(.timedOut)) }
                return true
            }
            Issue.record("Expected a sign-in error")
        } catch {
            #expect(error as? MailError == .googleSignInFailed(URLError(.timedOut).localizedDescription))
        }
        #expect(!signIn.isActive)
    }

    @Test func cancelWithoutBrowserReplyAllowsRetry() async throws {
        let signIn = SystemGoogleSignIn()
        let result = try await signIn.runSession { _ in
            Task { @MainActor in signIn.cancel() }
            return true
        }
        #expect(result == nil)
        #expect(!signIn.isActive)
    }

    @Test func lateCallbackCannotCompleteNextAttempt() async throws {
        let signIn = SystemGoogleSignIn()
        var previous: (@Sendable (URL?, Error?) -> Void)?
        do {
            _ = try await signIn.runSession { previous = $0; return false }
            Issue.record("Expected start failure")
        } catch {
            #expect(error as? MailError == .googleSignInFailed("无法打开 Google 登录窗口"))
        }
        let current = try #require(URL(string: "test:/oauth2redirect?code=current"))
        let result = try await signIn.runSession { completion in
            previous?(nil, nil)
            completion(current, nil)
            completion(nil, nil)
            return true
        }
        #expect(result == current)
        #expect(!signIn.isActive)
    }
}
