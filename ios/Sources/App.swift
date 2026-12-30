import SwiftUI

@main
struct TVRemoteApp: App {
    @State private var hub: Hub
    @Environment(\.scenePhase) private var phase

    init() {
        // This also runs when iOS starts the app in the background for Siri or a widget.
        let hub = Hub.shared
        _hub = State(initialValue: hub)
        Remote.perform = { try await hub.perform($0) }
    }

    var body: some Scene {
        WindowGroup {
            Root().environment(hub).preferredColorScheme(.dark).tint(Look.tint)
        }
        .onChange(of: phase, initial: true) { _, now in
            // iOS cuts connections in the background, so close them cleanly and reopen on return.
            if now == .active { hub.connect() } else if now == .background { hub.disconnect() }
        }
    }
}

enum Sheet: String, Identifiable {
    case apps, more, voice, keyboard, settings, message, youtube, photos, virgin
    var id: String { rawValue }
}

enum Page { case remote, touchpad, quick }

struct Root: View {
    @Environment(Hub.self) private var hub
    @State private var sheet: Sheet?
    @State private var page = Page.remote

    var body: some View {
        ZStack {
            Look.back.ignoresSafeArea()
            RadialGradient(colors: [Look.glow, .clear], center: .init(x: 0.1, y: 0.45), startRadius: 10, endRadius: 420).ignoresSafeArea()
            if hub.links.isEmpty {
                Setup()
            } else {
                remote
            }
        }
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .apps: AppsSheet()
                case .more: MoreKeys()
                case .voice: VoiceSheet()
                case .keyboard: KeyboardSheet()
                case .settings: SettingsSheet()
                case .message: MessageSheet()
                case .youtube: YouTubeSheet()
                case .photos: PhotosSheet()
                case .virgin: NavigationStack { VirginSignIn() }
                }
            }
            .environment(hub).preferredColorScheme(.dark)
        }
        .task {
            // Lets the build open a screen and press keys by itself, once the TVs are connected.
            let start = UserDefaults.standard
            let screen = start.string(forKey: "testScreen"), keys = start.string(forKey: "testKeys")
            guard screen != nil || keys != nil || start.bool(forKey: "testCommands") else { return }
            for _ in 0..<120 where !hub.links.allSatisfy(\.isOn) || hub.apps.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
            }
            page = screen == "touchpad" ? .touchpad : screen == "quick" ? .quick : .remote
            sheet = screen.flatMap(Sheet.init(rawValue:))
            if start.bool(forKey: "testCommands") { await tryCommands() }
            for key in (keys ?? "").split(separator: ",") {
                hub.press(String(key))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Used by the build: the commands that Siri and the widgets send, and a photo.
    private func tryCommands() async {
        let all: [TVCommand] = [.volume(15, "bedroom"), .step(2, "Living Room"), .open(TVAppName(id: "netflix", title: "Netflix"), "Bedroom"),
                                .mute(nil), .scene("film night"), .turnOff("Bedroom")]
        for command in all { print("said:", (try? await hub.perform(command)) ?? "failed") }
        if UserDefaults.standard.string(forKey: "testVirgin") != nil, let first = hub.links.first {
            _ = await TVScene.wait(40) { !first.inputs.isEmpty }
            guard let input = first.inputs.last else { return print("no inputs") }
            hub.virgin.signIn(token: "first")
            _ = await TVScene.wait(40) { hub.virgin.state == .ready }
            first.tv.virgin = SavedBox(id: hub.virgin.boxes.first?.id ?? "", input: input.appID)
            first.show(input)
            _ = await TVScene.wait(30) { first.liveBox?.showing.isEmpty == false }
            ["5", "GUIDE", "ENTER"].forEach(first.press)
            _ = await first.tune("501")
            hub.toggle(hub.links[1])
        }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 450)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 450))
        }
        if let photo = await SharedMedia.photo(picture) { await hub.share(photo.item) }
        hub.sendMessage("All done")
    }

    private var remote: some View {
        VStack(spacing: 10) {
            if page != .quick { Chooser { sheet = .settings }.padding(.horizontal, 16) }
            ForEach(hub.active.filter { $0.state == .pairing || $0.state == .refused }) { PairingNote(link: $0) }
            GeometryReader { space in
                switch page {
                case .touchpad: Touchpad()
                case .quick: QuickView(sheet: $sheet)
                case .remote:
                    let scale = min(space.size.width / (Handset.size.width + 24), space.size.height / Handset.size.height)
                    Handset(sheet: $sheet)
                        .scaleEffect(scale)
                        .frame(width: space.size.width, height: space.size.height)
                }
            }
            .overlay(alignment: .top) {
                if !hub.note.isEmpty {
                    Text(hub.note).font(.system(size: 15, weight: .medium)).multilineTextAlignment(.center)
                        .foregroundStyle(Look.ink).padding(.horizontal, 18).padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 22).fill(Look.tint)).padding(.horizontal, 24)
                        .transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
                }
            }
            .animation(.snappy, value: hub.note)
            .onChange(of: hub.active.reduce(0) { $0 + ($1.sky?.missed ?? 0) }) { old, now in
                if now > old { hub.say("The Sky box didn't answer") }
            }
            .onChange(of: hub.virgin.boxes.count + hub.links.reduce(0) { $0 + $1.inputs.count }) { hub.assignBox() }
            bar
        }
        .padding(.top, 6)
    }

    private var bar: some View {
        HStack(spacing: 6) {
            tab("Remote", "av.remote", on: page == .remote) { page = .remote }
            tab("Touchpad", "hand.draw", on: page == .touchpad) { page = .touchpad }
            tab("Keyboard", "keyboard", on: false, dot: hub.active.contains(where: \.wantsText)) { sheet = .keyboard }
            tab("Apps", "square.grid.2x2", on: false) { sheet = .apps }
            tab("Quick", "bolt.fill", on: page == .quick) { page = .quick }
        }
        .padding(.horizontal, 12)
    }

    private func tab(_ name: String, _ symbol: String, on: Bool, dot: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button {
            hub.buzz(.light)
            action()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 23)
                    .overlay(alignment: .topTrailing) {
                        // The TV is waiting for text.
                        if dot { Circle().fill(Look.red).frame(width: 9, height: 9).offset(x: 6, y: -1) }
                    }
                Text(name).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(on ? Look.tint : Look.quiet).frame(maxWidth: .infinity).frame(height: 48).contentShape(Rectangle())
        }
    }
}

