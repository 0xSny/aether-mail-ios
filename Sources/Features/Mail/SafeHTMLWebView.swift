import SwiftUI
import UIKit
import WebKit

struct SafeHTMLWebView: UIViewRepresentable {
    let html: String
    let allowRemoteImages: Bool
    var forceLightPaper: Bool = false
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
        let signature = "\(allowRemoteImages)-\(forceLightPaper)-\(html.hashValue)"
        guard context.coordinator.lastSignature != signature else { return }
        context.coordinator.lastSignature = signature

        let prepared = Self.prepareHTML(
            rawHTML: html,
            allowRemoteImages: allowRemoteImages,
            forceLightPaper: forceLightPaper
        )
        DispatchQueue.main.async {
            hasBlockedImages = prepared.blockedCount > 0
        }
        webView.loadHTMLString(prepared.document, baseURL: nil)
    }

    private static func prepareHTML(
        rawHTML: String,
        allowRemoteImages: Bool,
        forceLightPaper: Bool
    ) -> (document: String, blockedCount: Int) {
        var processed = rawHTML
        var blockedCount = 0

        if !allowRemoteImages {
            let pattern = #"(?i)(<img\b[^>]*?\s)src\s*=\s*(["'])(https?:\/\/[^"']+)\2"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let nsRange = NSRange(processed.startIndex..<processed.endIndex, in: processed)
                blockedCount = regex.numberOfMatches(in: processed, range: nsRange)
                processed = regex.stringByReplacingMatches(
                    in: processed,
                    range: nsRange,
                    withTemplate: "$1data-blocked-src=$2$3$2"
                )
            }
        }

        let colorSchemeMeta = forceLightPaper ? "light" : "light dark"
        let paperCSS: String
        if forceLightPaper {
            paperCSS = """
            html, body {
              background: #ffffff;
              color: #111827;
              padding: 12px;
              border-radius: 12px;
            }
            a { color: #4f46e5; }
            blockquote {
              border-left: 3px solid #6366f1;
              margin-left: 0;
              padding-left: 12px;
              color: #4b5563;
            }
            """
        } else {
            paperCSS = """
            html, body {
              background: transparent;
              padding: 0;
            }
            @media (prefers-color-scheme: dark) {
              body { color: #e5e7eb; }
              a { color: #38bdf8; }
              blockquote {
                border-left: 3px solid #6366f1;
                margin-left: 0;
                padding-left: 12px;
                color: #9ca3af;
              }
            }
            @media (prefers-color-scheme: light) {
              body { color: #111827; }
              a { color: #4f46e5; }
              blockquote {
                border-left: 3px solid #6366f1;
                margin-left: 0;
                padding-left: 12px;
                color: #4b5563;
              }
            }
            """
        }

        let document = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0, user-scalable=yes">
        <meta name="color-scheme" content="\(colorSchemeMeta)">
        <style>
          :root { color-scheme: \(colorSchemeMeta); }
          html, body {
            margin: 0;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 15px;
            line-height: 1.6;
            word-wrap: break-word;
            overflow-wrap: anywhere;
            box-sizing: border-box;
          }
          \(paperCSS)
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
