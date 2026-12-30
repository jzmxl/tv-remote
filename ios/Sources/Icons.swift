import SwiftUI

/// The apps' own icons, fetched from the TVs and kept on the phone, with the colours of light that each one gives.
@MainActor
@Observable
final class IconStore {
    static let shared = IconStore()

    struct Art {
        let image: UIImage
        let main: Glow
        let second: Glow
        /// The colour at the icon's edges, to fill in corners that it leaves see-through.
        let edge: Glow?
    }

    private(set) var art: [String: Art] = [:]
    @ObservationIgnored private var tried: Set<String> = []
    @ObservationIgnored private let web = URLSession(configuration: .ephemeral, delegate: HomeTrust(), delegateQueue: nil)
    @ObservationIgnored private let folder = URL.cachesDirectory.appending(path: "icons")

    /// Brings back the icons from last time, so they are there before any TV answers.
    func restore() async {
        let folder = folder
        let saved = await Task.detached { () -> [(String, Art)] in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.compactMap { file in
                guard let id = file.deletingPathExtension().lastPathComponent.removingPercentEncoding, let data = try? Data(contentsOf: file),
                      let made = Self.make(data) else { return nil }
                return (id, made)
            }
        }.value
        for (id, made) in saved where art[id] == nil { art[id] = made }
    }

    /// Fetches the icons that one TV lists. They always come from that TV's own address, whatever it calls itself.
    func load(_ paths: [String: String], from host: String) {
        for (id, path) in paths where tried.insert(host + id).inserted {
            Task {
                for base in ["http://\(host):3000", "https://\(host):3001"] {
                    guard let url = URL(string: base + path), let (data, reply) = try? await web.data(from: url),
                          (reply as? HTTPURLResponse)?.statusCode == 200 else { continue }
                    guard let made = await Task.detached(operation: { Self.make(data) }).value else { continue }
                    art[id] = made
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                        try? data.write(to: folder.appending(path: name + ".png"))
                    }
                    return
                }
            }
        }
    }

    nonisolated private static func make(_ data: Data) -> Art? {
        guard data.count < 2_000_000, let image = UIImage(data: data), let picture = image.cgImage else { return nil }
        let pixels = small(picture)
        let (main, second) = colours(in: pixels)
        return Art(image: image, main: main, second: second, edge: edge(of: pixels))
    }

    nonisolated private static let side = 32

    /// The picture at 32 by 32, as red, green, blue and how solid each point is.
    nonisolated private static func small(_ picture: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return pixels }
        page.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        return pixels
    }

    /// Nil when the middle of the edges is see-through, which means that the icon is a shape without a background.
    nonisolated private static func edge(of pixels: [UInt8]) -> Glow? {
        let spots = [(side / 2, 1), (side / 2, side - 2), (1, side / 2), (side - 2, side / 2)].map { ($0.1 * side + $0.0) * 4 }
        guard spots.allSatisfy({ pixels[$0 + 3] > 230 }) else { return nil }
        let sum = spots.reduce(Glow(r: 0, g: 0, b: 0)) { Glow(r: $0.r + Double(pixels[$1]) / 1020, g: $0.g + Double(pixels[$1 + 1]) / 1020, b: $0.b + Double(pixels[$1 + 2]) / 1020) }
        return sum
    }

    /// The two strongest colours in a picture, made bright enough to light a room.
    nonisolated private static func colours(in pixels: [UInt8]) -> (Glow, Glow) {
        let count = 24
        var weight = [Double](repeating: 0, count: count), sum = [Glow](repeating: Glow(r: 0, g: 0, b: 0), count: count)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let pixel = Glow(r: Double(pixels[index]) / 255, g: Double(pixels[index + 1]) / 255, b: Double(pixels[index + 2]) / 255)
            let (hue, saturation, value) = pixel.hsv
            let part = saturation * saturation * value
            let bin = min(Int(hue * Double(count)), count - 1)
            weight[bin] += part
            sum[bin] = Glow(r: sum[bin].r + pixel.r * part, g: sum[bin].g + pixel.g * part, b: sum[bin].b + pixel.b * part)
        }
        func bright(_ bin: Int) -> Glow {
            let mean = Glow(r: sum[bin].r / weight[bin], g: sum[bin].g / weight[bin], b: sum[bin].b / weight[bin]).hsv
            return Glow(hue: mean.hue, saturation: min(max(mean.saturation, 0.62), 0.93), value: 1)
        }
        let first = weight.indices.max { weight[$0] < weight[$1] } ?? 0
        // Black, white and grey icons give a plain, slightly blue light.
        guard weight[first] > 6 else { return (Glow(r: 0.70, g: 0.78, b: 1), Glow(r: 0.42, g: 0.50, b: 0.82)) }
        func apart(_ bin: Int) -> Int { let gap = abs(bin - first); return min(gap, count - gap) }
        let next = weight.indices.filter { apart($0) >= 3 }.max { weight[$0] < weight[$1] } ?? first
        let main = bright(first)
        if weight[next] > weight[first] * 0.06 { return (main, bright(next)) }
        return (main, .partner(of: main))
    }
}

