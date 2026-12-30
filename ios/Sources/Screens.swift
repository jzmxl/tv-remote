import SwiftUI

/// What a TV is showing, as far as its little screen is concerned.
enum Showing: Equatable {
    case dark, warming, plain
    case words(String)
    case channel(number: String, name: String, brand: String)
    case app(TVApp)
    case input(String)

    var isLit: Bool { self != .dark && self != .warming }
}

extension TVLink {
    var view: Showing {
        switch state {
        case .off, .standby: return Date() < wakingUntil ? .warming : .dark
        case .connecting: return .warming
        case .pairing: return .words("Choose Accept")
        case .refused: return .words("Tap to ask again")
        case .on: break
        }
        if screenOff { return .dark }
        if let box = liveBox, !box.showing.isEmpty {
            let parts = box.showing.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[0].allSatisfy(\.isNumber) { return .channel(number: parts[0], name: parts[1], brand: box.brand) }
            return .channel(number: "", name: box.showing, brand: box.brand)
        }
        if let input = inputs.first(where: { !foreground.isEmpty && $0.appID == foreground }) { return .input(input.title) }
        if let app = apps.first(where: { $0.id == foreground }) { return .app(app) }
        return .plain
    }

    /// The line under the TV's name.
    var caption: String {
        switch state {
        case .off, .standby: return Date() < wakingUntil ? "Waking" : "Off"
        case .connecting: return "Connecting"
        case .pairing: return "Choose Accept on the TV"
        case .refused: return "Tap to ask again"
        case .on: return screenOff ? "Picture off" : showing.isEmpty ? "On" : showing
        }
    }
}

// MARK: The little screen

struct Display: View {
    @Environment(Hub.self) private var hub
    let link: TVLink
    let size: CGSize
    /// With several TVs in a row there is only room for one line, and the TV's name matters most.
    private var small: Bool { size.height < 78 }
    /// The picture stays while the screen goes dark.
    @State private var last = Showing.plain