/// Which TVs the keys go to.
struct Chooser: View {
    @Environment(Hub.self) private var hub
    var settings: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(hub.links) { link in
                let on = hub.chosen.contains(link.id)
                Button {
                    hub.buzz(.light)
                    hub.toggle(link)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 17))
                        Text(link.tv.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(on ? Look.ink : Look.mark)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .padding(.horizontal, 6)
                    .background(Capsule().fill(on ? Look.tint : Color(white: 0.20)))
                }
                .accessibilityLabel(link.tv.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if let settings {
                Button(action: settings) {
                    Symbol(name: "slider.horizontal.3", size: 18).frame(width: 46, height: 46).background(Circle().fill(Color(white: 0.20)))
                }
                .accessibilityLabel("App settings")
            }
        }
    }
}

struct PairingNote: View {
    let link: TVLink
    var body: some View {
        HStack {
            Text(link.state == .pairing ? "Choose Accept on the \(link.tv.name) TV" : "\(link.tv.name) said no to this phone")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(Look.mark)
            Spacer()
            if link.state == .refused { Button("Ask again") { link.restart() }.font(.system(size: 15, weight: .semibold)) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.20))).padding(.horizontal, 16)
    }
}

/// Shown the first time, and from settings to add another TV.
struct Setup: View {
    @Environment(Hub.self) private var hub
    @State private var found: [FoundTV] = []
    @State private var looking = false
    @State private var address = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Add your TVs").font(.system(size: 32, weight: .bold))
                Text("Turn each TV on and keep this phone on the same Wi-Fi. When you add one, choose Accept on its screen.")
                    .font(.system(size: 17)).foregroundStyle(Look.quiet)
                ForEach(found) { tv in
                    let added = hub.links.contains { $0.tv.host == tv.host }
                    Button { hub.add(name: tv.name, host: tv.host, uuid: tv.uuid) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(tv.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Look.mark)
                                Text(tv.host).font(.system(size: 14)).foregroundStyle(Look.quiet)
                            }
                            Spacer()
                            Text(added ? "Added" : "Add").font(.system(size: 16, weight: .semibold))
                        }
                        .padding(18).background(RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.20)))
                    }
                    .disabled(added)
                }
                if looking {
                    HStack(spacing: 12) { ProgressView(); Text("Looking for TVs").foregroundStyle(Look.quiet) }
                } else {
                    if found.isEmpty {
                        Text("No TVs found. Check that Local Network is allowed for this app in iPhone Settings, or type the TV's address.")
                            .font(.system(size: 16)).foregroundStyle(Look.quiet)
                    }
                    Button("Search again") { Task { await look() } }.font(.system(size: 17, weight: .semibold))
                }
                HStack {
                    TextField("TV address, like 192.168.1.20", text: $address).keyboardType(.decimalPad)
                        .padding(14).background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.17)))
                    Button("Add") {
                        hub.add(name: "TV \(hub.links.count + 1)", host: address, uuid: nil)
                        address = ""
                    }
                    .font(.system(size: 17, weight: .semibold)).disabled(!HomeNetwork.isHome(address))
                }
            }
            .padding(24)
        }
        .task { await look() }
    }

    private func look() async {
        guard !looking else { return }
        looking = true
        found = await TVFinder.find()
        looking = false
        // A TV that moved to a new address is picked up again here.
        for tv in found where hub.links.contains(where: { $0.tv.uuid == tv.uuid && $0.tv.host != tv.host }) {
            hub.add(name: tv.name, host: tv.host, uuid: tv.uuid)
        }
    }
}
