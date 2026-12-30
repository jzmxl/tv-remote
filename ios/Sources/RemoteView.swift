import SwiftUI

enum Look {
    static let back = Color(red: 0.010, green: 0.010, blue: 0.018)
    static let tint = Color(red: 0.74, green: 0.72, blue: 0.96)
    /// Sheets keep one colour whatever is on, so that red there only ever means removing something.
    static let on = Color(.displayP3, red: 0.50, green: 0.42, blue: 1)
    static let ink = Color(red: 0.07, green: 0.06, blue: 0.13)
    static let red = Color(red: 1.0, green: 0.36, blue: 0.38)
    static let mark = Color(white: 0.96)
    static let quiet = Color(white: 0.70)
}

// MARK: Keys

/// A key that acts the moment it is touched, and can repeat while held.
struct Key<Face: View>: View {
    @Environment(Hub.self) private var hub
    let name: String
    var instant = true
    var repeats = false
    /// For keys that aren't glass, which already gives under a finger by itself.
    var sinks = false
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
        .buttonStyle(PressStyle(sinks: sinks) { down in if instant { down ? begin() : end() } })
        .accessibilityLabel(name)
    }

    private func fire() {
        hub.buzz()
        hub.pulse += 1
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
    var sinks = false
    var changed: (Bool) -> Void = { _ in }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .brightness(configuration.isPressed ? 0.10 : 0)
            .scaleEffect(configuration.isPressed && sinks ? 0.92 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.08) : .bouncy(duration: 0.3), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in changed(down) }
    }
}

struct SinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.965 : 1).animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

struct Symbol: View {
    let name: String
    var size: CGFloat = 21
    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(Look.mark)
    }
}

// MARK: The stage

enum Page: CaseIterable {
    case remote, numbers, touchpad, quick

    var name: String {
        switch self { case .remote: "Remote"; case .numbers: "Numbers"; case .touchpad: "Touchpad"; case .quick: "Quick" }
    }
    var symbol: String {
        switch self { case .remote: "av.remote.fill"; case .numbers: "circle.grid.3x3.fill"; case .touchpad: "hand.draw.fill"; case .quick: "bolt.fill" }
    }
}

/// Everything on the main screen, drawn at one size and scaled to fit other phones.
struct Stage: View {
    static let size = CGSize(width: 440, height: 872)
    static let space = "stage"
    /// Where the TVs stand.
    static let shelf = 132.0

    @Environment(Hub.self) private var hub
    @Binding var page: Page
    @Binding var sheet: Sheet?
    let settings: (TVLink) -> Void

    /// Where each TV stands. The more there are, the smaller they get.
    static func screens(_ count: Int) -> [CGRect] {
        guard count > 0 else { return [] }
        let gap = 14.0, width = min(214, (size.width - 36 - gap * Double(count - 1)) / Double(count))
        let height = (width - 6) * 9 / 16 + 8, start = (size.width - width * Double(count) - gap * Double(count - 1)) / 2
        return (0..<count).map { CGRect(x: start + Double($0) * (width + gap), y: shelf - 6 - height, width: width, height: height) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoomLight(lamps: hub.lamps, screen: Self.screens(hub.links.count).first?.size ?? .zero, pulse: hub.pulse)
                .animation(.smooth(duration: 0.8), value: hub.lamps)
            Grain().frame(width: 520, height: 1040).position(x: 220, y: 430)
            TVs(settings: settings)
            Captions()
            Group {
                switch page {
                case .remote: pad { RemotePad(sheet: $sheet) }
                case .numbers: pad { NumberPad(sheet: $sheet) }
                case .touchpad: pad { Touchpad() }
                case .quick: QuickView(sheet: $sheet)
                }
            }
            .transition(.scale(scale: 0.95).combined(with: .opacity))
            Bar(page: $page) { sheet = .settings }
                .frame(width: 404).position(x: 220, y: 840)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
    }

    private func pad(@ViewBuilder _ middle: () -> some View) -> some View {
        ZStack(alignment: .topLeading) {
            middle()
            LowerKeys(sheet: $sheet)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }
}

/// A key that is only a symbol or a word on glass, at a place on the stage.
struct GlassKey<S: InsettableShape>: View {
    let name: String
    var symbol: String?
    var word: String?
    let shape: S
    let size: CGSize
    var mark: CGFloat = 22
    var ink = Look.mark
    var instant = true
    let action: () -> Void

    var body: some View {
        Key(name: name, instant: instant, action: action) {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: mark, weight: .semibold)).contentTransition(.symbolEffect(.replace)) }
                else { Text(word ?? name).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6) }
            }
            .foregroundStyle(ink)
            .frame(width: size.width, height: size.height)
            .lit(shape)
        }
    }
}

