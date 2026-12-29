import SwiftUI

/// The Quick tab: scenes, then a card for each TV.
struct QuickView: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?
    @State private var editing: TVScene?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(hub.scenes) { scene in sceneKey(scene) }
                    Button { editing = TVScene(name: "", steps: []) } label: {
                        Text("New scene").font(.system(size: 16, weight: .semibold)).foregroundStyle(Look.mark)
                            .frame(maxWidth: .infinity).frame(height: 76)
                            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(white: 0.38), lineWidth: 1.5))
                    }
                }
                ForEach(hub.links) { TVCard(link: $0) }
                HStack(spacing: 10) {
                    sender("Message", .message)
                    sender("YouTube link", .youtube)
                    sender("Photos", .photos)
                }
                Text("Hold a scene to change or delete it.").font(.system(size: 14)).foregroundStyle(Look.quiet)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .sheet(item: $editing) { SceneEditor(scene: $0).environment(hub).preferredColorScheme(.dark) }
    }

    private func sceneKey(_ scene: TVScene) -> some View {
        Button {
            hub.buzz()
            Task { await hub.run(scene) }
        } label: {
            VStack(spacing: 3) {
                if hub.running == scene.id { ProgressView().tint(Look.mark) }
                Text(scene.name).font(.system(size: 16, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.center)
            }
            .foregroundStyle(Look.mark).padding(.horizontal, 8)
            .frame(maxWidth: .infinity).frame(height: 76)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.25, green: 0.23, blue: 0.44)))
        }
        .accessibilityHint(hub.summary(scene))
        .contextMenu {
            Text(hub.summary(scene))
            Button("Change", systemImage: "pencil") { editing = scene }
            Button("Delete", systemImage: "trash", role: .destructive) { hub.delete(scene) }
        }
    }

    private func sender(_ name: String, _ which: Sheet) -> some View {
        Button { sheet = which } label: {
            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Look.mark).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).frame(height: 56).background(RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.20)))
        }
    }
}

struct TVCard: View {
    @Environment(Hub.self) private var hub
    let link: TVLink

    static let sounds = [("tv_speaker", "TV speakers"), ("external_arc", "Soundbar (HDMI)"), ("external_optical", "Optical"),
                         ("bt_soundbar", "Bluetooth"), ("headphone", "Headphones")]

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(link.tv.name).font(.system(size: 20, weight: .bold)).foregroundStyle(Look.mark)
                    Text(state).font(.system(size: 15)).foregroundStyle(Look.quiet)
                }
                Spacer()
                Button {
                    hub.buzz()
                    if link.isOn { link.turnOff() } else { hub.wake(link) }
                } label: {
                    Image(systemName: "power").font(.system(size: 21, weight: .bold)).foregroundStyle(link.isOn ? Look.red : Look.mark)
                        .frame(width: 50, height: 50).background(Circle().fill(Color(white: 0.24)))
                }
                .accessibilityLabel(link.isOn ? "Turn \(link.tv.name) off" : "Turn \(link.tv.name) on")
            }
            if link.isOn {
                VolumeBar(link: link)
                HStack(spacing: 8) {
                    Menu {
                        ForEach(Self.sounds, id: \.0) { id, name in
                            Button { change("sound", to: name) { await link.setSound(id) } } label: { tick(name, link.soundOutput == id) }
                        }
                    } label: { tile("Sound", soundName) }
                    if !link.pictureMode.isEmpty && !link.pictureLocked {
                        Menu {
                            ForEach(Pictures.choices(near: link.pictureMode), id: \.0) { id, name in
                                Button { change("picture", to: name) { await link.setPicture(id) } } label: { tick(name, link.pictureMode == id) }
                            }
                        } label: { tile("Picture", Pictures.name(link.pictureMode)) }
                    }
                    Button { change("screen", to: link.screenOff ? "on" : "off") { await link.setScreen(off: !link.screenOff) } } label: {
                        tile("Screen", link.screenOff ? "Off" : "On", lit: link.screenOff)
                    }
                    .accessibilityHint("Turns only the picture off. The sound stays on.")
                }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 30).fill(Color(white: 0.165)))
        .task(id: link.foreground) { if link.isOn { await link.readPicture() } }
    }

    private var state: String {
        if let channel = link.liveBox?.channel, !channel.isEmpty { return "Channel \(channel)" }
        switch link.state {
        case .on: return link.showing.isEmpty ? "On" : link.showing
        case .connecting: return "Connecting"
        case .pairing: return "Choose Accept on the TV"
        case .refused: return "Not allowed yet"
        case .off, .standby: return Date() < link.wakingUntil ? "Waking" : "Off"
        }
    }

    private var soundName: String {
        Self.sounds.first { $0.0 == link.soundOutput }?.1 ?? (link.soundOutput.isEmpty ? "Choose" : "Other")
    }

    private func change(_ what: String, to name: String, _ action: @escaping () async -> Bool) {
        hub.buzz()
        Task { if await !action() { hub.say("\(link.tv.name) won't change its \(what) from the app") } }
    }

    @ViewBuilder
    private func tick(_ name: String, _ on: Bool) -> some View {
        if on { Label(name, systemImage: "checkmark") } else { Text(name) }
    }

    private func tile(_ name: String, _ value: String, lit: Bool = false) -> some View {
        VStack(spacing: 3) {
            Text(name).font(.system(size: 13)).foregroundStyle(lit ? Look.ink : Look.quiet)
            Text(value).font(.system(size: 15, weight: .semibold)).foregroundStyle(lit ? Look.ink : Look.mark).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity).frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 18).fill(lit ? Look.tint : Color(white: 0.24)))
    }
}

