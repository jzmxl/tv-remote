import Security
import SwiftUI
import WebKit

/// Keeps the Virgin sign-in in the iPhone's Keychain. Some sideloaded apps can't use the Keychain,
/// so it falls back to a protected file inside the app.
enum VirginStore {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "virgin", kSecAttrAccount: "session"]
    private static var file: URL { URL.applicationSupportDirectory.appendingPathComponent("virgin.json") }

    static let keychain = VirginAccount.Store(load: load, save: save)

    /// For the build's own test, which starts afresh each time.
    static func memory() -> VirginAccount.Store {
        var data: Data?
        return VirginAccount.Store(load: { data }, save: { data = $0 })
    }

    private static func load() -> Data? {
        var found: CFTypeRef?
        let ask = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        if SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data { return data }
        return try? Data(contentsOf: file)
    }

    private static func save(_ data: Data?) {
        guard let data else {
            SecItemDelete(query as CFDictionary)
            try? FileManager.default.removeItem(at: file)
            return
        }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            let new = query.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
            status = SecItemAdd(new as CFDictionary, nil)
        }
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: file)
        } else {
            SecItemDelete(query as CFDictionary)
            try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

struct VirginSignIn: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var sent = false
    @State private var desktop = false

    var body: some View {
        Group {
            if sent { progress } else {
                VStack(spacing: 0) {
                    Text("This is Virgin's own page. Tap Sign in and use your My Virgin Media details. The app doesn't read your password.")
                        .font(.system(size: 15)).foregroundStyle(Look.quiet).padding(.horizontal, 20).padding(.vertical, 12)
                    VirginPage(desktop: desktop) { token in
                        sent = true
                        hub.virgin.signIn(token: token)
                    }
                    .id(desktop)
                }
            }
        }
        .navigationTitle("Virgin TV").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !sent {
                ToolbarItem(placement: .primaryAction) {
                    Button(desktop ? "Phone page" : "Full page") { desktop.toggle() }
                }
            }
        }
        .tint(Look.tint)
        .onChange(of: hub.virgin.state) { _, now in
            guard sent, now == .ready else { return }
            hub.assignBox()
            hub.say(hub.virgin.boxes.isEmpty ? "Signed in, but there's no box on this account" : "Virgin box connected")
            dismiss()
        }
    }

    private var progress: some View {
        VStack(spacing: 16) {
            switch hub.virgin.state {
            case .signInAgain:
                Text("Virgin didn't accept that sign-in.").font(.system(size: 18, weight: .semibold))
                Button("Try again") { sent = false }
            case .failed(let problem):
                Text(problem).font(.system(size: 18, weight: .semibold))
                Text("Still trying").foregroundStyle(Look.quiet)
            default:
                ProgressView()
                Text("Finding your box").foregroundStyle(Look.quiet)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shows Virgin's page and watches for the token that it stores once someone has signed in.
struct VirginPage: UIViewRepresentable {
    /// The build's own test signs in to a pretend page.
    private static let address = UserDefaults.standard.string(forKey: "testVirgin").flatMap { URL(string: $0 + "/page") }
        ?? URL(string: "https://virgintvgo.virginmedia.com/")!

    let desktop: Bool
    let found: (String) -> Void

    func makeCoordinator() -> Watcher { Watcher(found) }

    func makeUIView(context: Context) -> WKWebView {
        let setup = WKWebViewConfiguration()
        // Nothing from this page stays on the phone afterwards. The page would otherwise renew the token itself, and use ours up.
        setup.websiteDataStore = .nonPersistent()
        setup.defaultWebpagePreferences.preferredContentMode = desktop ? .desktop : .mobile
        setup.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        let page = WKWebView(frame: .zero, configuration: setup)
        page.uiDelegate = context.coordinator
        page.isOpaque = false
        page.backgroundColor = .clear
        page.load(URLRequest(url: Self.address))
        context.coordinator.watch(page, at: Self.address.host())
        return page
    }

    func updateUIView(_ page: WKWebView, context: Context) {}
    static func dismantleUIView(_ page: WKWebView, coordinator: Watcher) { coordinator.stop() }

    @MainActor
    final class Watcher: NSObject, WKUIDelegate {
        private let found: (String) -> Void
        private var task: Task<Void, Never>?

        init(_ found: @escaping (String) -> Void) { self.found = found }

        func watch(_ page: WKWebView, at home: String?) {
            task = Task { [weak self, weak page] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(700))
                    guard let page else { return }
                    guard let host = page.url?.host(), host == home else { continue }
                    let stored = try? await page.evaluateJavaScript("localStorage.getItem('flutter._WEB_SECURE_STORAGE_refreshToken') || ''") as? String
                    guard let stored, let token = VirginAccount.token(from: stored) else { continue }
                    // Leave the page at once, without signing out, because signing out cancels the token.
                    page.stopLoading()
                    page.load(URLRequest(url: URL(string: "about:blank")!))
                    self?.found(token)
                    return
                }
            }
        }

        func stop() { task?.cancel() }

        /// Virgin's sign-in may open a new window, which has nowhere to go in an app.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil { webView.load(action.request) }
            return nil
        }
    }
}

struct VirginSection: View {
    @Environment(Hub.self) private var hub
    let link: TVLink
    /// The page is opened by the screen around this section. A list section can't open anything reliably itself.
    @Binding var signingIn: Bool

    var body: some View {
        Section {
            if hub.virgin.signedIn {
                LabeledContent("Virgin", value: status)
                Picker("Box", selection: Binding { link.tv.virgin?.id ?? "" } set: { new in
                    link.tv.virgin = new.isEmpty ? nil : SavedBox(id: new, input: link.tv.virgin?.input ?? link.virginInput?.appID, arrows: link.tv.virgin?.arrows ?? true)
                }) {
                    Text("None on this TV").tag("")
                    ForEach(hub.virgin.boxes) { Text($0.name).tag($0.id) }
                    if let saved = link.tv.virgin?.id, hub.virgin.box(saved) == nil { Text("Saved box").tag(saved) }
                }
                if let set = link.tv.virgin {
                    Picker("Plugged into", selection: Binding { set.input ?? "" } set: { link.tv.virgin?.input = $0.isEmpty ? nil : $0 }) {
                        Text("Choose").tag("")
                        ForEach(link.inputs) { Text($0.title).tag($0.appID) }
                        if let input = set.input, !link.inputs.contains(where: { $0.appID == input }) { Text("Saved input").tag(input) }
                    }
                    Toggle("Send arrows and OK to the box", isOn: Binding { set.arrows } set: { link.tv.virgin?.arrows = $0 })
                }
                Button("Sign out of Virgin", role: .destructive) { hub.virgin.signOut() }
            } else {
                Button("Sign in to Virgin") { signingIn = true }
            }
        } header: {
            Text("Virgin TV 360 box")
        } footer: {
            Text(hub.virgin.signedIn
                ? "While the TV shows the box, number, channel, guide, play and arrow keys go to it. They travel through Virgin's service, so the phone needs the internet."
                : hub.virgin.state == .signInAgain
                    ? "Virgin has ended the last sign-in. Sign in again to use the box."
                    : "A TV 360 box can only be reached through your Virgin account. You sign in on Virgin's own page, once.")
        }
    }

    private var status: String {
        switch hub.virgin.state {
        case .ready:
            guard let box = link.tv.virgin.flatMap({ hub.virgin.box($0.id) }) else { return "Connected" }
            return box.power == .standby ? "Box asleep" : box.power == .off ? "Box offline" : "Connected"
        case .failed(let problem): return problem
        default: return "Connecting"
        }
    }
}
