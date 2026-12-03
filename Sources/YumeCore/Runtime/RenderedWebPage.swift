import AppKit
import Foundation
import WebKit

@MainActor
final class RenderedWebPage: NSObject, WKNavigationDelegate {
    struct Selection: Decodable, Sendable {
        let contentSelector: String?
        let canvasSelector: String?
    }

    private let host: String
    private let selection: Selection
    private let webView: WKWebView
    private var response: HTTPURLResponse?
    private var completion: CheckedContinuation<(Data, HTTPURLResponse), Error>?

    init(host: String, selection: Selection) {
        self.host = host
        self.selection = selection
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 1400), configuration: configuration)
    }

    nonisolated static func allows(_ url: URL, host: String) -> Bool {
        url.scheme == "https" && url.host == host
            && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
    }

    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let timeout = Task {
            try await Task.sleep(for: .seconds(25))
            finish(.failure(URLError(.timedOut)))
        }
        defer { timeout.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            webView.navigationDelegate = self
            webView.load(request)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if action.targetFrame?.isMainFrame == true, action.request.url.map({ Self.allows($0, host: host) }) != true {
            decisionHandler(.cancel)
            finish(.failure(URLError(.unsupportedURL)))
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigation: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard navigation.isForMainFrame else {
            decisionHandler(.allow)
            return
        }
        guard let response = navigation.response as? HTTPURLResponse,
              response.url.map({ Self.allows($0, host: host) }) == true else {
            decisionHandler(.cancel)
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        self.response = response
        if (200..<300).contains(response.statusCode), navigation.canShowMIMEType {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            finish(.success((Data(), response)))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let response else {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        Task {
            do {
                let html = try await renderedHTML()
                finish(.success((Data(html.utf8), response)))
            } catch {
                finish(.failure(error))
            }
        }
    }

    private func renderedHTML() async throws -> String {
        let value = try await webView.callAsyncJavaScript(
            Self.documentScript,
            arguments: ["contentSelector": selection.contentSelector ?? "",
                        "canvasSelector": selection.canvasSelector ?? ""],
            contentWorld: .defaultClient
        )
        guard let document = value as? [String: Any], let html = document["html"] as? String else {
            throw URLError(.cannotParseResponse)
        }
        guard let canvas = document["canvas"] as? [String: Double],
              let markup = document["snapshotHTML"] as? String, let x = canvas["x"], let y = canvas["y"],
              let width = canvas["width"], let height = canvas["height"],
              let nativeWidth = canvas["nativeWidth"] else { return html }

        let rect = CGRect(x: x, y: y, width: width, height: height)
        if rect.maxY > webView.bounds.height {
            webView.setFrameSize(CGSize(width: webView.bounds.width, height: rect.maxY.rounded(.up)))
        }

        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: nativeWidth)
        let image = try await webView.takeSnapshot(configuration: configuration)
        var imageRect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &imageRect, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: cgImage).representation(
                using: .jpeg, properties: [.compressionFactor: 0.94]
              ) else {
            throw URLError(.cannotDecodeContentData)
        }
        return html + markup.replacingOccurrences(
            of: #"src="data:image/jpeg;base64,""#,
            with: #"src="data:image/jpeg;base64,\#(jpeg.base64EncodedString())""#
        )
    }

    private static let documentScript = #"""
    const fragments = contentSelector ? [...document.querySelectorAll(contentSelector)] : [];
    const html = fragments.length
        ? fragments.map(node => node.outerHTML).join("")
        : document.documentElement.outerHTML;
    const canvas = canvasSelector && [...document.querySelectorAll(canvasSelector)]
        .find(node => node instanceof HTMLCanvasElement && node.getBoundingClientRect().width > 0);
    if (!canvas) return { html };

    const { x, y, width, height } = canvas.getBoundingClientRect();
    const image = document.createElement("img");
    image.dataset.yumeCanvasParent = canvas.parentElement.id;
    image.src = "data:image/jpeg;base64,";
    return { html, canvas: { x, y, width, height, nativeWidth: canvas.width }, snapshotHTML: image.outerHTML };
    """#

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(URLError(.networkConnectionLost)))
    }

    private func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
        guard let completion else { return }
        self.completion = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        completion.resume(with: result)
    }
}
