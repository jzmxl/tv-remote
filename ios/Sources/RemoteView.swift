import SwiftUI

enum Look {
    static let back = Color(red: 0.106, green: 0.106, blue: 0.122)
    static let glow = Color(red: 0.20, green: 0.185, blue: 0.36)
    static let tint = Color(red: 0.74, green: 0.72, blue: 0.96)
    static let ink = Color(red: 0.11, green: 0.10, blue: 0.20)
    static let red = Color(red: 0.93, green: 0.35, blue: 0.37)
    static let mark = Color(white: 0.93)
    static let quiet = Color(white: 0.70)
    static let key = LinearGradient(colors: [Color(white: 0.25), Color(white: 0.165)], startPoint: .top, endPoint: .bottom)
    static let body = LinearGradient(
        stops: [.init(color: Color(white: 0.31), location: 0), .init(color: Color(white: 0.20), location: 0.12), .init(color: Color(white: 0.15), location: 1)],
        startPoint: .top, endPoint: .bottom)
}

// MARK: Keys

/// A key that acts the moment it is touched, and can repeat while held.
struct Key<Face: View>: View {
    @Environment(Hub.self) private var hub
    let name: String
    var instant = true
    var repeats = false
    let action: () -> Void
    @ViewBuilder let face: Face
    @State private var holding: Task<Void, Never>?
    @State private var done = false

    var body: some View {
        Button {
            if done { done = false } else { fire() }
        } label: {
            face
        }
        .buttonStyle(PressStyle { down in if instant { down ? begin() : end() } })
        .accessibilityLabel(name)
    }

    private func fire() {
        hub.buzz()
        action()
    }

    private func begin() {
        done = true
        fire()
        guard repeats else { return }
        holding = Task {
            try? await Task.sleep(for: .milliseconds(420))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(130))
            }
        }
    }

    private func end() {
        holding?.cancel()
        holding = nil
        // The button's own action comes with this release. If the finger slid off, it never does.
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            done = false
        }
    }
}

struct PressStyle: ButtonStyle {
    var changed: (Bool) -> Void = { _ in }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .brightness(configuration.isPressed ? 0.18 : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in changed(down) }
    }
}

/// The raised plastic look behind a key.
struct Raised<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        shape.fill(Look.key)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 3, y: 2)
    }
}

struct Symbol: View {
    let name: String
    var size: CGFloat = 21
    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(Look.mark)
    }
}

// MARK: The handset

