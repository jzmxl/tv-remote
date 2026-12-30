import SwiftUI

/// The metal dial. Tap its edges for the arrows and its middle for OK, or turn it to change the volume.
struct Dial: View {
    static let centre = CGPoint(x: 220, y: 446)
    static let radius = 146.0
    static let well = 55.0
    /// How far to turn for one step of volume.
    private static let notch = Double.pi / 15
    private static let half = radius + 16

    @Environment(Hub.self) private var hub
    @State private var turn = 0.0
    /// How far the dial has been pushed against its stop.
    @State private var strain = 0.0
    @State private var stopped = false
    @State private var grip = Grip.none
    @State private var repeated = false
    @State private var hold: Task<Void, Never>?
    @State private var showLevel = false
    @State private var hide: Task<Void, Never>?

    private enum Grip: Equatable { case none, arrow(Arrow), turning(last: Double, left: Double), ok(steps: Int), slipped }

    enum Arrow: String, CaseIterable, Identifiable {
        case up = "Up", right = "Right", down = "Down", left = "Left"
        var id: String { rawValue }
        var key: String { rawValue.uppercased() }
        var symbol: String { "chevron." + rawValue.lowercased() }
        var x: Double { self == .left ? -1 : self == .right ? 1 : 0 }
        var y: Double { self == .up ? -1 : self == .down ? 1 : 0 }
        /// The one that is nearest to a touch.
        init(_ x: Double, _ y: Double) { self = abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up) }
    }

    var body: some View {
        let lamps = hub.lamps, roll = Tilt.shared.roll
        ZStack {
            ZStack {
                DialMetal(lamps: lamps, roll: roll, turn: turn + strain).animation(.smooth(duration: 0.7), value: lamps)
                ForEach(Arrow.allCases) { way in
                    Image(systemName: way.symbol).font(.system(size: 19, weight: .bold)).foregroundStyle(.white.opacity(pressed == way ? 1 : 0.92))
                        .shadow(color: pressed == way ? .white : .black.opacity(0.5), radius: pressed == way ? 9 : 2)
                        .offset(x: way.x * 98, y: way.y * 98)
                }
            }
            .overlay {
                // A drop of glass under the finger, as on iOS's own controls.
                if let way = pressed {
                    Color.clear.frame(width: 84, height: 84).glassEffect(.clear.tint(.white.opacity(0.12)), in: Circle()).offset(x: way.x * 98, y: way.y * 98)
                        .transition(.scale(scale: 0.4).combined(with: .opacity)).allowsHitTesting(false)
                }
            }
            .rotation3DEffect(.degrees(pressed == nil ? 0 : 8), axis: (x: -(pressed?.y ?? 0), y: pressed?.x ?? 0, z: 0), perspective: 0.5)
            .animation(.snappy(duration: 0.16), value: pressed)
            // Over the metal's shadow, or it would look switched off.
            VolumeRing(bright: showLevel)
            DialButton(lamps: lamps, roll: roll, text: showLevel ? hub.levels.map(String.init).joined(separator: "  ") : "OK", down: isOK)
                .animation(.smooth(duration: 0.7), value: lamps)
        }
        .frame(width: Self.half * 2, height: Self.half * 2)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(touch).onEnded { _ in release() })
        .overlay { spoken }
        .position(Self.centre)
        .onChange(of: hub.levels) { old, new in if !old.isEmpty && old.count == new.count { showLevelForAMoment() } }
    }

    private var pressed: Arrow? { if case .arrow(let way) = grip { way } else { nil } }
    private var isOK: Bool { if case .ok = grip { true } else { false } }

    // MARK: Touch

    private func touch(_ drag: DragGesture.Value) {
        let from = CGPoint(x: drag.startLocation.x - Self.half, y: drag.startLocation.y - Self.half)
        let now = CGPoint(x: drag.location.x - Self.half, y: drag.location.y - Self.half)
        switch grip {
        case .none:
            hub.buzz(.light)
            if hypot(from.x, from.y) <= Self.well { grip = .ok(steps: 0) } else { press(Arrow(from.x, from.y)) }
        case .arrow:
            let start = atan2(from.y, from.x)
            if abs(Self.short(atan2(now.y, now.x) - start)) * hypot(from.x, from.y) > 11, hypot(now.x, now.y) > Self.well * 0.8 {
                hold?.cancel()
                grip = .turning(last: start, left: 0)
                touch(drag)
            } else if hypot(now.x - from.x, now.y - from.y) > 44 {
                hold?.cancel()
                grip = .slipped
            }
        case .turning(let last, let left):
            // Too close to the middle to tell which way it is going.
            guard hypot(now.x, now.y) > 26 else { return }
            let angle = atan2(now.y, now.x), step = Self.short(angle - last)
            // At silence, or as loud as the TV goes, the dial meets a stop. It gives a little, then holds.
            guard let room = hub.canTurn(up: step > 0), room else {
                grip = .turning(last: angle, left: 0)
                strain = min(max(strain + step * 0.22, -0.13), 0.13)
                if !stopped {
                    stopped = true
                    hub.buzz(.heavy)
                    if hub.active.contains(where: \.isOn) { showLevelForAMoment() } else { hub.press("VOLUMEUP") }
                }
                return
            }
            if stopped { letGo() }
            turn += step
            var carry = left + step
            while abs(carry) >= Self.notch {
                hub.turnVolume(up: carry > 0)
                hub.buzz(.rigid)
                carry -= carry > 0 ? Self.notch : -Self.notch
            }
            grip = .turning(last: angle, left: carry)
        case .ok(let steps):
            // Sliding on the middle scrolls, like the wheel on LG's own remote.
            let now = Int(drag.translation.height / 16)
            guard now != steps else { return }
            hub.scroll(now > steps ? -1 : 1)
            hub.buzz(.light)
            repeated = true
            grip = .ok(steps: now)
        case .slipped: break
        }
    }

    private func press(_ way: Arrow) {
        grip = .arrow(way)
        // A quick tap is sent when the finger lifts, because this might still become a turn.
        hold = Task {
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled {
                repeated = true
                hub.press(way.key)
                try? await Task.sleep(for: .milliseconds(130))
            }
        }
    }

    private func release() {
        hold?.cancel()
        if !repeated {
            if case .arrow(let way) = grip { hub.press(way.key); hub.pulse += 1 }
            if case .ok = grip { hub.press("ENTER"); hub.pulse += 1 }
        }
        grip = .none
        repeated = false
        if stopped { letGo() }
    }

    private func letGo() {
        stopped = false
        withAnimation(.bouncy(duration: 0.35)) { strain = 0 }
    }

    private func showLevelForAMoment() {
        withAnimation(.snappy(duration: 0.2)) { showLevel = true }
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { withAnimation(.smooth(duration: 0.4)) { showLevel = false } }
        }
    }

    /// The shorter way round, for an angle that has passed from one end of the circle to the other.
    private static func short(_ angle: Double) -> Double { atan2(sin(angle), cos(angle)) }

    // MARK: VoiceOver

    private var spoken: some View {
        ZStack {
            ForEach(Arrow.allCases) { way in
                Color.clear.frame(width: 74, height: 74).contentShape(Rectangle())
                    .accessibilityElement().accessibilityLabel(way.rawValue).accessibilityAddTraits(.isButton).accessibilityAction { hub.press(way.key) }
                    .offset(x: way.x * 98, y: way.y * 98)
            }
            Color.clear.frame(width: 96, height: 96).contentShape(Rectangle())
                .accessibilityElement().accessibilityLabel("OK").accessibilityAddTraits(.isButton).accessibilityAction { hub.press("ENTER") }
        }
        .allowsHitTesting(false)
    }
}