    var body: some View {
        let view = link.view, lit = view.isLit
        ZStack {
            Color.black
            picture(lit ? view : last)
                .modifier(Tube(amount: lit ? 1 : 0))
                .animation(.easeOut(duration: 0.55), value: lit)
            if view == .warming {
                Capsule().fill(.white).frame(width: size.width * 0.46, height: 1.5).shadow(color: .white, radius: 5)
                    .phaseAnimator([0.12, 0.75]) { line, strength in line.opacity(strength) } animation: { _ in .easeInOut(duration: 0.8) }
            }
            if !lit {
                VStack(spacing: size.height * (view == .warming ? 0.24 : 0.02)) {
                    Text(link.tv.name).font(.system(size: max(11, size.height * 0.15), weight: .semibold)).foregroundStyle(.white.opacity(0.86))
                    Text(link.caption).font(.system(size: max(10, size.height * 0.12), weight: .medium)).foregroundStyle(.white.opacity(0.55))
                }
                .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 7).transition(.opacity)
            }
            if view == .dark {
                Circle().fill(Look.red).frame(width: 3, height: 3).shadow(color: Look.red, radius: 3).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 5)
            }
            LinearGradient(stops: [.init(color: .white.opacity(0.13), location: 0), .init(color: .white.opacity(0.02), location: 0.40), .init(color: .clear, location: 0.41)],
                           startPoint: .topLeading, endPoint: .init(x: 0.82, y: 1.1))
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        .onChange(of: view, initial: true) { _, new in if new.isLit { last = new } }
    }

    private func picture(_ view: Showing) -> some View {
        let (main, second) = hub.light(for: view)
        return ZStack {
            Color(red: 0.035, green: 0.03, blue: 0.075)
            RadialGradient(colors: [second.color, .clear], center: .init(x: 0.86, y: 0.88), startRadius: 0, endRadius: size.width * 0.52)
            RadialGradient(colors: [main.lighter(0.14).color, main.color.opacity(0.55), .clear], center: .init(x: 0.26, y: 0.14), startRadius: 0, endRadius: size.width * 0.60)
            content(view)
            if hub.chosen.contains(link.id), !hub.typed.isEmpty { corner(Text(hub.typed).font(.system(size: size.height * 0.27, weight: .bold).width(.expanded)).monospacedDigit(), .topTrailing) }
            corner(HStack(spacing: 5) {
                // With nothing else to show, the name goes in the middle instead.
                if view != .plain && !small { Text(link.tv.name).font(.system(size: max(10, size.height * 0.115), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7) }
                if link.muted { Image(systemName: "speaker.slash.fill").font(.system(size: size.height * 0.11, weight: .bold)) }
            }, .topLeading)
        }
        .foregroundStyle(.white)
    }

    private func corner(_ what: some View, _ place: Alignment) -> some View {
        what.shadow(color: .black.opacity(0.6), radius: 3).padding(size.height * 0.08).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place)
    }

    @ViewBuilder
    private func content(_ view: Showing) -> some View {
        switch view {
        case .app(let app):
            VStack(spacing: size.height * 0.05) {
                AppTile(app: app, side: size.height * 0.42)
                Text(small ? link.tv.name : app.title).font(.system(size: max(9, size.height * 0.105), weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).shadow(color: .black.opacity(0.5), radius: 3)
            }
            .padding(.horizontal, 6).offset(y: small ? 0 : size.height * 0.07)
        case .channel(let number, let name, _):
            HStack(alignment: .firstTextBaseline, spacing: size.height * 0.08) {
                if !number.isEmpty { Text(number).font(.system(size: size.height * 0.25, weight: .bold).width(.expanded)) }
                Text(small ? link.tv.name : name).font(.system(size: max(9, size.height * 0.125), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, size.height * 0.11).padding(.bottom, size.height * 0.07).padding(.top, size.height * 0.22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.70), location: 0.55)], startPoint: .top, endPoint: .bottom))
            .frame(maxHeight: .infinity, alignment: .bottom)
        case .input(let title):
            VStack(spacing: size.height * 0.06) {
                Image(systemName: Self.symbol(for: title)).font(.system(size: size.height * 0.30, weight: .semibold))
                Text(small ? link.tv.name : title).font(.system(size: max(9, size.height * 0.13), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2).padding(.horizontal, 6).offset(y: small ? 0 : size.height * 0.05)
        case .words(let words):
            Text(words).font(.system(size: size.height * 0.15, weight: .semibold)).multilineTextAlignment(.center).padding(8)
        default:
            Text(link.tv.name).font(.system(size: max(13, size.height * 0.18), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 8)
        }
    }

    static func symbol(for input: String) -> String {
        let name = input.lowercased()
        let known = [("ps", "gamecontroller.fill"), ("playstation", "gamecontroller.fill"), ("xbox", "gamecontroller.fill"), ("switch", "gamecontroller.fill"),
                     ("game", "gamecontroller.fill"), ("sky", "play.tv.fill"), ("virgin", "play.tv.fill"), ("tivo", "play.tv.fill"), ("live tv", "play.tv.fill"),
                     ("apple", "appletv.fill"), ("fire", "flame.fill"), ("pc", "desktopcomputer"), ("mac", "laptopcomputer"), ("sound", "hifispeaker.fill"), ("nvidia", "play.tv.fill")]
        return known.first { name.contains($0.0) }?.1 ?? "cable.connector"
    }
}

/// A screen coming on and going off the way old televisions did: a bright line that opens up.
struct Tube: ViewModifier, Animatable {
    var amount: Double
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        let wide = min(1, amount / 0.42), tall = amount < 0.42 ? 0.014 : 0.014 + (amount - 0.42) / 0.58 * 0.986
        content
            .overlay(Color.white.opacity(pow(max(0, 1 - amount), 1.4)))
            .scaleEffect(x: wide, y: tall)
            .opacity(amount < 0.02 ? 0 : 1)
    }
}

// MARK: The TVs on their shelf

struct TVs: View {
    @Environment(Hub.self) private var hub
    let settings: (TVLink) -> Void

