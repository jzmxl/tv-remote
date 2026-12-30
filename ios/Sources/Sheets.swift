import AVFoundation
import Speech
import SwiftUI

struct AppsSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let apps = hub.apps.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if search.isEmpty {
                        ForEach(hub.active.filter { !$0.inputs.isEmpty }) { link in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(hub.active.count > 1 ? link.tv.name : "Inputs").font(.system(size: 17, weight: .semibold))
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                                    ForEach(link.inputs) { input in self.input(input, on: link) }
                                }
                            }
                        }
                    }
                    if !apps.isEmpty && search.isEmpty { Text("Apps").font(.system(size: 17, weight: .semibold)).padding(.bottom, -10) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4), spacing: 18) {
                        ForEach(apps) { app in
                            Button {
                                hub.buzz()
                                hub.launch(app)
                                dismiss()
                            } label: {
                                VStack(spacing: 7) {
                                    AppTile(app: app, side: 70)
                                    Text(app.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Look.mark).multilineTextAlignment(.center).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                            }
                            .buttonStyle(SinkStyle())
                            .accessibilityLabel(app.title)
                        }
                    }
                    if apps.isEmpty {
                        Text(hub.apps.isEmpty ? "Turn a TV on to see its apps." : "No app with that name on the TV.").foregroundStyle(Look.quiet).frame(maxWidth: .infinity)
                    }
                }
                .padding(20)
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an app")
            .navigationTitle("Apps and inputs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(hub.accent)
        .presentationDetents([.fraction(0.72), .large])
    }

    private func input(_ input: TVInput, on link: TVLink) -> some View {
        let here = link.foreground == input.appID, on = here || input.connected, light = Glow.known(input.title).0
        return Button {
            hub.buzz()
            link.show(input)
            dismiss()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: Display.symbol(for: input.title)).font(.system(size: 22, weight: .semibold)).frame(height: 26)
                Text(input.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white.opacity(on ? 1 : 0.5)).padding(.horizontal, 6)
            .frame(maxWidth: .infinity).frame(height: 78)
            .background {
                let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                shape.fill(.white.opacity(0.09))
                shape.fill(LinearGradient(colors: [light.color.opacity(on ? 0.50 : 0.12), light.color.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(here ? AnyShapeStyle(.white.opacity(0.95)) : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom)), lineWidth: here ? 2 : 0.8)
            }
        }
        .buttonStyle(SinkStyle())
        .accessibilityLabel(input.title)
        .accessibilityAddTraits(here ? .isSelected : [])
    }
}

struct MoreKeys: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?
    private let colours: [(String, Color)] = [
        ("RED", Color(red: 1, green: 0.20, blue: 0.24)), ("GREEN", Color(red: 0.18, green: 0.80, blue: 0.38)),
        ("YELLOW", Color(red: 1, green: 0.80, blue: 0.14)), ("BLUE", Color(red: 0.16, green: 0.46, blue: 1)),
    ]
    private let media = [
        ("Rewind", "backward.fill", "REWIND"), ("Play", "play.fill", "PLAY"), ("Pause", "pause.fill", "PAUSE"),
        ("Stop", "stop.fill", "STOP"), ("Fast forward", "forward.fill", "FASTFORWARD"),
    ]
    private let others = [
        ("TV settings", "MENU"), ("Info", "INFO"), ("Exit", "EXIT"), ("Subtitles", "CC"), ("Audio description", "AD"), ("Audio track", "SAP"),
        ("Text", "TELETEXT"), ("Record", "RECORD"), ("Recent apps", "RECENT"), ("Picture size", "ASPECT_RATIO"),
    ]

    private let virgin = [("Virgin options", "VIRGINOPTIONS"), ("Live TV", "VIRGINTV"), ("Box power", "VIRGINPOWER")]
    private let sky = [("Sky options", "SKYOPTIONS"), ("Sky search", "SKYSEARCH"), ("Sky power", "SKYPOWER")]
    private var boxKeys: [(String, String)] {
        let brands = Set(hub.active.compactMap { $0.liveBox?.brand })
        return (brands.contains("Virgin") ? virgin : []) + (brands.contains("Sky") ? sky : [])
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                ForEach(colours, id: \.0) { name, colour in
                    Key(name: name.capitalized, sinks: true) { hub.press(name) } face: {
                        Capsule().fill(LinearGradient(colors: [colour, colour.mix(with: .black, by: 0.35)], startPoint: .top, endPoint: .bottom))
                            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                            .shadow(color: colour.opacity(0.45), radius: 10).frame(maxWidth: .infinity).frame(height: 44)
                    }
                }
            }
            HStack(spacing: 10) {
                ForEach(media, id: \.2) { name, symbol, key in
                    Key(name: name, sinks: true) { hub.press(key) } face: { Symbol(name: symbol, size: 19).modifier(SheetKey(height: 54)) }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(boxKeys + others, id: \.1) { name, key in
                    Key(name: name, sinks: true) { hub.press(key) } face: { word(name) }
                }
                Key(name: "Speak", instant: false, sinks: true) { sheet = .voice } face: { word("Speak") }
                Key(name: "Keyboard", instant: false, sinks: true) { sheet = .keyboard } face: { word("Keyboard") }
            }
        }
        .padding(20).padding(.top, 16)
        .presentationDetents([.height(446 + 64 * CGFloat(boxKeys.count / 3))])
        .presentationDragIndicator(.visible)
    }

    private func word(_ name: String) -> some View {
        Text(name).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center).foregroundStyle(Look.mark).padding(.horizontal, 4).modifier(SheetKey(height: 54))
    }
}

