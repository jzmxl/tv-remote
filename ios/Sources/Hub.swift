import SwiftUI

/// All the saved TVs, and which of them the remote is controlling right now.
@MainActor
@Observable
final class Hub {
    static let shared = Hub()

    private(set) var links: [TVLink] = []
    let virgin: VirginAccount
    private(set) var chosen: Set<String> = []
    var shortcuts: [TVApp] { didSet { store(shortcuts, "shortcuts") } }
    var haptics: Bool { didSet { UserDefaults.standard.set(haptics, forKey: "haptics") } }
    private(set) var scenes: [TVScene] = []
    private(set) var running: String?
    /// The iPhone's volume buttons change the TV's volume.
    var volumeButtons: Bool { didSet { UserDefaults.standard.set(volumeButtons, forKey: "volumeButtons"); updateVolumeButtons() } }
    /// The app's colour. Nil takes it from whatever the TVs are showing.
    var colour: Glow? { didSet { store(colour, "colour") } }
    var flipWheel: Bool { didSet { UserDefaults.standard.set(flipWheel, forKey: "flipWheel") } }
    /// A short message shown above the remote for a few seconds.
    private(set) var note = ""
    /// The channel number being typed, shown on the TVs' little screens.
    private(set) var typed = ""
    /// Goes up with every key press.
    var pulse = 0

    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored private var typedTask: Task<Void, Never>?
    @ObservationIgnored private let testing: Bool
    @ObservationIgnored private let buttons = VolumeButtons()
    @ObservationIgnored private var inFront = false
    @ObservationIgnored private var busy = 0

    static let usualShortcuts = [
        TVApp(id: "netflix", title: "Netflix"), TVApp(id: "amazon", title: "Prime Video"),
        TVApp(id: "youtube.leanback.v4", title: "YouTube"), TVApp(id: "org.jellyfin.webos", title: "Jellyfin"),
    ]

