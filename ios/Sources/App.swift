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
            Root().environment(hub).preferredColorScheme(.dark).tint(hub.tint).task { await IconStore.shared.restore() }
        }
        .onChange(of: phase, initial: true) { _, now in
            // iOS cuts connections in the background, so close them cleanly and reopen on return.
            switch now {
            case .active: hub.connect(); Tilt.shared.start()
            case .background: hub.disconnect(); Tilt.shared.stop()
            default: break
            }
        }
    }
}

enum Sheet: String, Identifiable {
    case apps, more, voice, keyboard, settings, message, youtube, photos, virgin
    var id: String { rawValue }
}

struct Root: View {
    @Environment(Hub.self) private var hub
    @State private var sheet: Sheet?
    @State private var page = Page.remote
    /// The TV whose settings were asked for by holding it.
    @State private var asked: TVLink?

    var body: some View {
        ZStack {
            Look.back.ignoresSafeArea()
            if hub.links.isEmpty {
                Setup()
            } else {
                GeometryReader { space in
                    let scale = min(space.size.width / Stage.size.width, space.size.height / Stage.size.height)
                    Stage(page: $page, sheet: $sheet) { asked = $0; sheet = .settings }
                        .scaleEffect(scale, anchor: .top)
                        .frame(width: space.size.width, height: space.size.height, alignment: .top)
                }
                // The bar may use some of the space around the home indicator.
                .padding(.bottom, -12)
                .onChange(of: hub.active.reduce(0) { $0 + ($1.sky?.missed ?? 0) }) { old, now in
                    if now > old { hub.say("The Sky box didn't answer") }
                }
                .onChange(of: hub.virgin.boxes.count + hub.links.reduce(0) { $0 + $1.inputs.count }) { hub.assignBox() }
            }
        }
        .overlay(alignment: .top) { note }
        .animation(.bouncy(duration: 0.4), value: hub.note)
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .apps: AppsSheet()
                case .more: MoreKeys(sheet: $sheet)
                case .voice: VoiceSheet()
                case .keyboard: KeyboardSheet()
                case .settings:
                    if let asked { OneTV(link: asked).onDisappear { self.asked = nil } } else { SettingsSheet() }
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
            page = Page.allCases.first { $0.name.lowercased() == screen } ?? .remote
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

    /// A short message that drops down from the top.
    @ViewBuilder
    private var note: some View {
        if !hub.note.isEmpty {
            Text(hub.note).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center).foregroundStyle(Look.mark)
                .padding(.horizontal, 20).padding(.vertical, 13)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 28).padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.8, anchor: .top))).allowsHitTesting(false)
        }
    }
}

/// Which TVs something goes to, for the sheets that cover the TVs themselves.
struct Chooser: View {
    @Environment(Hub.self) private var hub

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
                    .background(Capsule().fill(on ? hub.tint : .white.opacity(0.12)))
                }
                .buttonStyle(PressStyle(lens: 23, grow: 1.04))
                .accessibilityLabel(link.tv.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// The settings of one TV, reached by holding it.
private struct OneTV: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let link: TVLink
    var body: some View {
        NavigationStack {
            TVSettings(link: link).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(hub.tint).toggleStyle(SwitchToggleStyle(tint: hub.on))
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
                SetupPicture(names: found.map(\.name), looking: looking).frame(maxWidth: .infinity)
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
                        .padding(18).glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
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
                        .padding(15).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.10)))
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

/// A TV in the dark that lights up once one is found.
private struct SetupPicture: View {
    let names: [String]
    let looking: Bool

    var body: some View {
        let lit = !names.isEmpty, size = CGSize(width: 214, height: 123)
        ZStack {
            RoundedRectangle(cornerRadius: 30).fill(Glow.calm.color).frame(width: size.width + 30, height: size.height + 24).blur(radius: 40).opacity(lit ? 0.8 : 0.10)
            ZStack {
                Color.black
                ZStack {
                    LinearGradient(colors: [Glow.calm.lighter(0.2).color, Color(.displayP3, red: 0.10, green: 0.45, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(names.count > 1 ? "\(names.count) TVs" : names.first ?? "").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).padding(10)
                }
                .modifier(Tube(amount: lit ? 1 : 0)).animation(.easeOut(duration: 0.6), value: lit)
                if !lit && looking {
                    Capsule().fill(.white).frame(width: 90, height: 1.5).shadow(color: .white, radius: 5)
                        .phaseAnimator([0.12, 0.75]) { line, strength in line.opacity(strength) } animation: { _ in .easeInOut(duration: 0.8) }
                }
            }
            .frame(width: size.width, height: size.height).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.26), lineWidth: 0.8))
        }
        .frame(height: 190).accessibilityHidden(true)
    }
}
