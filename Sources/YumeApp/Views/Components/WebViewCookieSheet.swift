import AppKit
import SwiftUI
import WebKit
import YumeCore

struct WebViewCookieSheet: View {
    let title: String
    let url: URL
    let onComplete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var webViewRef: WKWebView?
    @State private var currentURLString: String = ""
    @State private var isLoading: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Verify site for \(title)"))
                        .font(.headline)
                    Text(currentURLString.isEmpty ? url.absoluteString : currentURLString)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    webViewRef?.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .help(L10n.text("Reload page"))

                Button(L10n.text("Cancel")) {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button(L10n.text("Done and reload")) {
                    syncCookiesAndFinish()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            NativeWebView(
                initialURL: url,
                webViewRef: $webViewRef,
                currentURLString: $currentURLString,
                isLoading: $isLoading
            )
        }
        .frame(width: 900, height: 640)
    }

    private func syncCookiesAndFinish() {
        guard let cookieStore = webViewRef?.configuration.websiteDataStore.httpCookieStore else {
            dismiss()
            onComplete()
            return
        }

        cookieStore.getAllCookies { cookies in
            let storage = HTTPCookieStorage.shared
            for cookie in cookies {
                storage.setCookie(cookie)
            }
            DispatchQueue.main.async {
                dismiss()
                onComplete()
            }
        }
    }
}

private struct NativeWebView: NSViewRepresentable {
    let initialURL: URL
    @Binding var webViewRef: WKWebView?
    @Binding var currentURLString: String
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        wv.navigationDelegate = context.coordinator
        DispatchQueue.main.async {
            self.webViewRef = wv
        }
        wv.load(URLRequest(url: initialURL))
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: NativeWebView

        init(parent: NativeWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
            parent.currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            parent.currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }
    }
}