/// LG keeps separate picture modes for ordinary, HDR and Dolby Vision video, so only offer the ones that fit now.
enum Pictures {
    private static let sets: [(String, [(String, String)])] = [
        ("dolbyHdr", [("dolbyHdrCinema", "Cinema"), ("dolbyHdrCinemaBright", "Cinema Home"), ("dolbyHdrStandard", "Standard"),
                      ("dolbyHdrGame", "Game"), ("dolbyHdrVivid", "Vivid")]),
        ("hdr", [("hdrCinema", "Cinema"), ("hdrCinemaBright", "Cinema Home"), ("hdrFilmMaker", "Filmmaker"), ("hdrStandard", "Standard"),
                 ("hdrGame", "Game"), ("hdrVivid", "Vivid")]),
        ("", [("cinema", "Cinema"), ("filmMaker", "Filmmaker"), ("normal", "Standard"), ("game", "Game"), ("sports", "Sports"),
              ("vivid", "Vivid"), ("eco", "Eco"), ("expert1", "Expert (bright)"), ("expert2", "Expert (dark)")]),
    ]

    static func choices(near mode: String) -> [(String, String)] { sets.first { mode.hasPrefix($0.0) }?.1 ?? [] }
    static func name(_ mode: String) -> String { sets.flatMap(\.1).first { $0.0 == mode }?.1 ?? "Other" }
}

/// Slides from where the volume is now, so a stray touch can't make a TV suddenly loud.
struct VolumeBar: View {
    @Environment(Hub.self) private var hub
    let link: TVLink
    @State private var start: Int?
    @State private var level: Int?
    @State private var sent = Date.distantPast

    private var now: Int { level ?? link.volume ?? 0 }

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Color(white: 0.24)
                Rectangle().fill(Color(red: 0.42, green: 0.39, blue: 0.75)).frame(width: space.size.width * CGFloat(now) / 100)
                HStack {
                    Text(link.muted ? "Muted" : "Volume")
                    Spacer()
                    Text("\(now)").monospacedDigit()
                }
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Look.mark).padding(.horizontal, 18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { drag in
                        let from = start ?? now
                        start = from
                        let next = min(max(from + Int(drag.translation.width / space.size.width * 70), 0), 100)
                        guard next != level else { return }
                        level = next
                        if Date().timeIntervalSince(sent) > 0.12 {
                            sent = Date()
                            link.setVolume(next)
                        }
                    }
                    .onEnded { _ in
                        if let level { link.setVolume(level) }
                        start = nil
                        level = nil
                        hub.buzz(.light)
                    }
            )
        }
        .frame(height: 54)
        .accessibilityElement()
        .accessibilityLabel("\(link.tv.name) volume")
        .accessibilityValue("\(now)")
        .accessibilityAdjustableAction { link.setVolume(min(max(now + ($0 == .increment ? 2 : -2), 0), 100)) }
    }
}