struct Handset: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?

    static let size = CGSize(width: 344, height: 772)

    var body: some View {
        VStack(spacing: 10) {
            top
            VStack(spacing: 7) {
                numbers(["1", "2", "3"])
                numbers(["4", "5", "6"])
                numbers(["7", "8", "9"])
                lastRow
            }
            rockers
            ring
            HStack(spacing: 12) {
                shortcut(0)
                Key(name: "Inputs", instant: false) { sheet = .apps } face: {
                    Symbol(name: "rectangle.portrait.and.arrow.right").frame(width: 60, height: 46).background(Raised(shape: Capsule()))
                }
                shortcut(1)
            }
            HStack(spacing: 12) {
                shortcut(2)
                Key(name: "Play or pause") { playPause() } face: {
                    Symbol(name: "playpause.fill", size: 18).frame(width: 60, height: 46).background(Raised(shape: Capsule()))
                }
                shortcut(3)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background {
            let shape = UnevenRoundedRectangle(topLeadingRadius: 96, bottomLeadingRadius: 48, bottomTrailingRadius: 48, topTrailingRadius: 96)
            shape.fill(Look.body)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
        }
    }

    private var top: some View {
        HStack {
            Key(name: "Power", instant: false) { hub.power() } face: {
                Image(systemName: "power").font(.system(size: 32, weight: .bold)).foregroundStyle(Look.red).frame(width: 58, height: 54)
            }
            Spacer(minLength: 4)
            VStack(spacing: 2) {
                Text(hub.status).font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.mark)
                Text(volume).font(.system(size: 13)).foregroundStyle(Look.quiet)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            Key(name: "Turn all TVs off", instant: false) { hub.allOff() } face: {
                VStack(spacing: 1) {
                    Image(systemName: "power").font(.system(size: 17, weight: .bold))
                    Text("All off").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Look.mark).frame(width: 54, height: 54).background(Raised(shape: Circle()))
            }
        }
        .padding(.horizontal, 14)
    }

    private var volume: String {
        let on = hub.active.filter(\.isOn)
        if hub.muted { return "Muted" }
        let levels = on.compactMap(\.volume)
        return levels.isEmpty ? " " : "Volume " + levels.map(String.init).joined(separator: " and ")
    }

    private func numbers(_ row: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(row, id: \.self) { digit in
                Key(name: digit) { hub.press(digit) } face: {
                    Text(digit).font(.system(size: 24, weight: .semibold)).foregroundStyle(Look.mark).frame(maxWidth: .infinity).frame(height: 41)
                }
            }
        }
        .background(Raised(shape: Capsule()))
    }

    private var lastRow: some View {
        HStack(spacing: 0) {
            let onBox = hub.active.contains { $0.liveBox != nil }
            Key(name: onBox ? "Virgin home" : "Channel list") { hub.press("LIST") } face: {
                HStack(spacing: 4) {
                    Image(systemName: onBox ? "house.fill" : "list.bullet").font(.system(size: 14, weight: .bold))
                    Text(onBox ? "Virgin" : "List").font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(Look.mark).frame(maxWidth: .infinity).frame(height: 41)
            }
            Key(name: "0") { hub.press("0") } face: {
                Text("0").font(.system(size: 24, weight: .semibold)).foregroundStyle(Look.mark).frame(maxWidth: .infinity).frame(height: 41)
            }
            Key(name: "More keys", instant: false) { sheet = .more } face: {
                Symbol(name: "ellipsis").frame(maxWidth: .infinity).frame(height: 41)
            }
        }
        .background(Raised(shape: Capsule()))
    }

    private var rockers: some View {
        HStack(spacing: 14) {
            rocker("Volume", up: "plus", down: "minus", middle: "speaker.wave.2.fill", "VOLUMEUP", "VOLUMEDOWN")
            VStack(spacing: 10) {
                Key(name: hub.muted ? "Unmute" : "Mute") { hub.mute() } face: {
                    Image(systemName: "speaker.slash.fill").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(hub.muted ? Look.red : Look.mark).frame(width: 58, height: 58).background(Raised(shape: Circle()))
                }
                Key(name: "Speak", instant: false) { sheet = .voice } face: {
                    Symbol(name: "mic", size: 23).frame(width: 58, height: 66).background(Raised(shape: Capsule()))
                }
            }
            .frame(maxWidth: .infinity)
            rocker("Channel", up: "chevron.up", down: "chevron.down", middle: "tv", "CHANNELUP", "CHANNELDOWN")
        }
    }

    private func rocker(_ name: String, up: String, down: String, middle: String, _ upKey: String, _ downKey: String) -> some View {
        VStack(spacing: 0) {
            Key(name: name + " up", repeats: true) { hub.press(upKey) } face: {
                Symbol(name: up, size: 24).frame(width: 92, height: 52)
            }
            Image(systemName: middle).font(.system(size: 16, weight: .medium)).foregroundStyle(Look.quiet).frame(height: 30).accessibilityHidden(true)
            Key(name: name + " down", repeats: true) { hub.press(downKey) } face: {
                Symbol(name: down, size: 24).frame(width: 92, height: 52)
            }
        }
        .background(Raised(shape: RoundedRectangle(cornerRadius: 30)))
    }

    private var ring: some View {
        ZStack {
            VStack {
                HStack {
                    corner("Home", "house") { hub.press("HOME") }
                    Spacer()
                    corner("Settings", "gearshape") { hub.press("MENU") }
                }
                Spacer()
                HStack {
                    corner("Back", "arrow.uturn.backward") { hub.press("BACK") }
                    Spacer()
                    Key(name: "Guide") { hub.press("GUIDE") } face: {
                        Text("Guide").font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.mark)
                            .frame(width: 62, height: 44).background(Raised(shape: Capsule()))
                    }
                }
            }
            Circle().fill(RadialGradient(colors: [Color(white: 0.12), Color(white: 0.045)], center: .center, startRadius: 30, endRadius: 98))
                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1.5))
                .frame(width: 196, height: 196)
            arrow("Up", "chevron.up", "UP", x: 0, y: -70)
            arrow("Down", "chevron.down", "DOWN", x: 0, y: 70)
            arrow("Left", "chevron.left", "LEFT", x: -70, y: 0)
            arrow("Right", "chevron.right", "RIGHT", x: 70, y: 0)
            Wheel()
        }
        .frame(height: 212)
    }

    private func corner(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Key(name: name, action: action) {
            Symbol(name: symbol, size: 20).frame(width: 62, height: 44).background(Raised(shape: Capsule()))
        }
    }

    private func arrow(_ name: String, _ symbol: String, _ key: String, x: CGFloat, y: CGFloat) -> some View {
        Key(name: name, repeats: true) { hub.press(key) } face: {
            Image(systemName: symbol).font(.system(size: 19, weight: .bold)).foregroundStyle(Look.mark)
                .frame(width: x == 0 ? 90 : 56, height: x == 0 ? 56 : 90)
        }
        .offset(x: x, y: y)
    }

    @ViewBuilder
    private func shortcut(_ index: Int) -> some View {
        if hub.shortcuts.indices.contains(index) {
            let app = hub.shortcuts[index]
            Key(name: "Open " + app.title, instant: false) { hub.launch(app) } face: {
                Text(app.title).font(.system(size: 15, weight: .bold)).foregroundStyle(Color(white: 0.10))
                    .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 10)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Capsule().fill(Color(white: 0.90)).shadow(color: .black.opacity(0.45), radius: 3, y: 2))
            }
        }
    }

    @State private var paused = false
    private func playPause() {
        paused.toggle()
        hub.press(paused ? "PAUSE" : "PLAY")
    }
}

