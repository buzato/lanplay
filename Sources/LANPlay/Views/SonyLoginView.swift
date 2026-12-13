import SwiftUI
import WebKit

/// "Entrar na PSN" without copying anything: Sony's own sign-in page in a LANPlay sheet. When the
/// person has signed in, the page's session cookie (npsso) is read and both logins run from it:
/// the Remote Play account (internet play, the account ID for pairing) and the PlayStation app
/// (the game open, the library). The page keeps nothing: its cookies live only in this sheet.
struct SonyLoginSheet: View {
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Entrar na PSN").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
                Button("Cancelar") { dismiss() }
            }
            .padding(12)
            Divider()
            SonyLoginWeb { npsso, remote in Task { await finish(npsso, remote: remote) } }
        }
        .frame(width: 560, height: 760)
    }

    /// `remote`: the Remote Play page's redirect with its code (internet play), or nil when that
    /// step failed; then the npsso login is the fallback (pairing works, internet play may not).
    private func finish(_ npsso: String, remote: String?) async {
        guard !busy else { return }
        busy = true
        status = "Conectando…"
        var problems: [String] = []
        do {
            let tokens = if let remote { try await PSNAccount.login(fromRedirect: remote) }
                         else { try await PSNAccount.login(npsso: npsso) }
            psn.store(tokens)
            if store.accountIDBase64.isEmpty { store.accountIDBase64 = tokens.accountIDBase64 }
        } catch { problems.append(error.localizedDescription) }
        do {
            try await model.psnApp.connect(npsso: npsso)
            model.objectWillChange.send()
        } catch { problems.append(error.localizedDescription) }
        busy = false
        if problems.isEmpty { dismiss() } else { status = problems.joined(separator: " · ") }
    }
}

/// The page itself. Signed in when Sony redirects to the PlayStation app's own address or the npsso
/// cookie shows up; then, with the same session, the Remote Play app's authorize page, which
/// redirects to its own address with the code.
private struct SonyLoginWeb: NSViewRepresentable {
    let onSignedIn: (_ npsso: String, _ remoteRedirect: String?) -> Void

    // The PlayStation app's sign-in (the same client the presence login uses), forcing the login form.
    static let start = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize?access_type=offline"
        + "&client_id=09515159-7237-4370-9b40-3806e67c0891"
        + "&redirect_uri=com.scee.psxandroid.scecompcall%3A%2F%2Fredirect&response_type=code"
        + "&scope=psn%3Amobile.v2.core%20psn%3Aclientapp&service_entity=urn%3Aservice-entity%3Apsn"
        + "&smcid=psapp%3Asignin&prompt=login")!

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn: onSignedIn) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent() // a fresh, private sign-in every time
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: Self.start))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onSignedIn: (String, String?) -> Void
        private var npsso: String?
        private var done = false
        init(onSignedIn: @escaping (String, String?) -> Void) { self.onSignedIn = onSignedIn }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url?.absoluteString, url.hasPrefix(PSNAccount.redirect) {
                decisionHandler(.cancel)
                let code = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "code" })?.value
                if code == nil {
                    let error = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "error" })?.value ?? "sem código"
                    SessionLog.shared.write("Login PSN: o Remote Play não foi liberado (\(error))")
                } else {
                    SessionLog.shared.write("Login PSN: Remote Play liberado")
                }
                finish(code == nil ? nil : url)
                return
            }
            if action.request.url?.scheme == "com.scee.psxandroid.scecompcall" {
                decisionHandler(.cancel) // the sign-in is over; the cookie is what LANPlay keeps
                check(webView)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if npsso == nil { check(webView) } }

        /// The Remote Play page can stop on a form instead of redirecting (consent, an error):
        /// closing the sheet is then the only way out, so a failed load also ends the step.
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

        private func failed(_ error: Error) {
            guard npsso != nil, !done, (error as? URLError)?.code != .cancelled,
                  (error as NSError).code != 102 /* frame load interrupted: our own cancel */ else { return }
            SessionLog.shared.write("Login PSN: a página do Remote Play não abriu (\(error.localizedDescription))")
            finish(nil)
        }

        private func finish(_ remote: String?) {
            guard let npsso, !done else { return }
            done = true
            DispatchQueue.main.async { self.onSignedIn(npsso, remote) }
        }

        private func check(_ webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, self.npsso == nil,
                      let npsso = cookies.first(where: { $0.name == "npsso" && $0.domain.hasSuffix("sony.com") })?.value,
                      npsso.count >= 32 else { return }
                self.npsso = npsso
                SessionLog.shared.write("Login PSN: sessão da Sony recebida")
                DispatchQueue.main.async {
                    webView.load(URLRequest(url: PSNAccount.authorizeURL(prompt: false)))
                    // A page that neither redirects nor fails (a form waiting): go on with the npsso.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                        guard let self, !self.done else { return }
                        SessionLog.shared.write("Login PSN: a página do Remote Play não respondeu em 20 s")
                        self.finish(nil)
                    }
                }
            }
        }
    }
}
