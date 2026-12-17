import AppKit
import SwiftUI
import WebKit
import MyMailCore

/// Builds the document shown in the reader (research.md R13): a Content-Security-Policy is placed first,
/// blocking every remote resource unless the user allowed it for this message.
enum MailDocument {
    static func html(for detail: MessageDetail, allowRemote: Bool) -> String {
        let csp = allowRemote
            ? "default-src 'none'; img-src * data: blob:; style-src * 'unsafe-inline'; font-src * data:; media-src *"
            : "default-src 'none'; img-src data: blob:; style-src 'unsafe-inline'; font-src data:"
        let head = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\"><meta charset=\"utf-8\">"
            + "<meta name=\"referrer\" content=\"no-referrer\">"
        if let html = detail.html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let style = "<style>html{background:#fff}body{margin:16px;font-family:-apple-system,'PingFang SC',sans-serif;"
                + "font-size:14px;line-height:1.5;color:#1d1d1f;word-wrap:break-word}img{max-width:100%;height:auto}</style>"
            return head + style + html
        }
        let style = "<style>:root{color-scheme:light dark}body{margin:16px;font:14px/1.6 -apple-system,'PingFang SC',sans-serif;"
            + "white-space:pre-wrap;word-wrap:break-word}a{color:-apple-system-blue}</style>"
        return head + style + "<body>" + HTMLText.linkify(HTMLText.escape(detail.text ?? "")) + "</body>"
    }
}

/// WKWebView with mail scripts disabled; links open in the default browser; hovered link addresses are
/// reported by a script that runs in the app's own isolated world (the mail's scripts never run).
struct MailWebView: NSViewRepresentable {
    let html: String
    var onHover: (String) -> Void

    private static let hoverScript = """
    document.addEventListener('mouseover', function (e) {
      var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
      window.webkit.messageHandlers.hover.postMessage(a ? a.href : '');
    }, true);
    """

    func makeCoordinator() -> Coordinator { Coordinator(onHover: onHover) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let world = WKContentWorld.world(name: "inlookHover")
        config.userContentController.addUserScript(
            WKUserScript(source: Self.hoverScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        config.userContentController.add(context.coordinator, contentWorld: world, name: "hover")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onHover = onHover
        if context.coordinator.loadedHTML != html {
            context.coordinator.loadedHTML = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onHover: (String) -> Void
        var loadedHTML: String?

        init(onHover: @escaping (String) -> Void) { self.onHover = onHover }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.navigationType == .linkActivated {
                if let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
            // Only our own loadHTMLString document may load; block meta refreshes, redirects and frames.
            if action.targetFrame?.isMainFrame == true, url?.scheme == "about" || url == nil {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            onHover(message.body as? String ?? "")
        }
    }
}
