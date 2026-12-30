import SwiftUI

/// The Quick page: scenes, then a card for each TV.
struct QuickView: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?
    @State private var editing: TVScene?

    var body: some View {
        ScrollView {
            VStack(spacing: 11) {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(hub.scenes) { SceneTile(scene: $0) { editing = $0 }.frame(width: 148) }
                        Button { editing = TVScene(name: "", steps: []) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).frame(height: 26)
                                Text("New scene").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(Look.mark).frame(width: 88, height: 90)
                            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.26), style: .init(lineWidth: 1.4, dash: [5, 5])))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SinkStyle())
                    }
                    .padding(.horizontal, 18)
                }
                .scrollIndicators(.hidden).scrollClipDisabled().padding(.horizontal, -18)
                ForEach(hub.links) { TVCard(link: $0) }
                HStack(spacing: 12) {
                    sender("Message", "text.bubble.fill", .message)
                    sender("YouTube link", "play.rectangle.fill", .youtube)
                    sender("Photos", "photo.fill", .photos)
                }
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 26)
        }
        .scrollIndicators(.hidden)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 34)
            }
        }
        .frame(width: Stage.size.width, height: 604)
        .position(x: 220, y: 206 + 302)
        .sheet(item: $editing) { SceneEditor(scene: $0).environment(hub).preferredColorScheme(.dark) }
    }

    private func sender(_ name: String, _ symbol: String, _ which: Sheet) -> some View {
        Key(name: name, instant: false) { sheet = which } face: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).frame(height: 24)
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(Look.mark).frame(maxWidth: .infinity).frame(height: 70)
            .lit(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }
}

/// A scene, drawn as the TVs will look when it is done.
struct SceneTile: View {
    @Environment(Hub.self) private var hub
    let scene: TVScene
    let change: (TVScene) -> Void

    var body: some View {
        Key(name: scene.name, instant: false) { Task { await hub.run(scene) } } face: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 7) {
                    ForEach(scene.steps.filter { $0.power != .leave }.prefix(4)) { mini($0) }
                    Spacer(minLength: 0)
                    if hub.running == scene.id { ProgressView().tint(Look.mark) }
                }
                Spacer(minLength: 0)
                Text(scene.name).font(.system(size: 17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(Look.mark).padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 90)
            .lit(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .accessibilityHint(hub.summary(scene))
        .contextMenu {
            Text(hub.summary(scene))
            Button("Change", systemImage: "pencil") { change(scene) }
            Button("Delete", systemImage: "trash", role: .destructive) { hub.delete(scene) }
        }
    }

    private func mini(_ step: TVScene.Step) -> some View {
        let name = step.app?.title ?? step.input?.title ?? (step.channel == nil ? "" : step.sky == true ? "Sky" : "Virgin")
        let (main, second) = step.app.map { hub.light(for: .app($0)) } ?? Glow.known(name), shape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        // Several TVs share the width of one tile.
        let count = Double(min(scene.steps.filter { $0.power != .leave }.count, 4)), width = min(48, (114 - 7 * (count - 1)) / max(count, 1))
        return ZStack {
            Color.black
            if step.power == .on {
                LinearGradient(colors: [main.color, second.mixed(with: Glow(r: 0, g: 0, b: 0.05), 0.45).color], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let app = step.app { AppTile(app: app, side: 16) }
                else if let channel = step.channel, !channel.isEmpty { Text(channel).font(.system(size: 11, weight: .bold).width(.expanded)) }
                else if !name.isEmpty { Image(systemName: Display.symbol(for: name)).font(.system(size: 11, weight: .bold)) }
            } else {
                Image(systemName: "power").font(.system(size: 11, weight: .bold)).foregroundStyle(Look.red)
            }
        }
        .frame(width: width, height: width * 0.6).clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.7))
        .shadow(color: step.power == .on ? main.color.opacity(0.75) : .clear, radius: 9)
    }
}

struct TVCard: View {
    @Environment(Hub.self) private var hub
    let link: TVLink

