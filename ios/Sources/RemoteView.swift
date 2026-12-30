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
    /// For keys that aren't glass themselves: the roundness of the glass that forms over them under a finger.
    var lens: CGFloat?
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
        .buttonStyle(PressStyle(lens: lens) { down in if instant { down ? begin() : end() } })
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

/// Glass swells and lights up under a finger, then wobbles back.
struct PressStyle: ButtonStyle {
    var lens: CGFloat?
    var grow = 1.07
    var changed: (Bool) -> Void = { _ in }
    func makeBody(configuration: Configuration) -> some View {
        Pressable(label: configuration.label, down: configuration.isPressed, lens: lens, grow: grow, changed: changed)
    }
}

private struct Pressable<Label: View>: View {
    @Environment(\.accessibilityReduceMotion) private var still
    let label: Label
    let down: Bool
    let lens: CGFloat?
    let grow: Double
    let changed: (Bool) -> Void
    @State private var lit = false
    @State private var since = Date.distantPast

    var body: some View {
        label
            .overlay {
                if let lens, lit {
                    let shape = RoundedRectangle(cornerRadius: lens, style: .continuous)
                    shape.fill(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.03), .white.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.20), .white.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.4))
                        .transition(.opacity).allowsHitTesting(false)
                }
            }
            .overlay {
                EllipticalGradient(colors: [.white.opacity(0.16), .white.opacity(0.09), .clear], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                    .blendMode(.plusLighter).opacity(lit ? 1 : 0).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .scaleEffect(lit && !still ? grow : 1)
            .animation(lit ? .snappy(duration: 0.11) : .bouncy(duration: 0.5, extraBounce: 0.22), value: lit)
            .onChange(of: down) { _, now in
                changed(now)
                if now {
                    since = Date()
                    lit = true
                } else {
                    // Even the quickest tap shows for long enough to see.
                    let left = 0.15 - Date().timeIntervalSince(since), mine = since
                    Task {
                        if left > 0 { try? await Task.sleep(for: .seconds(left)) }
                        if since == mine { lit = false }
                    }
                }
            }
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

    /// Where each TV stands. With three or more, the ones that face you are given more of the shelf.
    static func screens(_ facing: [Bool]) -> [CGRect] {
        guard !facing.isEmpty else { return [] }
        let count = Double(facing.count), gap = 14.0, room = size.width - 36 - gap * (count - 1)
        let shares = facing.map { $0 && facing.count > 2 ? 1.5 : 1.0 }, whole = shares.reduce(0, +)
        let widths = shares.map { min(214, room * $0 / whole) }
        var left = (size.width - widths.reduce(0, +) - gap * (count - 1)) / 2
        return widths.map { width in
            defer { left += width + gap }
            let height = (width - 6) * 9 / 16 + 8
            return CGRect(x: left, y: shelf - 6 - height, width: width, height: height)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoomLight(lamps: hub.lamps, pulse: hub.pulse)
                .animation(.smooth(duration: 0.8), value: hub.lamps)
            Grain().frame(width: 520, height: 1040).position(x: 220, y: 430)
            TVs(settings: settings)
            PowerRow()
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
                    Key(name: "Open " + app.title, instant: false, lens: 16) { hub.launch(app) } face: { AppTile(app: app) }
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

/// The pages, on glass. Slide along it and a lens follows the finger: it trails a little, stretches with speed,
/// and settles on the page where it is let go. After Lens Navbar Card by Sebastian Rinn (MIT).
struct Bar: View {
    private static let width = 330.0, inset = 5.0, cell = (width - inset * 2) / Double(Page.allCases.count)

    @Environment(Hub.self) private var hub
    @Environment(\.accessibilityReduceMotion) private var still
    @Binding var page: Page
    let settings: () -> Void
    /// Where the lens is while a finger is on the bar.
    @State private var finger: Double?
    @State private var glass = false
    @State private var stretch = 0.0
    @State private var over = 0
    @State private var rest: Task<Void, Never>?
    @State private var clear: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            tabs
            GlassKey("App settings", "slider.horizontal.3", side: 64, instant: false, action: settings)
        }
    }

    private var tabs: some View {
        let x = finger ?? Self.middle(of: page)
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: Self.width, height: 64).lit(Capsule(), touch: false)
            Capsule().fill(.white.opacity(glass ? 0.07 : 0.17)).frame(width: Self.cell, height: 54).position(x: x, y: 32)
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, one in
                // The one under the lens is drawn again above it, or the glass would bend it past reading.
                tab(one).opacity(1 - (glass ? min(1, closeness(index, x) * 1.5) : 0))
                    .animation(glass ? .smooth(duration: 0.1) : .linear(duration: 0), value: glass)
                    .accessibilityElement(children: .ignore).accessibilityLabel(one.name)
                    .accessibilityAddTraits(page == one ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { open(one) }
                    .position(x: Self.middle(of: one), y: 32)
            }
            if glass {
                Color.clear.frame(width: Self.cell + 14, height: 74)
                    .glassEffect(.clear.tint(hub.lamps.light(at: CGPoint(x: 220, y: 300)).glow.color.opacity(0.10)), in: Capsule())
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.12), .white.opacity(0.40)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
                    .scaleEffect(x: 1 + stretch, y: 1 - stretch * 0.6)
                    .position(x: x, y: 32)
                    .transition(.scale(scale: 0.8).combined(with: .opacity)).allowsHitTesting(false)
                ZStack {
                    ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, one in
                        let near = closeness(index, x)
                        tab(one).foregroundStyle(.white).scaleEffect(1 + near * 0.18).opacity(min(1, near * 2)).position(x: Self.middle(of: one), y: 32)
                    }
                }
                .frame(width: Self.width, height: 64)
                .mask { Capsule().frame(width: Self.cell + 6, height: 68).position(x: x, y: 32) }
                .transition(.opacity).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(width: Self.width, height: 64)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0).onChanged(slide).onEnded { _ in land() })
    }

    private static func middle(of page: Page) -> Double { inset + cell * (Double(Page.allCases.firstIndex(of: page) ?? 0) + 0.5) }
    private func closeness(_ index: Int, _ x: Double) -> Double { max(0, 1 - abs(x - Self.inset - Self.cell * (Double(index) + 0.5)) / (Self.cell * 0.9)) }

    private func tab(_ one: Page) -> some View {
        VStack(spacing: 2) {
            Image(systemName: one.symbol).font(.system(size: 19, weight: .semibold)).frame(height: 24)
            Text(one.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(.white.opacity(page == one ? 1 : 0.74))
        .frame(width: Self.cell, height: 54).contentShape(Rectangle())
    }

    private func slide(_ drag: DragGesture.Value) {
        let x = min(max(drag.location.x, Self.inset + Self.cell / 2 - 8), Self.width - Self.inset - Self.cell / 2 + 8)
        let index = min(max(Int((drag.location.x - Self.inset) / Self.cell), 0), Page.allCases.count - 1)
        clear?.cancel()
        if finger == nil {
            over = -1
            withAnimation(.snappy(duration: 0.22)) { finger = x; glass = true }
        } else {
            // A soft spring makes the lens trail the finger a little.
            withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.74)) {
                finger = x
                stretch = still ? 0 : min(abs(drag.velocity.width) / 3200, 0.20)
            }
        }
        guard index != over else { return }
        over = index
        hub.buzz(.light)
        // The page opens once the lens rests on it, so sliding past one doesn't flash it up.
        rest?.cancel()
        rest = Task {
            try? await Task.sleep(for: .milliseconds(130))
            if !Task.isCancelled { open(Page.allCases[index]) }
        }
    }

    private func land() {
        rest?.cancel()
        let target = Page.allCases.indices.contains(over) ? Page.allCases[over] : page
        withAnimation(.bouncy(duration: 0.42, extraBounce: 0.12)) { finger = nil; stretch = 0; page = target }
        clear = Task {
            try? await Task.sleep(for: .milliseconds(240))
            if !Task.isCancelled { withAnimation(.smooth(duration: 0.28)) { glass = false } }
        }
    }

    private func open(_ one: Page) {
        guard page != one else { return }
        withAnimation(.snappy(duration: 0.34)) { page = one }
    }
}
