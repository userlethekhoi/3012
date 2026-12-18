import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Sandboxed SVG Renderer & Snapshotter (JS Disabled)

@MainActor
final class SVGWebViewSnapshotBox: ObservableObject {
    weak var webView: WKWebView?

    func capturePNG(completion: @escaping @MainActor (UIImage?) -> Void) {
        guard let webView else {
            completion(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(max(webView.bounds.width, 320)))
        webView.takeSnapshot(with: config) { image, _ in
            Task { @MainActor in
                completion(image)
            }
        }
    }
}

struct SandboxedSVGPreviewView: UIViewRepresentable {
    let svgMarkup: String
    let isDark: Bool
    let snapshotBox: SVGWebViewSnapshotBox

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        snapshotBox.webView = webView
        let html = Self.wrapSVG(svgMarkup, isDark: isDark)
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.navigationDelegate = context.coordinator
        snapshotBox.webView = webView
        let html = Self.wrapSVG(svgMarkup, isDark: isDark)
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let urlString = navigationAction.request.url?.absoluteString
            if navigationAction.navigationType == .other
                && (urlString == nil || urlString == "about:blank") {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }

    private static func wrapSVG(_ svg: String, isDark: Bool) -> String {
        let bgA = isDark ? "#1e293b" : "#f1f5f9"
        let bgB = isDark ? "#0f172a" : "#e2e8f0"
        let svgBase64 = Data(svg.utf8).base64EncodedString()
        return """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none';" />
          <style>
            html, body {
              margin: 0;
              padding: 12px;
              width: 100%;
              height: 100%;
              box-sizing: border-box;
              display: flex;
              align-items: center;
              justify-content: center;
              background-color: \(bgA);
              background-image: linear-gradient(45deg, \(bgB) 25%, transparent 25%),
                linear-gradient(-45deg, \(bgB) 25%, transparent 25%),
                linear-gradient(45deg, transparent 75%, \(bgB) 75%),
                linear-gradient(-45deg, transparent 75%, \(bgB) 75%);
              background-size: 20px 20px;
              background-position: 0 0, 0 10px, 10px -10px, -10px 0;
            }
            img {
              max-width: 100%;
              max-height: 100%;
              width: auto;
              height: auto;
              object-fit: contain;
            }
          </style>
        </head>
        <body><img src="data:image/svg+xml;base64,\(svgBase64)" alt="SVG Preview" /></body>
        </html>
        """
    }
}