/// The lit ring around the dial. One TV fills it from the bottom left; two TVs each climb their own side.
private struct VolumeRing: View {
    @Environment(Hub.self) private var hub
    let bright: Bool
    private static let start = 125.0

    var body: some View {
        let on = hub.active.filter { $0.isOn && $0.volume != nil }
        ZStack {
            ring(290).stroke(.white.opacity(0.10), style: .init(lineWidth: 2.6, lineCap: .round))
            if let first = on.first { arc(first, whole: on.count > 1 ? 141 : 290) }
            if on.count > 1, let last = on.last { arc(last, whole: 141).scaleEffect(x: -1) }
        }
        .frame(width: (Dial.radius + 9) * 2, height: (Dial.radius + 9) * 2)
    }

    private func arc(_ link: TVLink, whole: Double) -> some View {
        // Most listening happens in the lower third, so that part gets more of the ring.
        let part = pow(Double(min(max(link.volume ?? 0, 0), 100)) / 100, 0.6)
        let light = hub.tone(for: link.view).0.lighter(0.42).color
        return ring(max(0.5, whole * part)).stroke(light, style: .init(lineWidth: bright ? 4 : 3, lineCap: .round))
            .shadow(color: light.opacity(0.9), radius: bright ? 7 : 4).shadow(color: light.opacity(0.55), radius: bright ? 18 : 11)
            .opacity(link.muted ? 0.22 : 1)
            .animation(.smooth(duration: 0.3), value: part).animation(.smooth(duration: 0.3), value: link.muted)
    }

    private func ring(_ degrees: Double) -> some Shape { Circle().trim(from: 0, to: degrees / 360).rotation(.degrees(Self.start)) }
}

/// A faint light from above, so the metal is never flat black when every TV is off.
private func lampsOrNight(_ lamps: [Lamp]) -> [Lamp] {
    lamps.lit.isEmpty ? [Lamp(id: "night", x: 220, glow: .night, second: .night, level: 0.20)] : lamps
}