/// A key on a sheet, which is glass already.
struct SheetKey: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content.frame(maxWidth: .infinity).frame(height: height)
            .background(shape.fill(.white.opacity(0.10)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
    }
}

struct KeyboardSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(hub.active.contains(where: \.wantsText) ? "Typing on the TV" : "Select a text box on the TV first")
                .font(.system(size: 15)).foregroundStyle(Look.quiet)
            HStack {
                TextField("Type here", text: $text).focused($typing).autocorrectionDisabled().submitLabel(.go)
                    .font(.system(size: 19)).padding(14).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.10)))
                    .onSubmit {
                        hub.active.forEach { $0.enterText() }
                        dismiss()
                    }
                if !text.isEmpty { Button("Clear") { text = "" }.font(.system(size: 16, weight: .semibold)) }
            }
        }
        .padding(20)
        .onChange(of: text) { old, new in hub.active.forEach { $0.type(from: old, to: new) } }
        .onAppear { typing = true }
        .presentationDetents([.height(150)])
        .presentationDragIndicator(.visible)
    }
}

// MARK: Voice

/// Turns speech into text on the phone.
@MainActor
@Observable
final class Listener {
    private(set) var text = ""
    private(set) var problem = ""
    private(set) var listening = false
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var ask: SFSpeechAudioBufferRecognitionRequest?

    func start() async {
        guard await Self.allowed() else {
            problem = "Allow Microphone and Speech Recognition for this app in iPhone Settings"
            return
        }
        guard let recogniser = SFSpeechRecognizer(locale: Locale(identifier: "en-GB")), recogniser.isAvailable else {
            problem = "Speech isn't available right now"
            return
        }
        let ask = SFSpeechAudioBufferRecognitionRequest()
        ask.shouldReportPartialResults = true
        if recogniser.supportsOnDeviceRecognition { ask.requiresOnDeviceRecognition = true }
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            try Self.listen(engine, into: ask)
        } catch {
            problem = "The microphone couldn't start"
            return
        }
        self.ask = ask
        listening = true
        task = Self.recognise(ask, with: recogniser) { [weak self] words, finished in
            Task { @MainActor in
                if let words { self?.text = words }
                if finished { self?.stop() }
            }
        }
    }

    func stop() {
        guard listening else { return }
        listening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        ask?.endAudio()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // These hand iOS closures that it calls on its own threads, so they stay off the main actor.
    nonisolated private static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    nonisolated private static func listen(_ engine: AVAudioEngine, into ask: SFSpeechAudioBufferRecognitionRequest) throws {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in ask.append(buffer) }
        engine.prepare()
        try engine.start()
    }

    nonisolated private static func recognise(_ ask: SFSpeechAudioBufferRecognitionRequest, with recogniser: SFSpeechRecognizer,
                                              _ change: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recogniser.recognitionTask(with: ask) { result, error in
            change(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}

struct VoiceSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var listener = Listener()

    /// "Open Netflix", or just "Netflix".
    private var app: TVApp? {
        var said = listener.text.lowercased()
        for start in ["open ", "launch ", "go to ", "put on "] where said.hasPrefix(start) { said.removeFirst(start.count) }
        guard said.count > 2 else { return nil }
        return hub.apps.first { $0.title.lowercased() == said } ?? hub.apps.first { $0.title.lowercased().hasPrefix(said) }
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "mic.fill").font(.system(size: 34)).foregroundStyle(listener.listening ? Look.red : Look.quiet)
                .symbolEffect(.pulse, isActive: listener.listening)
            Text(!listener.problem.isEmpty ? listener.problem : listener.text.isEmpty ? "Say an app name, or what to type" : listener.text)
                .font(.system(size: 21, weight: .medium)).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 60)
            if !listener.text.isEmpty {
                if let app {
                    Button { finish { hub.launch(app) } } label: { Text("Open \(app.title)").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).foregroundStyle(Look.ink)
                }
                Button { finish { hub.active.forEach { $0.type(from: "", to: listener.text) } } } label: {
                    Text("Type it on the TV").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.large).tint(hub.accent)
        .padding(24)
        .task {
            hub.pauseVolumeButtons()
            await listener.start()
        }
        .onDisappear {
            listener.stop()
            hub.updateVolumeButtons()
        }
        .presentationDetents([.height(330)])
        .presentationDragIndicator(.visible)
    }

    private func finish(_ action: () -> Void) {
        hub.buzz()
        action()
        dismiss()
    }
}