// MARK: Scene editor

struct SceneEditor: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State var scene: TVScene

    /// What a TV should open. Only one of these can be chosen.
    private enum Opens: Hashable { case nothing, channel, app(TVApp), input(TVApp) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Film night", text: $scene.name) }
                ForEach(hub.links) { link in
                    if let index = scene.steps.firstIndex(where: { $0.id == link.id }) { section(link, $scene.steps[index]) }
                }
            }
            .navigationTitle("Scene").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        scene.name = scene.name.trimmingCharacters(in: .whitespaces)
                        hub.save(scene)
                        dismiss()
                    }
                    .disabled(scene.name.trimmingCharacters(in: .whitespaces).isEmpty || scene.steps.allSatisfy { $0.power == .leave })
                }
            }
        }
        .tint(Look.tint)
        .onAppear {
            for link in hub.links where !scene.steps.contains(where: { $0.id == link.id }) { scene.steps.append(.init(id: link.id)) }
        }
    }

    @ViewBuilder
    private func section(_ link: TVLink, _ step: Binding<TVScene.Step>) -> some View {
        Section(link.tv.name) {
            Picker("Power", selection: step.power) {
                Text("Leave alone").tag(TVScene.Step.Power.leave)
                Text("On").tag(TVScene.Step.Power.on)
                Text("Off").tag(TVScene.Step.Power.off)
            }
            if step.wrappedValue.power == .on {
                Picker("Open", selection: opens(step)) {
                    Text("Nothing").tag(Opens.nothing)
                    if link.tv.box != nil { Text("A Virgin channel").tag(Opens.channel) }
                    ForEach(inputs(link, step.wrappedValue)) { Text($0.title).tag(Opens.input($0)) }
                    ForEach(apps(link, step.wrappedValue)) { Text($0.title).tag(Opens.app($0)) }
                }
                if step.wrappedValue.channel != nil {
                    TextField("Channel number", text: Binding { step.wrappedValue.channel ?? "" } set: { step.wrappedValue.channel = $0.filter(\.isNumber) })
                        .keyboardType(.numberPad)
                }
                Toggle("Set the volume", isOn: Binding { step.wrappedValue.volume != nil } set: { step.wrappedValue.volume = $0 ? link.volume ?? 15 : nil })
                if let volume = step.wrappedValue.volume {
                    Stepper("Volume \(volume)", value: Binding { volume } set: { step.wrappedValue.volume = $0 }, in: 0...100)
                }
            }
        }
    }

    // The saved choice stays in the list while its TV is off.
    private func apps(_ link: TVLink, _ step: TVScene.Step) -> [TVApp] {
        let list = link.apps.isEmpty ? hub.knownApps : link.apps
        guard let saved = step.app, !list.contains(saved) else { return list }
        return [saved] + list
    }

    private func inputs(_ link: TVLink, _ step: TVScene.Step) -> [TVApp] {
        let list = link.inputs.map { TVApp(id: $0.id, title: $0.title) }
        guard let saved = step.input, !list.contains(saved) else { return list }
        return [saved] + list
    }

    private func opens(_ step: Binding<TVScene.Step>) -> Binding<Opens> {
        Binding {
            let now = step.wrappedValue
            if now.channel != nil { return .channel }
            if let app = now.app { return .app(app) }
            if let input = now.input { return .input(input) }
            return .nothing
        } set: { choice in
            var new = step.wrappedValue
            (new.app, new.input, new.channel) = (nil, nil, nil)
            switch choice {
            case .nothing: break
            case .channel: new.channel = ""
            case .app(let app): new.app = app
            case .input(let input): new.input = input
            }
            step.wrappedValue = new
        }
    }
}

