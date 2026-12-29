import SwiftUI

/// All the saved TVs, and which of them the remote is controlling right now.
@MainActor
@Observable
final class Hub {
    private(set) var links: [TVLink] = []
    private(set) var chosen: Set<String> = []
    var shortcuts: [TVApp] { didSet { store(shortcuts, "shortcuts") } }
    var haptics: Bool { didSet { UserDefaults.standard.set(haptics, forKey: "haptics") } }
    var flipWheel: Bool { didSet { UserDefaults.standard.set(flipWheel, forKey: "flipWheel") } }
    /// A short message shown above the remote for a few seconds.
    private(set) var note = ""

    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored private let testing: Bool

    static let usualShortcuts = [
        TVApp(id: "netflix", title: "Netflix"), TVApp(id: "amazon", title: "Prime Video"),
        TVApp(id: "youtube.leanback.v4", title: "YouTube"), TVApp(id: "org.jellyfin.webos", title: "Jellyfin"),
    ]

    init() {
        let store = UserDefaults.standard
        func read<T: Decodable>(_ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        shortcuts = read("shortcuts") ?? Self.usualShortcuts
        haptics = store.object(forKey: "haptics") as? Bool ?? true
        flipWheel = store.bool(forKey: "flipWheel")
        if let hosts = store.string(forKey: "testTVs") {
            // Used by the build to try the app against pretend TVs.
            testing = true
            let names = ["Living Room", "Bedroom"]
            links = hosts.split(separator: ",").enumerated().map { makeLink(SavedTV(name: names[$0.offset % 2], host: String($0.element))) }
            chosen = Set(links.map(\.id))
        } else {
            testing = false
            links = (read("tvs") as [SavedTV]? ?? []).map(makeLink)
            chosen = Set(store.stringArray(forKey: "chosen") ?? []).intersection(links.map(\.id))
        }
        if chosen.isEmpty, let first = links.first { chosen = [first.id] }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        guard !testing else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private func makeLink(_ tv: SavedTV) -> TVLink {
        let link = TVLink(tv, open: WebWire.open)
        link.saved = { [weak self] _ in self?.saveTVs() }
        return link
    }

    private func saveTVs() {
        store(links.map(\.tv), "tvs")
        if !testing { UserDefaults.standard.set(Array(chosen), forKey: "chosen") }
    }

    // MARK: TVs

    var active: [TVLink] { links.filter { chosen.contains($0.id) } }

    func connect() { links.forEach { $0.start() } }
    func disconnect() { links.forEach { $0.stop() } }

    /// Adds a TV to the ones being controlled, or takes it away. One always stays chosen.
    func toggle(_ link: TVLink) {
        if chosen == [link.id] { return }
        if chosen.contains(link.id) { chosen.remove(link.id) } else { chosen.insert(link.id) }
        saveTVs()
    }

    func add(name: String, host: String, uuid: String?) {
        if let known = links.first(where: { $0.tv.host == host || (uuid != nil && $0.tv.uuid == uuid) }) {
            known.tv.host = host
            known.tv.uuid = uuid ?? known.tv.uuid
            known.restart()
            return
        }
        let link = makeLink(SavedTV(name: name, host: host, uuid: uuid))
        links.append(link)
        if links.count == 1 { chosen = [link.id] }
        saveTVs()
        link.start()
    }

    func remove(_ link: TVLink) {
        link.stop()
        links.removeAll { $0.id == link.id }
        chosen.remove(link.id)
        if chosen.isEmpty, let first = links.first { chosen = [first.id] }
        saveTVs()
    }

    // MARK: Keys

    func press(_ button: String) { send { $0.press(button) } }
    func click() { send { $0.click() } }
    func move(_ x: Int, _ y: Int) { active.forEach { $0.move(x, y) } }
    func scroll(_ steps: Int) { active.forEach { $0.scroll(steps * (flipWheel ? -10 : 10)) } }

    private func send(_ action: (TVLink) -> Void) {
        let off = active.filter { $0.state == .off || $0.state == .standby }
        active.forEach(action)
        if !off.isEmpty { say(off.map(\.tv.name).formatted(.list(type: .and)) + (off.count == 1 ? " is off" : " are off")) }
    }

    /// Any on: turn those off. All off: turn them on.
    func power() {
        let on = active.filter(\.isOn)
        if on.isEmpty { active.forEach(wake) } else { on.forEach { $0.turnOff() } }
    }

    func allOff() {
        let on = links.filter(\.isOn)
        on.forEach { $0.turnOff() }
        say(on.isEmpty ? "All TVs are already off" : "Turned off " + on.map(\.tv.name).formatted(.list(type: .and)))
    }

    private func wake(_ link: TVLink) {
        guard !link.tv.macs.isEmpty else {
            return say("Turn \(link.tv.name) on by hand once, so the app can learn how to wake it")
        }
        link.wake()
        say("Waking \(link.tv.name)")
        Task {
            while !link.isOn, Date() < link.wakingUntil {
                HomeNetwork.wake(host: link.tv.host, macs: link.tv.macs)
                try? await Task.sleep(for: .seconds(1))
            }
            if !link.isOn { say("\(link.tv.name) didn't wake. On the TV, check that Turn on via Wi-Fi is on") }
        }
    }

    /// Mutes all of them if any has sound, so two TVs never end up swapped.
    func mute() {
        let on = active.filter(\.isOn)
        let target = on.contains { !$0.muted }
        send { $0.setMuted(target) }
    }

    var muted: Bool { active.contains(where: \.isOn) && active.filter(\.isOn).allSatisfy(\.muted) }

    func launch(_ app: TVApp) {
        for link in active where link.isOn {
            if let here = link.match(app) { link.launch(here) } else { say("\(link.tv.name) doesn't have \(app.title)") }
        }
        if !active.contains(where: \.isOn) { send { _ in } }
    }

    func show(_ input: TVInput) {
        for link in active where link.isOn {
            if let here = link.inputs.first(where: { $0.id == input.id }) { link.show(here) }
        }
    }

    /// Every app on the chosen TVs, once each.
    var apps: [TVApp] {
        var seen = Set<String>()
        return active.flatMap(\.apps).filter { seen.insert($0.title.lowercased()).inserted }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var status: String {
        let on = active.filter(\.isOn)
        if active.count > 1 { return on.count == active.count ? "\(active.count) TVs" : "\(on.count) of \(active.count) TVs on" }
        guard let link = active.first else { return "" }
        switch link.state {
        case .on: return link.showing.isEmpty ? "On" : link.showing
        case .standby, .off: return Date() < link.wakingUntil ? "Waking" : "Off"
        case .connecting: return "Connecting"
        case .pairing: return "Waiting for the TV"
        case .refused: return "Not allowed yet"
        }
    }

    func say(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { note = "" }
        }
    }

    func buzz(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        if haptics { UIImpactFeedbackGenerator(style: style).impactOccurred() }
    }
}