private struct DialMetal: View, Animatable {
    var lamps: [Lamp]
    let roll: Double
    let turn: Double

    var animatableData: LampNumbers {
        get { lamps.numbers }
        set { lamps.numbers = newValue }
    }

    var body: some View {
        let lamps = lampsOrNight(lamps)
        ZStack {
            Circle().fill(Color(white: 0.04)).shadow(color: .black.opacity(0.9), radius: 26, y: 24)
            ZStack {
                Circle().fill(Metal.sheen(lamps, base: 0.115, shine: 0.95, front: 5, back: 4))
                Circle().inset(by: 3.2).fill(Color(white: 0.03))
                Circle().inset(by: 4).fill(Metal.sheen(lamps, base: 0.075, shine: 0.80, front: 15, back: 11))
            }
            .rotationEffect(.radians(roll))
            Grooves()
            ticks(lamps)
        }
        .frame(width: Dial.radius * 2, height: Dial.radius * 2)
    }

    /// Fine cuts around the edge. They are what turns, while the light stays still.
    private func ticks(_ lamps: [Lamp]) -> some View {
        Canvas { page, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            for step in 0..<96 {
                let angle = Double(step) / 96 * 2 * .pi + turn
                let colour = Metal.colour(at: angle - roll, lamps: lamps, base: 0.13, shine: 0.95, front: 7, back: 6).color
                var cut = Path()
                cut.move(to: CGPoint(x: middle.x + cos(angle) * (Dial.radius - 5.5), y: middle.y + sin(angle) * (Dial.radius - 5.5)))
                cut.addLine(to: CGPoint(x: middle.x + cos(angle) * (Dial.radius - 12), y: middle.y + sin(angle) * (Dial.radius - 12)))
                page.stroke(cut, with: .color(colour), lineWidth: 1.1)
            }
        }
    }
}

/// The marks that the lathe left. They never change, so they are drawn once.
private struct Grooves: View {
    var body: some View {
        Canvas { page, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)) }
            for step in 0..<87 {
                let radius = Dial.well + Double(step)
                page.stroke(circle(radius), with: .color(step % 2 == 0 ? .white.opacity(0.030) : .black.opacity(0.22)), lineWidth: 0.6)
            }
            page.fill(circle(Dial.radius - 4), with: .radialGradient(Gradient(stops: [
                .init(color: .black.opacity(0.44), location: 0), .init(color: .clear, location: 0.36), .init(color: .clear, location: 0.88), .init(color: .black.opacity(0.36), location: 1),
            ]), center: middle, startRadius: 50, endRadius: Dial.radius - 4))
        }
        .drawingGroup()
    }
}

private struct DialButton: View, Animatable {
    var lamps: [Lamp]
    let roll: Double
    let text: String
    let down: Bool

    var animatableData: LampNumbers {
        get { lamps.numbers }
        set { lamps.numbers = newValue }
    }

    var body: some View {
        let lamps = lampsOrNight(lamps)
        ZStack {
            Circle().fill(Color(white: 0.006)).frame(width: Dial.well * 2, height: Dial.well * 2)
            Circle().trim(from: 0.12, to: 0.38).stroke(.white.opacity(0.15), lineWidth: 0.8).frame(width: Dial.well * 2, height: Dial.well * 2)
            ZStack {
                Circle().fill(Metal.sheen(lamps, base: 0.17, shine: 0.85, front: 4, back: 5)).rotationEffect(.radians(roll))
                Circle().inset(by: 1.4).fill(LinearGradient(colors: [Color(white: 0.062), Color(white: 0.11), Color(red: 0.205, green: 0.205, blue: 0.24)], startPoint: .top, endPoint: .bottom))
                ForEach(lamps) { lamp in
                    // The middle is dished, so it catches each light on the far side.
                    let angle = Metal.direction(of: lamp) + roll
                    Circle().inset(by: 1.4).fill(RadialGradient(colors: [lamp.glow.color.opacity(0.58 * lamp.level), lamp.glow.color.opacity(0.18 * lamp.level), .clear],
                                                                center: .init(x: 0.5 - cos(angle) * 0.20, y: 0.5 - sin(angle) * 0.33), startRadius: 0, endRadius: 46))
                }
                .blendMode(.screen)
                Text(text).font(.system(size: text.count > 3 ? 19 : 22, weight: .bold).width(text == "OK" ? .standard : .expanded)).monospacedDigit()
                    .foregroundStyle(.white).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 8)
            }
            .frame(width: 98, height: 98)
            .scaleEffect(down ? 0.965 : 1).brightness(down ? 0.10 : 0)
            .animation(.snappy(duration: 0.12), value: down)
        }
    }
}