// MARK: Message and YouTube

struct MessageSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 16) {
            Chooser()
            TextField("Dinner's ready", text: $text).focused($typing).submitLabel(.send).onSubmit(send)
                .font(.system(size: 19)).padding(14).background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.20)))
            Button(action: send) { Text("Show on the TV").font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(Look.ink)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .tint(Look.tint).padding(20).padding(.top, 12)
        .onAppear { typing = true }
        .presentationDetents([.height(230)]).presentationDragIndicator(.visible)
    }

    private func send() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        hub.buzz()
        hub.sendMessage(text)
        dismiss()
    }
}

struct YouTubeSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(spacing: 16) {
            Chooser()
            HStack {
                TextField("YouTube link", text: $text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(size: 17)).padding(14).background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.20)))
                PasteButton(payloadType: String.self) { found in
                    Task { @MainActor in text = found.first ?? "" }
                }
                .labelStyle(.titleOnly)
            }
            if !text.isEmpty && TVScene.youTubeVideo(in: text) == nil {
                Text("That isn't a link to a YouTube video").font(.system(size: 15)).foregroundStyle(Look.quiet)
            }
            Button {
                guard let video = TVScene.youTubeVideo(in: text) else { return }
                hub.buzz()
                hub.openYouTube(video)
                dismiss()
            } label: { Text("Play on the TV").font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(Look.ink)
                .disabled(TVScene.youTubeVideo(in: text) == nil)
        }
        .tint(Look.tint).padding(20).padding(.top, 12)
        .presentationDetents([.height(270)]).presentationDragIndicator(.visible)
    }
}

// MARK: Virgin box settings

struct BoxSection: View {
    @Environment(Hub.self) private var hub
    let link: TVLink
    @State private var looking = false
    @State private var found: [String]?
    @State private var host = ""

    var body: some View {
        Section {
            if let box = link.tv.box {
                LabeledContent("Box", value: link.box?.connected == true ? "Connected" : "Not answering")
                Picker("Plugged into", selection: Binding { box.input ?? "" } set: { new in
                    var changed = box
                    changed.input = new.isEmpty ? nil : new
                    link.tv.box = changed
                }) {
                    Text("Choose").tag("")
                    ForEach(link.inputs) { Text($0.title).tag($0.appID) }
                    if let input = box.input, !link.inputs.contains(where: { $0.appID == input }) { Text("Saved input").tag(input) }
                }
                Toggle("Send arrows and OK to the box", isOn: Binding { box.arrows } set: { new in
                    var changed = box
                    changed.arrows = new
                    link.tv.box = changed
                })
                Button("Remove box", role: .destructive) { link.setBox(nil) }
            } else {
                if looking {
                    HStack(spacing: 12) { ProgressView(); Text("Looking for the box").foregroundStyle(Look.quiet) }
                } else {
                    Button("Find my Virgin box") { Task { await look() } }
                }
                ForEach(found ?? [], id: \.self) { address in
                    Button("Use the box at \(address)") { link.setBox(SavedBox(host: address)) }
                }
                HStack {
                    TextField("Or type its address", text: $host).keyboardType(.decimalPad)
                    Button("Use") { link.setBox(SavedBox(host: host)) }.disabled(!HomeNetwork.isHome(host))
                }
            }
        } header: {
            Text("Virgin box")
        } footer: {
            Text(found?.isEmpty == true
                ? "No box found. Turn on Network Remote Control in the box's network settings, then try again."
                : "While the TV shows the box, number, channel, guide and play keys go straight to it. First turn on Network Remote Control in the box's network settings.")
        }
    }

    private func look() async {
        looking = true
        found = await TVFinder.boxes()
        looking = false
        if let only = found?.first, found?.count == 1 { link.setBox(SavedBox(host: only)) }
    }
}
