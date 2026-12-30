import CoreMotion
import SwiftUI

/// A colour of light, kept as plain numbers so that lights can be mixed and faded.
struct Glow: Codable, Equatable, Sendable {
    var r: Double, g: Double, b: Double

    static let white = Glow(r: 1, g: 1, b: 1)
    /// A TV that is on without saying what it shows.
    static let calm = Glow(r: 0.48, g: 0.40, b: 1.0)
    /// What little light there is with every TV off.
    static let night = Glow(r: 0.62, g: 0.68, b: 0.92)

    var color: Color { Color(.displayP3, red: r, green: g, blue: b) }

    func mixed(with other: Glow, _ amount: Double) -> Glow {
        Glow(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount, b: b + (other.b - b) * amount)
    }

    func lighter(_ amount: Double) -> Glow { mixed(with: .white, amount) }

    init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b) = (r, g, b) }

    /// Hue goes round from 0 to 1.
    init(hue: Double, saturation: Double, value: Double) {
        func part(_ n: Double) -> Double {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return value - value * saturation * max(0, min(k, 4 - k, 1))
        }
        self.init(r: part(5), g: part(3), b: part(1))
    }

    var hsv: (hue: Double, saturation: Double, value: Double) {
        let top = max(r, g, b), low = min(r, g, b), gap = top - low
        guard gap > 0.0001 else { return (0, 0, top) }
        let turn = top == r ? (g - b) / gap : top == g ? (b - r) / gap + 2 : (r - g) / gap + 4
        return ((turn / 6 + 1).truncatingRemainder(dividingBy: 1), gap / top, top)
    }
}

/// One TV's light: where it stands above the remote, and what it gives off.
struct Lamp: Equatable, Identifiable, Sendable {
    let id: String
    var x: Double
    /// How wide its TV is. Nothing for the light of a chosen colour with every TV off.
    var width = 0.0
    var glow: Glow
    var second: Glow
    /// 0 for a TV that is off or turned away.
    var level: Double

    static let height = 68.0
}

extension [Lamp] {
    var lit: [Lamp] { filter { $0.level > 0.01 } }

    /// The light that reaches a point on the remote, and how strong it is there.
    func light(at point: CGPoint) -> (glow: Glow, strength: Double) {
        var sum = Glow(r: 0, g: 0, b: 0), total = 0.0
        for lamp in lit {
            let far = hypot(point.x - lamp.x, (point.y - Lamp.height) * 0.8)
            let part = lamp.level / (1 + pow(far / 210, 2))
            sum = Glow(r: sum.r + lamp.glow.r * part, g: sum.g + lamp.glow.g * part, b: sum.b + lamp.glow.b * part)
            total += part
        }
        guard total > 0.001 else { return (.night, 0.16) }
        return (Glow(r: sum.r / total, g: sum.g / total, b: sum.b / total).lighter(0.3), Swift.min(1, total))
    }

    var numbers: LampNumbers {
        get { LampNumbers(flatMap { [$0.x, $0.width, $0.glow.r, $0.glow.g, $0.glow.b, $0.second.r, $0.second.g, $0.second.b, $0.level] }) }
        set {
            for index in indices where newValue.values.count >= (index + 1) * 9 {
                let v = newValue.values[(index * 9)..<(index * 9 + 9)].map { $0 }
                self[index].x = v[0]
                self[index].width = v[1]
                self[index].glow = Glow(r: v[2], g: v[3], b: v[4])
                self[index].second = Glow(r: v[5], g: v[6], b: v[7])
                self[index].level = v[8]
            }
        }
    }
}

/// Lets SwiftUI fade every lamp from one colour to the next.
struct LampNumbers: VectorArithmetic, Sendable {
    var values: [Double]
    init(_ values: [Double]) { self.values = values }

    static var zero: LampNumbers { LampNumbers([]) }
    static func + (a: LampNumbers, b: LampNumbers) -> LampNumbers { join(a, b, +) }
    static func - (a: LampNumbers, b: LampNumbers) -> LampNumbers { join(a, b, -) }
    mutating func scale(by amount: Double) { values = values.map { $0 * amount } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    private static func join(_ a: LampNumbers, _ b: LampNumbers, _ how: (Double, Double) -> Double) -> LampNumbers {
        LampNumbers((0..<max(a.values.count, b.values.count)).map {
            how($0 < a.values.count ? a.values[$0] : 0, $0 < b.values.count ? b.values[$0] : 0)
        })
    }
}

// MARK: The room

/// The dark room behind everything: each TV's light on the wall, and where it falls below.
struct RoomLight: View, Animatable {
    var lamps: [Lamp]
    /// Each key press makes the TVs flare for a moment, as a sign that it was sent.
    let pulse: Int