// MARK: Settings

struct SettingsSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var hub = hub
        NavigationStack {
            Form {
                Section("TVs") {
                    ForEach(hub.links) { link in
                        NavigationLink(link.tv.name) { TVSettings(link: link) }
                    }
                    NavigationLink("Add a TV") { Setup() }
                }
                Section {
                    ForEach(hub.shortcuts.indices, id: \.self) { index in
                        Picker("Key \(index + 1)", selection: $hub.shortcuts[index]) {
                            ForEach(choices(for: index)) { Text($0.title).tag($0) }
                        }
                    }
                } header: {
                    Text("App keys on the remote")
                } footer: {
                    Text("Turn a TV on to see all of its apps here.")
                }
                Section {
                    Toggle("Vibrate on each press", isOn: $hub.haptics)
                    Toggle("iPhone volume buttons change the TV", isOn: $hub.volumeButtons)
                    Toggle("Reverse the scroll wheel", isOn: $hub.flipWheel)
                }
                Section("Siri") {
                    Text("Say \u{201C}Turn off Telly\u{201D}, \u{201C}Open Netflix on Telly\u{201D} or \u{201C}Start Bedtime on Telly\u{201D}. For your own words, such as \u{201C}goodnight\u{201D}, make a shortcut in the Shortcuts app.")
                        .foregroundStyle(Look.quiet)
                }
                Section("Turning a TV on") {
                    Text("On the TV, open Settings, then General, then External Devices, and switch on Turn on via Wi-Fi. The name can differ a little between TVs.")
                        .foregroundStyle(Look.quiet)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(hub.accent).toggleStyle(SwitchToggleStyle(tint: hub.strong))
    }

    /// Keeps the current choice in the list, even while its TV is off.
    private func choices(for index: Int) -> [TVApp] {
        let current = hub.shortcuts[index]
        return [current] + hub.apps.filter { $0 != current }
    }
}

struct TVSettings: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let link: TVLink
    @State private var host = ""
    @State private var removing = false
    @State private var signingIn = false

    var body: some View {
        @Bindable var link = link
        Form {
            Section("Name") { TextField("Name", text: $link.tv.name) }
            Section("Address") {
                TextField("Address", text: $host).keyboardType(.decimalPad)
                if host != link.tv.host {
                    Button("Use this address") {
                        link.tv.host = host
                        link.restart()
                    }
                    .disabled(!HomeNetwork.isHome(host))
                }
            }
            VirginSection(link: link, signingIn: $signingIn)
            SkySection(link: link)
            Section {
                Button("Pair again") {
                    link.tv.key = nil
                    link.restart()
                }
                Button("Remove TV", role: .destructive) { removing = true }
            }
        }
        .navigationTitle(link.tv.name)
        .onAppear { host = link.tv.host }
        .navigationDestination(isPresented: $signingIn) { VirginSignIn() }
        .confirmationDialog("Remove \(link.tv.name)?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                hub.remove(link)
                dismiss()
            }
        }
    }
}
