import SwiftUI
import WebKit

/// Sheet that embeds the real bandcamp.com login. We never see the password —
/// once the user logs in, we read the `identity` session cookie from the web view.
struct BandcampLoginSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var status = "Log in with your Bandcamp account."

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Bandcamp").font(.system(size: 15, weight: .bold))
                    Text(status).font(.system(size: 12)).foregroundStyle(p.muted)
                }
                Spacer()
                Button("Cancel") { state.showLogin = false }
                    .buttonStyle(.soft).foregroundStyle(p.muted)
            }
            .padding(Space.s4)

            Divider()

            BandcampWebView { identity in
                state.finishConnect(identity: identity)
            } onProgress: { s in
                status = s
            }
        }
        #if os(macOS)
        .frame(width: 900, height: 640)
        #endif
        .background(p.page)
    }
}

/// WKWebView wrapper that watches for the login session cookie. Backed by
/// `NSViewRepresentable` on macOS and `UIViewRepresentable` on iOS — the web-view
/// construction and cookie-watching Coordinator are shared.
struct BandcampWebView {
    let onIdentity: (String) -> Void
    let onProgress: (String) -> Void

    @MainActor
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Build the login web view. In-memory store: we only need to read the `identity`
    /// cookie once, so nothing is written to WebKit's on-disk cookie store and no
    /// unencrypted second copy of the session survives on disk after the sheet closes.
    @MainActor
    fileprivate func buildWebView(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.load(URLRequest(url: URL(string: "https://bandcamp.com/login")!))
        return web
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: BandcampWebView
        private var done = false

        init(_ parent: BandcampWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let path = webView.url?.path ?? ""
            let host = webView.url?.host ?? ""
            // Still on the login page → keep waiting.
            if path.hasPrefix("/login") {
                parent.onProgress("Log in with your Bandcamp account.")
                return
            }
            guard Self.isBandcamp(host) else { return }
            parent.onProgress("Finishing up…")
            checkCookies(webView)
        }

        /// bandcamp.com or a real subdomain — not "bandcamp.com.evil.net" (the old `contains` check).
        static func isBandcamp(_ host: String) -> Bool {
            let h = host.lowercased()
            return h == "bandcamp.com" || h.hasSuffix(".bandcamp.com")
        }

        /// Keep the login sheet on Bandcamp over HTTPS; other links open outside the app.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
            if url.scheme == "about" { decisionHandler(.allow); return }
            let host = url.host ?? ""
            // Bandcamp's login uses its own pages plus captcha/consent frames (subframes).
            if navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
            if url.scheme == "https", Self.isBandcamp(host) { decisionHandler(.allow); return }
            decisionHandler(.cancel)
        }

        private func checkCookies(_ webView: WKWebView) {
            guard !done else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                // Only Bandcamp's own cookie — any site the sheet wandered to could set an "identity".
                guard let identity = cookies.first(where: {
                          $0.name == "identity" && Self.isBandcamp($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
                      })?.value,
                      identity.count > 20 else { return }
                self.done = true
                DispatchQueue.main.async { self.parent.onIdentity(identity) }
            }
        }
    }
}

#if os(macOS)
extension BandcampWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { buildWebView(context.coordinator) }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
extension BandcampWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { buildWebView(context.coordinator) }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