/// The scroll wheel in the middle: tap for OK, slide up or down to scroll.
struct Wheel: View {
    @Environment(Hub.self) private var hub
    @State private var steps = 0
    @State private var turned = false
    @State private var held = false

    var body: some View {
        ZStack {
            Circle().fill(Look.key).overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
            RoundedRectangle(cornerRadius: 11).fill(Color(white: 0.07)).frame(width: 30, height: 66)
            VStack(spacing: 5) {
                ForEach(0..<9, id: \.self) { _ in Capsule().fill(Color(white: 0.42)).frame(width: 20, height: 2) }
            }
            .offset(y: CGFloat(steps % 2) * 3)
        }
        .frame(width: 86, height: 86)
        .brightness(held ? 0.12 : 0)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    held = true
                    let now = Int(drag.translation.height / 16)
                    guard now != steps else { return }
                    hub.scroll(now > steps ? -1 : 1)
                    hub.buzz(.light)
                    steps = now
                    turned = true
                }
                .onEnded { _ in
                    if !turned { ok() }
                    held = false
                    turned = false
                    steps = 0
                }
        )
        .accessibilityElement()
        .accessibilityLabel("OK")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { ok() }
    }

    private func ok() {
        hub.buzz()
        hub.press("ENTER")
    }
}

// MARK: Touchpad

struct Touchpad: View {
    @Environment(Hub.self) private var hub
    @State private var last = CGSize.zero
    @State private var far = false
    @State private var strip = 0

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 34).fill(Look.body)
                    .overlay(RoundedRectangle(cornerRadius: 34).strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    .overlay {
                        Text("Slide to move the pointer\nTap to select").multilineTextAlignment(.center)
                            .font(.system(size: 16)).foregroundStyle(Look.quiet).allowsHitTesting(false)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let x = drag.translation.width - last.width, y = drag.translation.height - last.height
                                if hypot(drag.translation.width, drag.translation.height) > 6 { far = true }
                                // Slow movements stay exact, quick ones travel further.
                                let gain = 1.4 + min(hypot(x, y) / 9, 2.4)
                                let dx = Int((x * gain).rounded()), dy = Int((y * gain).rounded())
                                guard far, dx != 0 || dy != 0 else { return }
                                hub.move(dx, dy)
                                last = drag.translation
                            }
                            .onEnded { _ in
                                if !far { hub.buzz(); hub.click() }
                                far = false
                                last = .zero
                            }
                    )
                    .accessibilityLabel("Touchpad")
                Capsule().fill(Look.body).overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    .overlay { Symbol(name: "arrow.up.and.down", size: 18).allowsHitTesting(false) }
                    .frame(width: 54)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let now = Int(drag.translation.height / 16)
                                guard now != strip else { return }
                                hub.scroll(now > strip ? -1 : 1)
                                hub.buzz(.light)
                                strip = now
                            }
                            .onEnded { _ in strip = 0 }
                    )
                    .accessibilityLabel("Scroll")
            }
            HStack(spacing: 10) {
                wide("Back", "arrow.uturn.backward") { hub.press("BACK") }
                wide("Home", "house") { hub.press("HOME") }
                wide("Mute", "speaker.slash.fill") { hub.mute() }
                wide("Volume down", "minus", repeats: true) { hub.press("VOLUMEDOWN") }
                wide("Volume up", "plus", repeats: true) { hub.press("VOLUMEUP") }
            }
        }
        .padding(.horizontal, 16)
    }

    private func wide(_ name: String, _ symbol: String, repeats: Bool = false, _ action: @escaping () -> Void) -> some View {
        Key(name: name, repeats: repeats, action: action) {
            Symbol(name: symbol).frame(maxWidth: .infinity).frame(height: 56).background(Raised(shape: RoundedRectangle(cornerRadius: 20)))
        }
    }
}
