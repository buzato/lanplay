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
            SonyLoginWeb { npsso in Task { await finish(npsso) } }
        }
        .frame(width: 560, height: 760)
    }

    private func finish(_ npsso: String) async {
        guard !busy else { return }
        busy = true
        status = "Conectando…"
        var problems: [String] = []
        do {
            let tokens = try await PSNAccount.login(npsso: npsso)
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

/// The page itself. Done when Sony redirects to the PlayStation app's own address (after a
/// successful sign-in) or as soon as the npsso cookie shows up.
private struct SonyLoginWeb: NSViewRepresentable {
    let onSignedIn: (String) -> Void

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
        let onSignedIn: (String) -> Void
        private var done = false
        init(onSignedIn: @escaping (String) -> Void) { self.onSignedIn = onSignedIn }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.request.url?.scheme == "com.scee.psxandroid.scecompcall" {
                decisionHandler(.cancel) // the sign-in is over; the cookie is what LANPlay keeps
                check(webView)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { check(webView) }

        private func check(_ webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.done,
                      let npsso = cookies.first(where: { $0.name == "npsso" && $0.domain.hasSuffix("sony.com") })?.value,
                      npsso.count >= 32 else { return }
                self.done = true
                SessionLog.shared.write("Login PSN: sessão da Sony recebida")
                DispatchQueue.main.async { self.onSignedIn(npsso) }
            }
        }
    }
}