    private init() {
        let store = UserDefaults.standard
        func read<T: Decodable>(_ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        shortcuts = read("shortcuts") ?? Self.usualShortcuts
        haptics = store.object(forKey: "haptics") as? Bool ?? true
        flipWheel = store.bool(forKey: "flipWheel")
        colour = store.string(forKey: "testColour").flatMap { name in Glow.choices.first { $0.name == name }?.glow } ?? (store.string(forKey: "testTVs") == nil ? read("colour") : nil)
        if let address = store.string(forKey: "testVirgin").flatMap(URL.init(string:)) {
            virgin = VirginAccount(home: address, store: VirginStore.memory(), open: WebWire.open)
        } else {
            virgin = VirginAccount(store: VirginStore.keychain, open: WebWire.open)
        }
        volumeButtons = store.object(forKey: "volumeButtons") as? Bool ?? true
        if let hosts = store.string(forKey: "testTVs") {
            // Used by the build to try the app against pretend TVs.
            testing = true
            let names = ["Living Room", "Bedroom", "OLED55G26LA"]
            links = hosts.split(separator: ",").enumerated().map { makeLink(SavedTV(name: names[$0.offset % 3], host: String($0.element))) }
            chosen = Set(links.prefix(store.object(forKey: "testChosen") as? Int ?? Int(store.string(forKey: "testChosen") ?? "") ?? 9).map(\.id))
            if let box = store.string(forKey: "testSky") { links.last?.tv.sky = SavedBox(id: box, input: "com.webos.app.hdmi2") }
        } else {
            testing = false
            links = (read("tvs") as [SavedTV]? ?? []).map(makeLink)
            chosen = Set(store.stringArray(forKey: "chosen") ?? []).intersection(links.map(\.id))
        }
        if chosen.isEmpty, let first = links.first { chosen = [first.id] }
        if !testing, let saved: [TVScene] = read("scenes") { scenes = saved } else { addFirstScenes() }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        guard !testing else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private func makeLink(_ tv: SavedTV) -> TVLink {
        let link = TVLink(tv, open: PlainWire.open)
        link.virgin = virgin
        link.saved = { [weak self] _ in self?.saveTVs() }
        link.listed = { [weak link] in if let link { IconStore.shared.load(link.icons, from: link.tv.host) } }
        return link
    }

    private func saveTVs() {
        store(links.map(\.tv), "tvs")
        if !testing { UserDefaults.standard.set(Array(chosen), forKey: "chosen") }
    }

    // MARK: TVs

    var active: [TVLink] { links.filter { chosen.contains($0.id) } }

    func connect() {
        inFront = true
        links.forEach { $0.start() }
        virgin.start()
        updateVolumeButtons()
    }

    func disconnect() {
        inFront = false
        updateVolumeButtons()
        links.forEach { $0.stop() }
        virgin.stop()
        // Siri asks for these while the TVs aren't connected.
        store(knownApps, "knownApps")
        TVShortcuts.updateAppShortcutParameters()
    }

    func updateVolumeButtons() {
        if inFront && volumeButtons && !links.isEmpty {
            buttons.start { [weak self] up in self?.press(up ? "VOLUMEUP" : "VOLUMEDOWN") }
        } else {
            buttons.stop()
        }
    }

    /// The microphone needs the phone's sound to itself for a moment.
    func pauseVolumeButtons() { buttons.stop() }

    /// Turns a TV to face you, or away. One always faces you, so turning the last one away brings the next one round.
    func toggle(_ link: TVLink) {
        if chosen == [link.id] {
            guard links.count > 1, let index = links.firstIndex(where: { $0.id == link.id }) else { return }
            chosen = [links[(index + 1) % links.count].id]
        } else if chosen.contains(link.id) {
            chosen.remove(link.id)
        } else {
            chosen.insert(link.id)
        }
        saveTVs()
    }

    // MARK: Light

    /// What each TV gives off. Only the ones that are on and facing you light the room.
    var lamps: [Lamp] {
        let all = zip(links, spots).map { link, spot in
            let (main, second) = tone(for: link.view)
            return Lamp(id: link.id, x: spot.midX, width: spot.width, glow: main, second: second, level: link.view.isLit && chosen.contains(link.id) ? 1 : 0)
        }
        // A chosen colour stays, faintly, with every TV off.
        guard let colour else { return all }
        return all + [Lamp(id: "room", x: 220, glow: colour, second: .partner(of: colour), level: all.lit.isEmpty ? 0.40 : 0)]
    }

    /// Where each TV stands on the stage.
    var spots: [CGRect] { Stage.screens(links.map { chosen.contains($0.id) }) }

    /// The colour that a TV gives the keys: the chosen one, or the TV's own.
    func tone(for view: Showing) -> (Glow, Glow) { colour.map { ($0, .partner(of: $0)) } ?? light(for: view) }

    /// For links and buttons on sheets, and for switches. Sheets keep one colour whatever is on.
    var tint: Color { colour?.lighter(0.42).color ?? Look.tint }
    var on: Color { colour?.color ?? Look.on }

    func light(for view: Showing) -> (Glow, Glow) {
        switch view {
        case .app(let app): art(for: app).map { ($0.main, $0.second) } ?? Glow.known(app.title)
        case .input(let title): Glow.known(title)
        case .channel(_, _, let brand): Glow.known(brand)
        default: Glow.known("")
        }
    }

    func art(for app: TVApp) -> IconStore.Art? {
        let store = IconStore.shared.art
        if let art = store[app.id] { return art }
        // The same app can have another id on another TV.
        return links.lazy.flatMap(\.apps).first { store[$0.id] != nil && $0.title.caseInsensitiveCompare(app.title) == .orderedSame }.flatMap { store[$0.id] }
    }

    /// The light in the room, pale enough to write with.
    var accent: Color { lamps.light(at: CGPoint(x: 220, y: 300)).glow.lighter(0.35).color }

    /// The volume of each TV being controlled.
    var levels: [Int] { active.filter(\.isOn).compactMap(\.volume) }

    /// Pairs up the box and the TV by themselves when there is only one way to do it.
    func assignBox() {
        guard virgin.boxes.count == 1, !links.contains(where: { $0.tv.virgin != nil }) else { return }
        let plugged = links.filter { $0.input(named: "virgin") != nil }
        if plugged.count == 1 { plugged[0].tv.virgin = SavedBox(id: virgin.boxes[0].id, input: plugged[0].input(named: "virgin")?.appID) }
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
        if scenes.isEmpty { addFirstScenes() }
        updateVolumeButtons()
        link.start()
    }

    func remove(_ link: TVLink) {
        link.stop()
        links.removeAll { $0.id == link.id }
        chosen.remove(link.id)
        if chosen.isEmpty, let first = links.first { chosen = [first.id] }
        saveTVs()
    }

    // MARK: Volume knob

    @ObservationIgnored private var aims: [String: Int] = [:]
    @ObservationIgnored private var lastTurn = Date.distantPast

    /// Whether any TV can still go this way. Nil means that they are all off.
    func canTurn(up: Bool) -> Bool? {
        let on = active.filter(\.isOn)
        guard !on.isEmpty else { return nil }
        // While turning, count ahead of the TVs' answers. After a pause, believe the TVs again.
        if Date().timeIntervalSince(lastTurn) > 0.5 { aims = [:] }
        return on.contains { hasRoom($0, up: up) }
    }

    func turnVolume(up: Bool) {
        lastTurn = Date()
        for link in active where link.isOn && hasRoom(link, up: up) {
            link.press(up ? "VOLUMEUP" : "VOLUMEDOWN")
            if let now = aims[link.id] ?? link.volume { aims[link.id] = now + (up ? 1 : -1) }
        }
    }

    private func hasRoom(_ link: TVLink, up: Bool) -> Bool {
        guard let top = link.loudest, let now = aims[link.id] ?? link.volume else { return true }
        return up ? now < top : now > 0
    }

    // MARK: Boxes

    /// A Sky or Virgin box that can be turned on or off, whatever its TV is doing.
    struct Box: Identifiable {
        enum State { case on, asleep, away }
        let id: String
        let brand: String
        let state: State
        let press: @MainActor () -> Void
    }

    func boxes(on link: TVLink) -> [Box] {
        var all: [Box] = []
        if let sky = link.sky {
            all.append(Box(id: "sky" + sky.host, brand: "Sky", state: sky.power == .on ? .on : sky.power == .standby ? .asleep : .away) { sky.press(0) })
        }
        if let set = link.tv.virgin {
            let power = virgin.state == .ready ? virgin.box(set.id)?.power : nil
            all.append(Box(id: "virgin" + set.id, brand: "Virgin", state: power == .on ? .on : power == .standby ? .asleep : .away) { [virgin] in virgin.press("Power", on: set.id) })
        }
        return all
    }

    /// The boxes on the TVs being controlled, once each.
    var boxes: [Box] {
        var seen = Set<String>()
        return active.flatMap { boxes(on: $0) }.filter { seen.insert($0.id).inserted }
    }

    func toggle(_ box: Box) {
        switch box.state {
        case .away: say("The \(box.brand) box isn't answering. If it's fully off, press the button on the box once")
        case .asleep: box.press(); say("Turning the \(box.brand) box on")
        case .on: box.press(); say("Turning the \(box.brand) box off")
        }
    }

    // MARK: Keys

    func press(_ button: String) {
        send { $0.press(button) }
        guard button.count == 1, button.first?.isNumber == true else { return }
        typed = String((typed + button).suffix(4))
        typedTask?.cancel()
        typedTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { typed = "" }
        }
    }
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

    func wake(_ link: TVLink) {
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

    /// The make of box that the keys go to: "Virgin", "Sky", or "Box" when the TVs have different ones.
    var boxBrand: String? {
        let brands = Set(active.compactMap { $0.liveBox?.brand })
        return brands.count > 1 ? "Box" : brands.first
    }

    var status: String {
        let on = active.filter(\.isOn)
        if active.count == 1, let showing = active[0].liveBox?.showing, !showing.isEmpty { return showing }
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

    /// Every app seen on any TV, for Siri.
    var knownApps: [TVApp] {
        var seen = Set<String>()
        let saved = UserDefaults.standard.data(forKey: "knownApps").flatMap { try? JSONDecoder().decode([TVApp].self, from: $0) } ?? []
        return (shortcuts + links.flatMap(\.apps) + saved).filter { seen.insert($0.title.lowercased()).inserted }
    }

    // MARK: Scenes

    private func addFirstScenes() {
        guard let first = links.first else { return }
        scenes = [
            TVScene(name: "Film night", steps: [.init(id: first.id, power: .on, app: Self.usualShortcuts[3], volume: 20)]),
            TVScene(name: "Bedtime", steps: links.map { .init(id: $0.id, power: .off) }),
        ]
    }

    func save(_ scene: TVScene) {
        if let index = scenes.firstIndex(where: { $0.id == scene.id }) { scenes[index] = scene } else { scenes.append(scene) }
        store(scenes, "scenes")
        TVShortcuts.updateAppShortcutParameters()
    }

    func delete(_ scene: TVScene) {
        scenes.removeAll { $0.id == scene.id }
        store(scenes, "scenes")
        TVShortcuts.updateAppShortcutParameters()
    }

    func summary(_ scene: TVScene) -> String { scene.summary { id in links.first { $0.id == id }?.tv.name } }

    @discardableResult
    func run(_ scene: TVScene) async -> [String] {
        running = scene.id
        let problems = await scene.run(on: links) { [weak self] in self?.wake($0) }
        if running == scene.id { running = nil }
        if !problems.isEmpty { say(problems.joined(separator: ". ")) }
        return problems
    }

    // MARK: Sending things

    func sendMessage(_ text: String) {
        active.filter(\.isOn).forEach { $0.say(text) }
        send { _ in }
    }

    func openYouTube(_ video: String) {
        for link in active where link.isOn && !link.openYouTube(video) { say("\(link.tv.name) doesn't have YouTube") }
        send { _ in }
    }

    func share(_ item: MediaServer.Item, inBrowser: Bool = false) async {
        let on = active.filter(\.isOn)
        guard !on.isEmpty else { return send { _ in } }
        guard let place = await MediaServer.shared.share(item) else { return say("Connect this iPhone to your Wi-Fi first") }
        for link in on {
            if inBrowser { link.open(page: place.page) } else { await link.open(media: place.media, page: place.page, type: item.type, title: "Photo") }
        }
    }

    // MARK: Siri, Shortcuts, widgets and Control Centre

    /// Does one thing, connecting first if the app isn't open, and says what happened.
    func perform(_ command: TVCommand) async throws -> String {
        guard !links.isEmpty else { throw TVProblem(text: "Add a TV in TV Remote first") }
        busy += 1
        links.forEach { $0.start() }
        if case .scene = command { virgin.start() }
        let result: Result<String, Error>
        do { result = .success(try await carryOut(command)) } catch { result = .failure(error) }
        // Give the last command time to leave the phone.
        if !inFront { try? await Task.sleep(for: .milliseconds(500)) }
        busy -= 1
        if !inFront && busy == 0 { links.forEach { $0.stop() }; virgin.stop() }
        return try result.get()
    }

    private func carryOut(_ command: TVCommand) async throws -> String {
        func names(_ some: [TVLink]) -> String { some.map(\.tv.name).formatted(.list(type: .and)) }
        func find(_ which: String?) throws -> [TVLink] {
            guard let which else { return active }
            guard let link = links.first(where: { $0.id == which || $0.tv.name.caseInsensitiveCompare(which) == .orderedSame }) else {
                throw TVProblem(text: "There's no TV called \(which)")
            }
            return [link]
        }
        func ready(_ some: [TVLink]) async -> [TVLink] {
            _ = await TVScene.wait(5) { some.allSatisfy { $0.isOn || $0.state == .standby || $0.state == .refused } }
            return some.filter(\.isOn)
        }
        func on(_ which: String?) async throws -> [TVLink] {
            let some = try find(which), able = await ready(some)
            if able.isEmpty { throw TVProblem(text: names(some) + (some.count == 1 ? " is off" : " are off")) }
            return able
        }
        func turnOn(_ some: [TVLink]) async throws -> String {
            some.forEach(wake)
            guard await TVScene.wait(20, until: { some.allSatisfy(\.isOn) }) else {
                throw TVProblem(text: names(some.filter { !$0.isOn }) + " didn't turn on")
            }
            return "Turned on " + names(some)
        }

        switch command {
        case .allOff:
            let some = await ready(links)
            some.forEach { $0.turnOff() }
            return some.isEmpty ? "All TVs are already off" : "Turned off " + names(some)
        case .turnOff(let which):
            let some = try await on(which)
            some.forEach { $0.turnOff() }
            return "Turned off " + names(some)
        case .turnOn(let which):
            let some = try find(which)
            if await ready(some).count == some.count { return names(some) + " is already on" }
            return try await turnOn(some)
        case .togglePower(let which):
            let some = try find(which), able = await ready(some)
            if able.isEmpty { return try await turnOn(some) }
            able.forEach { $0.turnOff() }
            return "Turned off " + names(able)
        case .mute(let which):
            let some = try await on(which)
            _ = await TVScene.wait(2) { some.allSatisfy { $0.volume != nil } }
            let quiet = some.contains { !$0.muted }
            some.forEach { $0.setMuted(quiet) }
            return (quiet ? "Muted " : "Unmuted ") + names(some)
        case .volume(let level, let which):
            let some = try await on(which)
            some.forEach { $0.setVolume(min(max(level, 0), 100)) }
            return "Volume \(level) on " + names(some)
        case .step(let amount, let which):
            let some = try await on(which)
            for link in some { for _ in 0..<abs(amount) { link.press(amount > 0 ? "VOLUMEUP" : "VOLUMEDOWN") } }
            return "Changed the volume on " + names(some)
        case .open(let app, let which):
            let some = try find(which)
            let scene = TVScene(name: app.title, steps: some.map { .init(id: $0.id, power: .on, app: TVApp(id: app.id, title: app.title)) })
            let problems = await run(scene)
            if !problems.isEmpty { throw TVProblem(text: problems.joined(separator: ". ")) }
            return "Opened \(app.title) on " + names(some)
        case .scene(let name):
            guard let scene = scenes.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw TVProblem(text: "There's no scene called \(name)")
            }
            _ = await ready(links.filter { link in scene.steps.contains { $0.id == link.id && $0.power != .leave } })
            let problems = await run(scene)
            if !problems.isEmpty { throw TVProblem(text: problems.joined(separator: ". ")) }
            return "\(scene.name) is ready"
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