extension GlassKey where S == Circle {
    init(_ name: String, _ symbol: String? = nil, word: String? = nil, side: CGFloat = 62, mark: CGFloat = 22, ink: Color = Look.mark, instant: Bool = true,
         action: @escaping () -> Void) {
        self.init(name: name, symbol: symbol, word: word, shape: Circle(), size: CGSize(width: side, height: side), mark: mark, ink: ink, instant: instant, action: action)
    }
}

// MARK: Remote

/// The apps, then the dial with a key at each corner.
struct RemotePad: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(Array(hub.shortcuts.enumerated()), id: \.offset) { _, app in
                    Key(name: "Open " + app.title, instant: false, sinks: true) { hub.launch(app) } face: { AppTile(app: app) }
                    Spacer(minLength: 0)
                }
                Key(name: "Apps and inputs", instant: false) { sheet = .apps } face: {
                    Symbol(name: "square.grid.2x2.fill", size: 23).frame(width: 64, height: 64).lit(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .frame(width: 404, height: 64).position(x: 220, y: 242)
            Dial()
            GlassKey("Back", "arrow.uturn.backward") { hub.press("BACK") }.position(x: 49, y: 329)
            GlassKey("Home", "house.fill") { hub.press("HOME") }.position(x: 391, y: 329)
            GlassKey("Guide", word: "Guide") { hub.press("GUIDE") }.position(x: 49, y: 563)
            // While a box is on screen its own home is more use here than the TV's settings, which are also under More.
            if let box = hub.boxBrand {
                GlassKey(box + " home", word: box) { hub.press("LIST") }.position(x: 391, y: 563)
            } else {
                GlassKey("TV settings", "gearshape.fill") { hub.press("MENU") }.position(x: 391, y: 563)
            }
        }
    }
}

/// Volume, channel and the four keys between them. They stay put on every page but Quick.
struct LowerKeys: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?
    @State private var paused = false

    var body: some View {
        let typing = hub.active.contains(where: \.wantsText)
        ZStack(alignment: .topLeading) {
            rocker("Volume", up: "plus", down: "minus", "VOLUMEUP", "VOLUMEDOWN") {
                Text(hub.muted ? "Muted" : hub.levels.isEmpty ? "VOL" : hub.levels.map(String.init).joined(separator: "  "))
                    .font(.system(size: hub.levels.count > 1 || hub.muted ? 14 : 17, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: hub.levels)
            }
            .position(x: 62, y: 698)
            GlassKey(hub.muted ? "Unmute" : "Mute", "speaker.slash.fill", side: 72, ink: hub.muted ? Look.red : Look.mark) { hub.mute() }.position(x: 179, y: 656)
            GlassKey("Play or pause", "playpause.fill", side: 72) {
                paused.toggle()
                hub.press(paused ? "PAUSE" : "PLAY")
            }
            .position(x: 261, y: 656)
            // With a text box selected on the TV, typing is what is wanted next.
            GlassKey(typing ? "Keyboard" : "Speak", typing ? "keyboard.fill" : "mic.fill", side: 72, ink: typing ? hub.accent : Look.mark, instant: false) {
                sheet = typing ? .keyboard : .voice
            }
            .position(x: 179, y: 740)
            GlassKey("More keys", "ellipsis", side: 72, mark: 24, instant: false) { sheet = .more }.position(x: 261, y: 740)
            rocker("Channel", up: "chevron.up", down: "chevron.down", "CHANNELUP", "CHANNELDOWN") {
                Text("CH").font(.system(size: 15, weight: .semibold)).foregroundStyle(Look.quiet)
            }
            .position(x: 378, y: 698)
        }
    }

    private func rocker(_ name: String, up: String, down: String, _ upKey: String, _ downKey: String, @ViewBuilder middle: () -> some View) -> some View {
        VStack(spacing: 0) {
            Key(name: name + " up", repeats: true) { hub.press(upKey) } face: { Symbol(name: up, size: 22).frame(width: 88, height: 64) }
            middle().foregroundStyle(Look.mark).lineLimit(1).minimumScaleFactor(0.7).frame(width: 74, height: 28).allowsHitTesting(false).accessibilityHidden(true)
            Key(name: name + " down", repeats: true) { hub.press(downKey) } face: { Symbol(name: down, size: 22).frame(width: 88, height: 64) }
        }
        .lit(Capsule())
    }
}

