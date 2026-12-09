import SwiftUI
import UIKit
import WebKit

struct SafeHTMLWebView: UIViewRepresentable {
    let html: String
    let allowRemoteImages: Bool
    @Binding var contentHeight: CGFloat
    @Binding var hasBlockedImages: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(contentHeight: $contentHeight)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        config.defaultWebpagePreferences = prefs
        config.dataDetectorTypes = [.link, .phoneNumber]
        // No cookies or storage shared between messages (and nothing persisted for trackers).
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false

        context.coordinator.observeContentSize(of: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let signature = "\(allowRemoteImages)-\(html.hashValue)"
        guard context.coordinator.lastSignature != signature else { return }
        context.coordinator.lastSignature = signature

        let prepared = Self.prepareHTML(
            rawHTML: html,
            allowRemoteImages: allowRemoteImages
        )
        DispatchQueue.main.async {
            hasBlockedImages = prepared.blockedCount > 0
        }
        webView.loadHTMLString(prepared.document, baseURL: nil)
    }

    private static func prepareHTML(
        rawHTML: String,
        allowRemoteImages: Bool
    ) -> (document: String, blockedCount: Int) {
        var processed = rawHTML
        var blockedCount = 0

        if !allowRemoteImages {
            let fullRange = NSRange(processed.startIndex..<processed.endIndex, in: processed)
            // Any remote resource reference: src/srcset/background attributes or CSS url(...).
            if let detector = try? NSRegularExpression(pattern: Self.remoteResourcePattern) {
                blockedCount = detector.numberOfMatches(in: processed, range: fullRange)
            }
            // Strip <img src> so blocked images don't render as broken-image icons.
            let imgPattern = #"(?i)(<img\b[^>]*?\s)src\s*=\s*(["'])(https?:\/\/[^"']+)\2"#
            if let regex = try? NSRegularExpression(pattern: imgPattern) {
                processed = regex.stringByReplacingMatches(
                    in: processed,
                    range: fullRange,
                    withTemplate: "$1data-blocked-src=$2$3$2"
                )
            }
        }

        // The policy is what actually enforces blocking; the regex above only improves rendering.
        let csp = allowRemoteImages
            ? "default-src 'none'; img-src * data: cid: blob:; style-src * 'unsafe-inline'; font-src * data:; media-src *; form-action 'none'"
            : "default-src 'none'; img-src data: cid: blob:; style-src 'unsafe-inline'; font-src data:; form-action 'none'"

        let document = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0, user-scalable=yes">
        <meta name="color-scheme" content="light">
        <style>
          :root { color-scheme: light; }
          html, body {
            margin: 0;
            padding: 0;
            background: transparent;
            color: #111827;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 15px;
            line-height: 1.6;
            word-wrap: break-word;
            overflow-wrap: anywhere;
            box-sizing: border-box;
          }
          a { color: #4f46e5; }
          blockquote {
            border-left: 3px solid #6366f1;
            margin-left: 0;
            padding-left: 12px;
            color: #4b5563;
          }
          img {
            max-width: 100% !important;
            height: auto !important;
          }
          table {
            max-width: 100% !important;
            display: block;
            overflow-x: auto;
          }
          pre, code {
            white-space: pre-wrap;
            word-break: break-word;
          }
        </style>
        </head>
        <body>\(processed)</body>
        </html>
        """
        return (document, blockedCount)
    }

    private static let remoteResourcePattern =
        #"(?i)(?:\b(?:src|srcset|background)\s*=\s*["']?\s*https?://|url\(\s*["']?\s*https?://)"#

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var contentHeight: CGFloat
        var lastSignature: String = ""
        private var sizeObservation: NSKeyValueObservation?

        init(contentHeight: Binding<CGFloat>) {
            _contentHeight = contentHeight
        }

        func observeContentSize(of webView: WKWebView) {
            sizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] scrollView, _ in
                let height = scrollView.contentSize.height
                if height > 20 {
                    DispatchQueue.main.async {
                        self?.contentHeight = height
                    }
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" || scheme == "mailto" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
