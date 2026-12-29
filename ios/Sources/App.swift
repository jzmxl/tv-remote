import SwiftUI

@main
struct TVRemoteApp: App {
    @State private var hub = Hub()
    @Environment(\.scenePhase) private var phase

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
    case apps, more, voice, keyboard, settings
    var id: String { rawValue }
}

struct Root: View {
    @Environment(Hub.self) private var hub
    @State private var sheet: Sheet?
    @State private var touchpad = false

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
                }
            }
            .environment(hub).preferredColorScheme(.dark)
        }
        .task {
            // Lets the build open a screen and press keys by itself, once the TVs are connected.
            let start = UserDefaults.standard
            let screen = start.string(forKey: "testScreen"), keys = start.string(forKey: "testKeys")
            guard screen != nil || keys != nil else { return }
            for _ in 0..<120 where !hub.links.allSatisfy(\.isOn) || hub.apps.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
            }
            touchpad = screen == "touchpad"
            sheet = screen.flatMap(Sheet.init(rawValue:))
            for key in (keys ?? "").split(separator: ",") {
                hub.press(String(key))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private var remote: some View {
        VStack(spacing: 10) {
            chooser
            ForEach(hub.active.filter { $0.state == .pairing || $0.state == .refused }) { PairingNote(link: $0) }
            GeometryReader { space in
                if touchpad {
                    Touchpad()
                } else {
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
            bar
        }
        .padding(.top, 6)
    }

    private var chooser: some View {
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
            Button { sheet = .settings } label: {
                Symbol(name: "slider.horizontal.3", size: 18).frame(width: 46, height: 46).background(Circle().fill(Color(white: 0.20)))
            }
            .accessibilityLabel("App settings")
        }
        .padding(.horizontal, 16)
    }

    private var bar: some View {
        HStack(spacing: 6) {
            tab("Remote", "av.remote", on: !touchpad) { touchpad = false }
            tab("Touchpad", "hand.draw", on: touchpad) { touchpad = true }
            tab("Keyboard", "keyboard", on: false, dot: hub.active.contains(where: \.wantsText)) { sheet = .keyboard }
            tab("Apps", "square.grid.2x2", on: false) { sheet = .apps }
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