    var animatableData: LampNumbers {
        get { lamps.numbers }
        set { lamps.numbers = newValue }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(lamps) { lamp in
                let light = lamp.glow.color
                // Each side of the wall takes the colour of that side of the picture.
                let both = LinearGradient(colors: [light, lamp.glow.mixed(with: lamp.second, 0.35).color, lamp.second.color], startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 26).fill(both)
                    .frame(width: lamp.width + 18, height: lamp.width * 9 / 16 + 20)
                    .blur(radius: 22)
                    .keyframeAnimator(initialValue: 0.0, trigger: pulse) { glow, extra in
                        glow.opacity(lamp.width > 1 ? min(1, (0.80 + extra) * lamp.level) : 0)
                    } keyframes: { _ in
                        LinearKeyframe(0.20, duration: 0.05)
                        CubicKeyframe(0, duration: 0.40)
                    }
                    .position(x: lamp.x, y: Stage.shelf - 6 - lamp.width * 9 / 32)
                Ellipse().fill(both)
                    .frame(width: max(lamp.width, 190) * 1.6, height: 210)
                    .blur(radius: 62).opacity(0.46 * lamp.level)
                    .position(x: lamp.x, y: Lamp.height + 6)
                EllipticalGradient(stops: [.init(color: light.opacity(0.40), location: 0), .init(color: light.opacity(0.17), location: 0.45), .init(color: light.opacity(0.045), location: 0.75), .init(color: .clear, location: 1)],
                                   center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                    .frame(width: 440, height: 760)
                    .mask(alignment: .bottom) { Rectangle().frame(height: 380) }
                    .opacity(0.8 * lamp.level)
                    .position(x: lamp.x, y: Stage.shelf)
            }
            .blendMode(.screen)
        }
        .frame(width: Stage.size.width, height: Stage.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A little grain, so that dark gradients stay smooth on the phone's screen.
struct Grain: View {
    private static let tile: UIImage = {
        let side = 256
        let bytes = (0..<side * side).map { _ in UInt8.random(in: 84...172) }
        guard let source = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: [], provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return UIImage() }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }()

    var body: some View {
        Image(uiImage: Self.tile).resizable(resizingMode: .tile).opacity(0.22).blendMode(.overlay)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: Metal

/// How metal turned on a lathe looks under the TVs: a bright wedge towards each light, and a weaker one opposite.
enum Metal {
    /// The TVs stand well above the dial, so their directions are spread a little to keep two lights apart.
    static func direction(of lamp: Lamp) -> Double {
        let straight = atan2(Lamp.height - Dial.centre.y, lamp.x - Dial.centre.x)
        return -.pi / 2 + (straight + .pi / 2) * 1.75
    }

    static func colour(at angle: Double, lamps: [Lamp], base: Double, shine: Double, front: Double, back: Double) -> Glow {
        let sky = base + (0.5 + 0.5 * cos((angle + .pi / 2) * 2)) * 0.035
        var out = Glow(r: sky, g: sky, b: sky * 1.14)
        for lamp in lamps {
            let facing = cos(angle - direction(of: lamp))
            let part = (pow(max(0, facing), front) + pow(max(0, -facing), back) * 0.36) * shine * lamp.level
            out = Glow(r: out.r + (lamp.glow.r * 0.82 + 0.18) * part, g: out.g + (lamp.glow.g * 0.82 + 0.18) * part, b: out.b + (lamp.glow.b * 0.82 + 0.18) * part)
        }
        return Glow(r: min(out.r, 1), g: min(out.g, 1), b: min(out.b, 1))
    }

    static func sheen(_ lamps: [Lamp], base: Double, shine: Double, front: Double, back: Double) -> AngularGradient {
        let stops = (0...96).map { step -> Gradient.Stop in
            let part = Double(step) / 96
            return .init(color: colour(at: part * 2 * .pi, lamps: lamps, base: base, shine: shine, front: front, back: back).color, location: part)
        }
        return AngularGradient(stops: stops, center: .center)
    }
}

/// Which way the phone leans, so that the metal glints as it moves.
@MainActor
@Observable
final class Tilt {
    static let shared = Tilt()
    private(set) var roll = 0.0
    @ObservationIgnored private let sensor = CMMotionManager()

    func start() {
        guard sensor.isDeviceMotionAvailable, !sensor.isDeviceMotionActive, !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        sensor.deviceMotionUpdateInterval = 1 / 30
        sensor.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let lean = motion?.gravity.x else { return }
            MainActor.assumeIsolated { self?.lean(lean) }
        }
    }

    func stop() { sensor.stopDeviceMotionUpdates() }

    /// The lights stay where they are in the room, so on the metal they move against the phone.
    private func lean(_ x: Double) {
        let next = roll + (-asin(min(max(x, -0.6), 0.6)) - roll) * 0.18
        if abs(next - roll) > 0.004 { roll = next }
    }
}

// MARK: Glass keys

/// Clear glass that picks up the TVs' light, depending on where the key is.
struct LitGlass<S: InsettableShape>: ViewModifier {
    @Environment(Hub.self) private var hub
    let shape: S
    var touch = true
    @State private var place = CGPoint(x: 220, y: 420)

    func body(content: Content) -> some View {
        let light = hub.lamps.light(at: place), glow = light.glow.color
        content
            .background {
                shape.fill(EllipticalGradient(colors: [glow.opacity(0.06 + 0.40 * light.strength), .clear], center: .init(x: 0.5, y: -0.08),
                                              startRadiusFraction: 0, endRadiusFraction: 0.78))
            }
            .glassEffect(touch ? .regular.interactive() : .regular, in: shape)
            .overlay {
                shape.strokeBorder(LinearGradient(stops: [
                    .init(color: glow.opacity(0.32 + 0.60 * light.strength), location: 0), .init(color: .white.opacity(0.10), location: 0.38),
                    .init(color: .white.opacity(0.04), location: 0.72), .init(color: .white.opacity(0.18), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false)
            }
            .animation(.smooth(duration: 0.6), value: hub.lamps)
            .onGeometryChange(for: CGPoint.self) { space in
                let frame = space.frame(in: .named(Stage.space))
                return CGPoint(x: frame.midX, y: frame.minY)
            } action: { place = $0 }
    }
}

extension View {
    func lit<S: InsettableShape>(_ shape: S, touch: Bool = true) -> some View { modifier(LitGlass(shape: shape, touch: touch)) }
}