    static let sounds = [("tv_speaker", "TV speakers"), ("external_arc", "Soundbar (HDMI)"), ("external_optical", "Optical"),
                         ("bt_soundbar", "Bluetooth"), ("headphone", "Headphones")]

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.tv.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Look.mark)
                    Text(state).font(.system(size: 14)).foregroundStyle(Look.quiet).lineLimit(1)
                }
                Spacer()
                Button {
                    hub.buzz()
                    if link.isOn { link.turnOff() } else { hub.wake(link) }
                } label: {
                    Image(systemName: "power").font(.system(size: 19, weight: .bold)).foregroundStyle(link.isOn ? Look.red : Look.mark)
                        .frame(width: 46, height: 46).background(Circle().fill(.white.opacity(0.10)))
                }
                .buttonStyle(PressStyle(lens: 23))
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
                .buttonStyle(PressStyle(lens: 18, grow: 1.05))
            }
            ForEach(hub.boxes(on: link)) { box in
                HStack(spacing: 10) {
                    Image(systemName: "play.tv.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Look.quiet)
                    Text(box.brand + " box").font(.system(size: 15, weight: .semibold)).foregroundStyle(Look.mark)
                    Text(box.state == .on ? "On" : box.state == .asleep ? "Asleep" : "Not answering").font(.system(size: 14)).foregroundStyle(Look.quiet)
                    Spacer()
                    Button { hub.buzz(); hub.toggle(box) } label: {
                        Image(systemName: "power").font(.system(size: 17, weight: .bold)).foregroundStyle(box.state == .on ? Look.red : Look.mark)
                            .frame(width: 46, height: 44).background(Capsule().fill(.white.opacity(0.10)))
                    }
                    .buttonStyle(PressStyle(lens: 22))
                    .accessibilityLabel(box.state == .on ? "Turn the \(box.brand) box off" : "Turn the \(box.brand) box on")
                }
            }
        }
        .padding(14)
        .lit(RoundedRectangle(cornerRadius: 32, style: .continuous), touch: false)
        .task(id: link.foreground) { if link.isOn { await link.readPicture() } }
    }

    private var state: String {
        if let showing = link.liveBox?.showing, !showing.isEmpty { return showing }
        return link.caption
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
        VStack(spacing: 2) {
            Text(name).font(.system(size: 12)).foregroundStyle(lit ? Look.ink.opacity(0.75) : Look.quiet)
            Text(value).font(.system(size: 15, weight: .semibold)).foregroundStyle(lit ? Look.ink : Look.mark).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity).frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(lit ? hub.accent : .white.opacity(0.10)))
        .contentShape(Rectangle())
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
                Color.white.opacity(0.10)
                let (main, second) = hub.tone(for: link.view)
                Rectangle().fill(LinearGradient(colors: [second.mixed(with: main, 0.5).color, main.lighter(0.12).color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: space.size.width * CGFloat(now) / 100).shadow(color: main.color.opacity(0.8), radius: 10).opacity(link.muted ? 0.3 : 0.9)
                HStack {
                    Text(link.muted ? "Muted" : "Volume")
                    Spacer()
                    Text("\(now)").monospacedDigit()
                }
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Look.mark).padding(.horizontal, 18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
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
        .frame(height: 46)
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
    private enum Opens: Hashable { case nothing, channel, skyChannel, app(TVApp), input(TVApp) }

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
        .tint(hub.tint).toggleStyle(SwitchToggleStyle(tint: hub.on))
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
                    if link.tv.virgin != nil { Text("A Virgin channel").tag(Opens.channel) }
                    if link.tv.sky != nil { Text("A Sky channel").tag(Opens.skyChannel) }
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
            if now.channel != nil { return now.sky == true ? .skyChannel : .channel }
            if let app = now.app { return .app(app) }
            if let input = now.input { return .input(input) }
            return .nothing
        } set: { choice in
            var new = step.wrappedValue
            (new.app, new.input, new.channel, new.sky) = (nil, nil, nil, nil)
            switch choice {
            case .nothing: break
            case .channel: new.channel = ""
            case .skyChannel: (new.channel, new.sky) = ("", true)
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
                .font(.system(size: 19)).padding(14).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.10)))
            Button(action: send) { Text("Show on the TV").font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(Look.ink)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .tint(hub.tint).padding(20).padding(.top, 12)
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
                    .font(.system(size: 17)).padding(14).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.10)))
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
        .tint(hub.tint).padding(20).padding(.top, 12)
        .presentationDetents([.height(270)]).presentationDragIndicator(.visible)
    }
}
