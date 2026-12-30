#if os(macOS)
import SwiftUI
import WebKit

struct MarkdownPreview: NSViewRepresentable {
    let url: URL
    let allowsExternalImages: Bool
    var isRendered: Binding<Bool> = .constant(false)

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        // Hardened configuration for previewing untrusted markdown:
        // 1. JavaScript is disabled so a `javascript:` URL or injected
        //    `<script>` in user content can't run.
        // 2. The base URL is nil at load time (see `updateNSView`) so
        //    relative `file://` references can't read arbitrary local
        //    files. Both together turn the WKWebView into a strictly
        //    layout/styling renderer.
        // 3. A `WKNavigationDelegate` is attached to refuse navigations
        //    to anything other than `http`, `https`, and `mailto` —
        //    defense-in-depth in case a link still slips through, and
        //    so any external link is opened with `NSWorkspace` rather
        //    than letting the WebView race the OS for handling.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = false
        configuration.defaultWebpagePreferences = preferences

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.isRendered = isRendered
        guard context.coordinator.currentURL != url ||
              context.coordinator.allowsExternalImages != allowsExternalImages else { return }

        context.coordinator.cancellation?.cancel()
        let cancellation = PreviewLoadCancellation()
        context.coordinator.cancellation = cancellation
        context.coordinator.currentURL = url
        context.coordinator.allowsExternalImages = allowsExternalImages
        context.coordinator.generation += 1
        context.coordinator.renderedNavigation = nil
        let generation = context.coordinator.generation
        let targetURL = url
        let allowsExternalImages = allowsExternalImages

        nsView.loadHTMLString(MarkdownHTMLRenderer.loadingHTML, baseURL: nil)

        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellation.isCancelled else { return }
            // Route through the shared size-capped loader like
            // every other text preview: an unbounded read of a
            // multi-GB file (plus the HTML expansion on top)
            // could exhaust the process just by selecting it.
            let html: String
            let didRender: Bool
            switch PreviewTextLoader.load(at: targetURL, limit: MarkdownHTMLRenderer.maxDocumentBytes) {
            case let .success(text):
                guard let document = MarkdownHTMLRenderer.renderDocument(
                    for: text,
                    allowsExternalImages: allowsExternalImages,
                    baseDirectory: targetURL.deletingLastPathComponent(),
                    cancellation: cancellation
                ) else { return }
                html = document.html
                didRender = document.isRendered
            case let .tooLarge(actualBytes):
                if actualBytes > PreviewTextLoader.maxBytes {
                    let message = MarkdownInlineHTML.escapeHTML(
                        PreviewTextLoader.tooLargeMessage(actualBytes: actualBytes)
                    )
                    html = MarkdownHTMLDocument.document(body: "<p>\(message)</p>")
                } else {
                    html = MarkdownHTMLRenderer.oversizedDocumentHTML
                }
                didRender = false
            case .unreadable:
                html = MarkdownHTMLDocument.document(body: "<p>\(MarkdownInlineHTML.escapeHTML(String(localized: "Unable to read file")))</p>")
                didRender = false
            }
            guard !cancellation.isCancelled else { return }

            DispatchQueue.main.async {
                guard context.coordinator.generation == generation, !cancellation.isCancelled else { return }
                // baseURL nil: relative paths inside the rendered HTML
                // (intentional or attacker-injected) cannot resolve to
                // a `file://` URL and read arbitrary local files.
                let navigation = nsView.loadHTMLString(html, baseURL: nil)
                context.coordinator.renderedNavigation = didRender ? navigation : nil
            }
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.generation += 1
        coordinator.cancellation?.cancel()
        coordinator.cancellation = nil
        coordinator.renderedNavigation = nil
        nsView.stopLoading()
        nsView.loadHTMLString(MarkdownHTMLRenderer.loadingHTML, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var currentURL: URL?
        var allowsExternalImages = false
        var generation = 0
        var cancellation: PreviewLoadCancellation?
        var renderedNavigation: WKNavigation?
        var isRendered: Binding<Bool> = .constant(false)

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let renderedNavigation, navigation === renderedNavigation else { return }
            isRendered.wrappedValue = true
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard let renderedNavigation, navigation === renderedNavigation else { return }
            isRendered.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard let renderedNavigation, navigation === renderedNavigation else { return }
            isRendered.wrappedValue = false
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isRendered.wrappedValue = false
        }

        /// Allow the initial `loadHTMLString` and the rendered document,
        /// but route any link click to `NSWorkspace` only when the link
        /// uses one of the safe schemes. Anything else is cancelled.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            switch navigationAction.navigationType {
            case .linkActivated:
                if let url = navigationAction.request.url, isSafeLinkScheme(url) {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            case .other:
                // Initial document loads from `loadHTMLString` arrive
                // with `.other`. Allow them so the rendered HTML can
                // show up at all.
                let isInitialDocument = navigationAction.request.url?.absoluteString == "about:blank"
                decisionHandler(isInitialDocument ? .allow : .cancel)
            default:
                decisionHandler(.cancel)
            }
        }

        private func isSafeLinkScheme(_ url: URL) -> Bool {
            switch url.scheme?.lowercased() {
            case "http", "https", "mailto": return true
            default: return false
            }
        }
    }

}

#endif