    var body: some View {
        let spots = hub.spots
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(hub.links, spots)), id: \.0.id) { link, spot in reflection(link, spot) }
            shelf
            ForEach(Array(zip(hub.links, spots)), id: \.0.id) { link, spot in
                TVSet(link: link, size: spot.size, lean: spot.midX < 219 ? 1 : -1, settings: settings)
                    .position(x: spot.midX, y: spot.midY + 3)
            }
        }
    }

    private var shelf: some View {
        let lamps = hub.lamps.filter { $0.width > 0 }
        return Rectangle().fill(LinearGradient(
            stops: [.init(color: .clear, location: 0)] + lamps.map { .init(color: $0.level > 0 ? $0.glow.lighter(0.55).color.opacity(0.8) : .white.opacity(0.12), location: $0.x / Stage.size.width) }
                + [.init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .frame(width: Stage.size.width, height: 0.7).position(x: Stage.size.width / 2, y: Stage.shelf)
            .animation(.smooth(duration: 0.6), value: lamps)
    }

    /// The shelf is polished, so each picture shows in it upside down.
    private func reflection(_ link: TVLink, _ spot: CGRect) -> some View {
        let on = hub.chosen.contains(link.id)
        return Display(link: link, size: spot.size)
            .scaleEffect(y: -1).padding(.horizontal, 30).padding(.bottom, 30).blur(radius: 10).saturation(1.2)
            .mask(LinearGradient(colors: [.black, .black.opacity(0.35), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.82)))
            .opacity(on ? 0.50 : 0.05)
            .animation(.smooth(duration: 0.5), value: on)
            .position(x: spot.midX, y: Stage.shelf + spot.height / 2 + 15)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct TVSet: View {
    @Environment(Hub.self) private var hub
    let link: TVLink
    let size: CGSize
    let lean: Double
    let settings: (TVLink) -> Void

    var body: some View {
        let on = hub.chosen.contains(link.id)
        Button {
            hub.buzz(.soft)
            if link.state == .refused { link.restart() } else { withAnimation(.bouncy(duration: 0.55, extraBounce: 0.06)) { hub.toggle(link) } }
        } label: {
            VStack(spacing: 0) {
                Display(link: link, size: CGSize(width: size.width - 6, height: size.height - 8))
                    .padding(.top, 3).padding(.bottom, 5).padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.black))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
                Stand().fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size.width * 0.34, height: 6)
            }
            .brightness(on ? 0 : -0.06).saturation(on ? 1 : 0.55).opacity(on ? 1 : 0.72)
            .rotation3DEffect(.degrees(on ? 0 : 32 * lean), axis: (0, 1, 0), anchor: .bottom, perspective: 0.62)
            .scaleEffect(on ? 1 : 0.84, anchor: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(SinkStyle())
        .contextMenu {
            Button(link.isOn ? "Turn off" : "Turn on", systemImage: "power") { if link.isOn { link.turnOff() } else { hub.wake(link) } }
            if link.isOn {
                Button(link.screenOff ? "Picture on" : "Picture off, sound on", systemImage: link.screenOff ? "sun.max" : "moon") {
                    Task { _ = await link.setScreen(off: !link.screenOff) }
                }
                Button("The TV's own settings", systemImage: "gearshape") { link.press("MENU") }
            }
            Button("Settings for \(link.tv.name)", systemImage: "slider.horizontal.3") { settings(link) }
        }
        .accessibilityLabel(link.tv.name)
        .accessibilityValue(link.caption)
        .accessibilityHint(on ? "The keys go to this TV" : "Tap to control this TV too")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct Stand: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.width * 0.12, y: 0))
            path.addLine(to: CGPoint(x: rect.width * 0.88, y: 0))
            path.addLine(to: CGPoint(x: rect.width, y: rect.height))
            path.addLine(to: CGPoint(x: 0, y: rect.height))
            path.closeSubpath()
        }
    }
}

/// Power for the TVs, and for a Sky or Virgin box that is on one of them.
struct PowerRow: View {
    @Environment(Hub.self) private var hub

    var body: some View {
        HStack(spacing: 8) {
            key("Power", hub.active.count > 1 ? "TVs" : "TV", on: hub.active.contains(where: \.isOn)) { hub.power() }
            ForEach(hub.boxes) { box in
                key(box.brand + " box power", box.brand, on: box.state == .on, dim: box.state == .away) { hub.toggle(box) }
                    .accessibilityValue(box.state == .on ? "On" : box.state == .asleep ? "Asleep" : "Not answering")
            }
            if hub.links.count > 1 { key("Turn all TVs off", "All off", on: false) { hub.allOff() } }
        }
        .frame(width: 404)
        .position(x: 220, y: 171)
    }

    private func key(_ name: String, _ word: String, on: Bool, dim: Bool = false, _ action: @escaping () -> Void) -> some View {
        Key(name: name, instant: false, action: action) {
            HStack(spacing: 7) {
                Image(systemName: "power").font(.system(size: 18, weight: .bold)).foregroundStyle(on ? Look.red : Look.mark)
                Text(word).font(.system(size: 15, weight: .semibold)).foregroundStyle(Look.mark).lineLimit(1).fixedSize()
            }
            .opacity(dim ? 0.5 : 1).padding(.horizontal, 15).frame(height: 52).lit(Capsule())
        }
    }
}