extension Glow {
    /// The colours offered in Settings.
    static let choices: [(name: String, glow: Glow)] = [
        ("Violet", Glow(r: 0.50, g: 0.36, b: 1)), ("Blue", Glow(r: 0.06, g: 0.46, b: 1)), ("Cyan", Glow(r: 0.10, g: 0.80, b: 1)),
        ("Green", Glow(r: 0.14, g: 0.86, b: 0.44)), ("Gold", Glow(r: 1, g: 0.74, b: 0.18)), ("Orange", Glow(r: 1, g: 0.46, b: 0.12)),
        ("Red", Glow(r: 1, g: 0.14, b: 0.20)), ("Pink", Glow(r: 1, g: 0.30, b: 0.66)), ("White", Glow(r: 0.86, g: 0.90, b: 1)),
    ]

    init?(_ colour: Color) {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3), let parts = UIColor(colour).cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components, parts.count >= 3 else { return nil }
        self.init(r: min(max(parts[0], 0), 1), g: min(max(parts[1], 0), 1), b: min(max(parts[2], 0), 1))
    }

    /// A deeper neighbour, for apps that only have one colour.
    static func partner(of main: Glow) -> Glow {
        let (hue, saturation, _) = main.hsv
        return Glow(hue: (hue + 0.93).truncatingRemainder(dividingBy: 1), saturation: min(saturation + 0.1, 1), value: 0.66)
    }

    /// A light for something without an icon: what it is known for, or else a colour of its own.
    static func known(_ name: String) -> (Glow, Glow) {
        let name = name.lowercased()
        let known: [(String, Glow, Glow)] = [
            ("netflix", Glow(r: 0.96, g: 0.08, b: 0.16), Glow(r: 0.52, g: 0.02, b: 0.12)),
            ("youtube", Glow(r: 1, g: 0.13, b: 0.16), Glow(r: 0.80, g: 0.30, b: 0.28)),
            ("prime", Glow(r: 0.08, g: 0.58, b: 1), Glow(r: 0.10, g: 0.86, b: 0.92)),
            ("jellyfin", Glow(r: 0.62, g: 0.36, b: 1), Glow(r: 0.05, g: 0.66, b: 0.95)),
            ("emby", Glow(r: 0.26, g: 0.86, b: 0.40), Glow(r: 0.10, g: 0.50, b: 0.35)),
            ("disney", Glow(r: 0.10, g: 0.40, b: 1), Glow(r: 0.10, g: 0.85, b: 0.90)),
            ("iplayer", Glow(r: 1, g: 0.28, b: 0.60), Glow(r: 0.55, g: 0.20, b: 0.85)),
            ("virgin", Glow(r: 0.98, g: 0.08, b: 0.18), Glow(r: 0.55, g: 0.10, b: 0.62)),
            ("sky", Glow(r: 0.06, g: 0.40, b: 1), Glow(r: 0.36, g: 0.80, b: 1)),
            ("ps5", Glow(r: 0.10, g: 0.42, b: 1), Glow(r: 0.42, g: 0.86, b: 1)), ("playstation", Glow(r: 0.10, g: 0.42, b: 1), Glow(r: 0.42, g: 0.86, b: 1)),
            ("xbox", Glow(r: 0.20, g: 0.88, b: 0.28), Glow(r: 0.05, g: 0.50, b: 0.16)),
            ("switch", Glow(r: 1, g: 0.16, b: 0.18), Glow(r: 0.20, g: 0.70, b: 1)),
            ("spotify", Glow(r: 0.16, g: 0.90, b: 0.42), Glow(r: 0.05, g: 0.45, b: 0.30)),
            ("live tv", Glow(r: 1, g: 0.62, b: 0.18), Glow(r: 0.95, g: 0.30, b: 0.25)),
            ("hdmi", calm, Glow(r: 0.16, g: 0.70, b: 1)),
        ]
        if let match = known.first(where: { name.contains($0.0) }) { return (match.1, match.2) }
        guard !name.isEmpty else { return (calm, Glow(r: 0.16, g: 0.62, b: 1)) }
        let own = Glow(hue: Double(name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360, saturation: 0.74, value: 1)
        return (own, partner(of: own))
    }
}

/// TVs sign their own certificates, so any certificate is accepted from a home address.
final class HomeTrust: NSObject, URLSessionDelegate, Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust, HomeNetwork.isHome(space.host) else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}

/// An app's icon, or its name on a tile in its own colour.
struct AppTile: View {
    let app: TVApp
    var side: CGFloat = 64

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.25, style: .continuous)
        Group {
            if let art = Hub.shared.art(for: app) {
                ZStack {
                    if let edge = art.edge {
                        Color(.sRGB, red: edge.r, green: edge.g, blue: edge.b)
                    } else {
                        LinearGradient(colors: [art.main.mixed(with: Glow(r: 0.05, g: 0.05, b: 0.08), 0.72).color, Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
                    }
                    Image(uiImage: art.image).resizable().interpolation(.high).scaledToFill().padding(art.edge == nil ? side * 0.14 : 0)
                }
            } else {
                let (main, second) = Glow.known(app.title)
                ZStack {
                    LinearGradient(colors: [main.mixed(with: second, 0.35).color, second.mixed(with: Glow(r: 0, g: 0, b: 0.05), 0.55).color],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(app.title).font(.system(size: side * 0.21, weight: .bold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6).padding(side * 0.07)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.38), .white.opacity(0.10)], startPoint: .top, endPoint: .bottom), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.45), radius: 8, y: 6)
    }
}