// MARK: Numbers

struct NumberPad: View {
    @Environment(Hub.self) private var hub
    @Binding var sheet: Sheet?

    var body: some View {
        let box = hub.boxBrand
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(1..<10) { digit($0) }
            key(box.map { $0 + " home" } ?? "Channel list") { hub.press("LIST") } face: {
                if let box { Text(box).font(.system(size: 18, weight: .semibold)) } else { Image(systemName: "list.bullet").font(.system(size: 23, weight: .semibold)) }
            }
            digit(0)
            key("Guide") { hub.press("GUIDE") } face: { Text("Guide").font(.system(size: 18, weight: .semibold)) }
        }
        .frame(width: 404)
        .position(x: 220, y: 406)
    }

    private func digit(_ number: Int) -> some View {
        key("\(number)") { hub.press("\(number)") } face: { Text("\(number)").font(.system(size: 30, weight: .semibold).width(.expanded)) }
    }

    private func key(_ name: String, _ action: @escaping () -> Void, @ViewBuilder face: () -> some View) -> some View {
        Key(name: name, action: action) {
            face().foregroundStyle(Look.mark).frame(maxWidth: .infinity).frame(height: 80).lit(RoundedRectangle(cornerRadius: 34, style: .continuous))
        }
    }
}

// MARK: Touchpad

struct Touchpad: View {
    @Environment(Hub.self) private var hub
    @State private var last = CGSize.zero
    @State private var far = false
    @State private var strip = 0
    @State private var finger: CGPoint?

    var body: some View {
        let light = hub.lamps.light(at: CGPoint(x: 220, y: 230)).glow.color
        ZStack(alignment: .topLeading) {
            ZStack {
                Color.white.opacity(0.03)
                if let finger {
                    Circle().fill(RadialGradient(colors: [light.opacity(0.75), light.opacity(0.20), .clear], center: .center, startRadius: 0, endRadius: 105))
                        .frame(width: 210, height: 210).position(finger).transition(.opacity).allowsHitTesting(false)
                } else {
                    VStack(spacing: 9) {
                        Image(systemName: "hand.draw").font(.system(size: 30, weight: .medium))
                        Text("Slide to move the pointer\nTap to select").font(.system(size: 16)).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(Look.quiet).transition(.opacity).allowsHitTesting(false)
                }
            }
            .animation(.smooth(duration: 0.25), value: finger == nil)
            .frame(width: 338, height: 378)
            .lit(RoundedRectangle(cornerRadius: 44, style: .continuous), touch: false)
            .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))
            .gesture(slide)
            .accessibilityElement().accessibilityLabel("Touchpad")
            .position(x: 187, y: 397)
            GlassKey("Back", "arrow.uturn.backward", side: 56, mark: 20) { hub.press("BACK") }.position(x: 60, y: 544)
            GlassKey("Home", "house.fill", side: 56, mark: 20) { hub.press("HOME") }.position(x: 314, y: 544)
            VStack(spacing: 13) {
                Symbol(name: "chevron.up", size: 16)
                ForEach(0..<9, id: \.self) { _ in Capsule().fill(.white.opacity(0.26)).frame(width: 20, height: 2) }
                Symbol(name: "chevron.down", size: 16)
            }
            .offset(y: CGFloat(strip % 2) * 4)
            .frame(width: 54, height: 378)
            .lit(Capsule())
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
            .accessibilityElement().accessibilityLabel("Scroll")
            .position(x: 395, y: 397)
        }
    }

    private var slide: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                finger = drag.location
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
                finger = nil
            }
    }
}

// MARK: The bar

struct Bar: View {
    @Environment(Hub.self) private var hub
    @Namespace private var space
    @Binding var page: Page
    let settings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) { ForEach(Page.allCases, id: \.self) { tab($0) } }
                .padding(4).frame(height: 64).lit(Capsule())
            GlassKey("App settings", "slider.horizontal.3", side: 64, instant: false, action: settings)
        }
    }

    private func tab(_ one: Page) -> some View {
        let here = page == one
        return Button {
            hub.buzz(.light)
            withAnimation(.snappy(duration: 0.34)) { page = one }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: one.symbol).font(.system(size: 19, weight: .semibold)).frame(height: 24)
                Text(one.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(.white.opacity(here ? 1 : 0.74))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if here { Capsule().fill(.white.opacity(0.17)).matchedGeometryEffect(id: "here", in: space) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(one.name)
        .accessibilityAddTraits(here ? .isSelected : [])
    }
}
