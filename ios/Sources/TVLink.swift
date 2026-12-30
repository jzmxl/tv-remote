import Foundation
import Observation

struct TVApp: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
}

struct TVInput: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let appID: String
    let connected: Bool
}

struct SavedTV: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var host: String
    /// Given by the TV once "Accept" is chosen on its screen.
    var key: String?
    var macs: [String] = []
    /// Newer TVs turn down the signed registration and want the plain one.
    var unsigned = false
    var uuid: String?
    /// Not called "box": version 1.1 saved something else under that name.
    var virgin: SavedBox?
    var sky: SavedBox?
}

/// Which Virgin or Sky box is on one of the TV's inputs.
struct SavedBox: Codable, Equatable, Sendable {
    /// Virgin's name for the box, or the address of a Sky box.
    var id: String
    /// The app id of the input that it is plugged into.
    var input: String?
    /// Send the arrows, OK and Back to the box too. The boxes ignore them from the TV.
    var arrows = true
}

/// The box that the TV is showing now.
enum LiveBox {
    case virgin(VirginAccount.Box), sky(SkyLink)

    var brand: String { if case .sky = self { "Sky" } else { "Virgin" } }
    @MainActor var showing: String { switch self { case .virgin(let box): box.showing; case .sky(let box): box.showing } }
    @MainActor var asleep: Bool { switch self { case .virgin(let box): box.power == .standby; case .sky(let box): box.power == .standby } }
}

/// One open WebSocket. Sends keep their order; a failed send closes the wire, so `receive` throws.
protocol Wire: AnyObject, Sendable {
    func send(_ text: String)
    func receive() async throws -> String
    func send(_ data: Data)
    func receiveData() async throws -> Data
    func ping()
    func close()
}

typealias WireOpener = @Sendable (URL) async throws -> any Wire

enum LinkError: Error { case refused, closed, badReply, timedOut }

/// The connection to one TV: pairs, stays connected, sends keys and follows volume, app and power.
@MainActor
@Observable
final class TVLink: Identifiable {
    enum State { case off, connecting, pairing, refused, on, standby }

    nonisolated let id: String
    private(set) var state = State.connecting
    private(set) var volume: Int?
    private(set) var muted = false
    /// The top of the TV's own scale. Nil when something else sets the volume, such as an amplifier.
    private(set) var loudest: Int? = 100
    private(set) var foreground = ""
    private(set) var apps: [TVApp] = []
    private(set) var inputs: [TVInput] = []
    /// Where the TV keeps each app's icon, by the app's id.
    private(set) var icons: [String: String] = [:]
    private(set) var soundOutput = ""
    private(set) var pictureMode = ""
    private(set) var screenOff = false
    /// Set once this TV has turned down a picture change, so the app can stop offering it.
    private(set) var pictureLocked = false
    /// True while a text box is selected on the TV.
    private(set) var wantsText = false
    private(set) var wakingUntil = Date.distantPast
    private(set) var sky: SkyLink?

    var tv: SavedTV { didSet { if tv != oldValue { saved?(tv) } } }

    @ObservationIgnored weak var virgin: VirginAccount?
    @ObservationIgnored private var menuUntil = Date.distantPast
    @ObservationIgnored var saved: ((SavedTV) -> Void)?
    /// Called once the TV has listed its apps and their icons.
    @ObservationIgnored var listed: (() -> Void)?
    @ObservationIgnored private let open: WireOpener
    @ObservationIgnored private var main: (any Wire)?
    @ObservationIgnored private var pointer: (any Wire)?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var waiting: [String: CheckedContinuation<[String: Any], Error>] = [:]
    @ObservationIgnored private var followers: [String: ([String: Any]) -> Void] = [:]
    @ObservationIgnored private var queued: [(at: Date, text: String)] = []

    init(_ tv: SavedTV, open: @escaping WireOpener) {
        self.id = tv.id
        self.tv = tv
        self.open = open
    }

    var isOn: Bool { state == .on }

    /// What the TV is showing, in words.
    var showing: String {
        inputs.first { !foreground.isEmpty && $0.appID == foreground }?.title
            ?? apps.first { $0.id == foreground }?.title ?? ""
    }

    // MARK: Connection

    func start() {
        guard loop == nil else { return }
        run += 1
        let mine = run
        if state != .off { state = .connecting }
        startSky()
        loop = Task { [weak self] in await self?.keepConnected(mine) }
    }

    func stop() {
        run += 1
        loop?.cancel()
        loop = nil
        hangUp()
        sky?.stop()
    }

    /// Picking another input from the TV's menu closes that menu.
    private func nowShowing(_ app: String) {
        if app != foreground { menuUntil = .distantPast }
        foreground = app
    }

    private func startSky() {
        if sky?.host != tv.sky?.id {
            sky?.stop()
            sky = tv.sky.map { SkyLink($0.id, open: open) }
        }
        sky?.start()
    }

    /// Saves which Sky box is on this TV, or none.
    func setSky(_ box: SavedBox?) {
        tv.sky = box
        startSky()
    }

    func restart() {
        stop()
        state = .connecting
        start()
    }

    /// The box, if it can be reached and it is what the TV is showing.
    var liveBox: LiveBox? {
        guard isOn, !foreground.isEmpty else { return nil }
        if let sky, tv.sky?.input == foreground, sky.power != .off { return .sky(sky) }
        if let set = tv.virgin, set.input == foreground, let virgin, virgin.state == .ready, let box = virgin.box(set.id), box.power != .off {
            return .virgin(box)
        }
        return nil
    }

    /// The input that looks like this make of box, by its name.
    func input(named brand: String) -> TVInput? { inputs.first { $0.title.lowercased().contains(brand) } }

    /// Changes the box's channel, waking the box first if it is asleep.
    func tune(_ channel: String) async -> Bool {
        guard await TVScene.wait(12, until: { liveBox != nil }), let box = liveBox else { return false }
        if box.asleep {
            switch box {
            case .virgin(let one): virgin?.press("Power", on: one.id)
            case .sky(let one): one.press(0)
            }
            guard await TVScene.wait(20, until: { liveBox?.asleep == false }) else { return false }
        }
        switch box {
        case .virgin(let one): virgin?.tune(channel, on: one.id)
        case .sky(let one): one.tune(channel)
        }
        return true
    }

    private func keepConnected(_ mine: Int) async {
        while run == mine {
            do {
                try await connect(mine)
            } catch LinkError.refused {
                guard run == mine else { return }
                hangUp()
                state = .refused
                loop = nil
                return
            } catch {}
            guard run == mine else { return }
            hangUp()
            state = .off
            try? await Task.sleep(for: .seconds(Date() < wakingUntil ? 1 : 3))
        }
    }

    private func hangUp() {
        main?.close()
        pointer?.close()
        main = nil
        pointer = nil
        followers = [:]
        wantsText = false
        let left = waiting
        waiting = [:]
        left.values.forEach { $0.resume(throwing: LinkError.closed) }
    }

    private func connect(_ mine: Int) async throws {
        let wire = try await dial()
        guard run == mine else { wire.close(); throw LinkError.closed }
        main = wire
        try await register(on: wire)
        guard run == mine else { wire.close(); throw LinkError.closed }

        let reader = Task { [weak self] in
            while true {
                let text = try await wire.receive()
                guard let self, self.main === wire else { throw LinkError.closed }
                self.handle(text)
            }
        }
        let keeper = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(8))
                wire.ping()
            }
        }
        defer { reader.cancel(); keeper.cancel() }

        try await prepare(mine)
        _ = try await reader.value
    }

    private func dial() async throws -> any Wire {
        let started = Date()
        do {
            return try await open(URL(string: "wss://\(tv.host):3001")!)
        } catch {
            // Older TVs only have the plain port. A TV that is off answers neither, so don't wait twice.
            guard Date().timeIntervalSince(started) < 2 else { throw error }
            return try await open(URL(string: "ws://\(tv.host):3000")!)
        }
    }

    private func register(on wire: any Wire) async throws {
        wire.send(Self.registration(key: tv.key, signed: !tv.unsigned))
        var triedPlain = tv.unsigned
        var patience = 10.0
        while true {
            let reply = Self.object(try await Self.receive(from: wire, within: patience))
            let payload = reply["payload"] as? [String: Any] ?? [:]
            switch reply["type"] as? String {
            case "registered":
                if let key = payload["client-key"] as? String { tv.key = key }
                if triedPlain { tv.unsigned = true }
                return
            case "response":
                if payload["pairingType"] as? String == "PROMPT" { state = .pairing }
                patience = 130
            case "error":
                if state == .pairing { throw LinkError.refused }
                if triedPlain { throw LinkError.badReply }
                triedPlain = true
                wire.send(Self.registration(key: tv.key, signed: false))
            default:
                throw LinkError.badReply
            }
        }
    }

    private static func receive(from wire: any Wire, within seconds: Double) async throws -> String {
        let limit = Task {
            try await Task.sleep(for: .seconds(seconds))
            wire.close()
        }
        defer { limit.cancel() }
        return try await wire.receive()
    }

    private func prepare(_ mine: Int) async throws {
        let socket = try await request("com.webos.service.networkinput/getPointerInputSocket")
        guard let path = socket["socketPath"] as? String, let url = URL(string: path) else { throw LinkError.badReply }
        let keys = try await open(url)
        guard run == mine else { keys.close(); throw LinkError.closed }
        pointer = keys
        state = .on
        follow("com.webos.service.tvpower/power/getPowerState") { [weak self] in self?.readPower($0) }
        follow("audio/getVolume") { [weak self] in self?.readVolume($0) }
        follow("com.webos.service.apiadapter/audio/getSoundOutput") { [weak self] in
            if let output = $0["soundOutput"] as? String { self?.soundOutput = output }
        }
        follow("com.webos.applicationManager/getForegroundAppInfo") { [weak self] in
            if let app = $0["appId"] as? String { self?.nowShowing(app) }
        }
        follow("com.webos.service.ime/registerRemoteKeyboard") { [weak self] in
            let box = ($0["focusChanged"] ?? $0["currentWidget"]) as? [String: Any]
            if let focus = box?["focus"] as? Bool { self?.wantsText = focus }
        }
        let fresh = queued.filter { Date().timeIntervalSince($0.at) < 3 }
        queued = []
        fresh.forEach { keys.send($0.text) }

        if let list = try? await request("com.webos.applicationManager/listLaunchPoints")["launchPoints"] as? [[String: Any]] {
            apps = list.compactMap { item in
                guard let id = item["id"] as? String, let title = item["title"] as? String, !title.isEmpty else { return nil }
                return TVApp(id: id, title: title)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            icons = list.reduce(into: [:]) { found, item in if let id = item["id"] as? String { found[id] = Self.icon(in: item) } }
            listed?()
        }
        if let list = try? await request("tv/getExternalInputList")["devices"] as? [[String: Any]] {
            inputs = list.compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                return TVInput(id: id, title: item["label"] as? String ?? id, appID: item["appId"] as? String ?? "",
                               connected: item["connected"] as? Bool ?? false)
            }
        }
        await readPicture()
        if let info = try? await request("com.webos.service.connectionmanager/getinfo") {
            let macs = ["wiredInfo", "wifiInfo"].compactMap { (info[$0] as? [String: Any])?["macAddress"] as? String }
            if !macs.isEmpty { tv.macs = macs }
        }
    }

    /// The path of the biggest icon that can be fetched. Some are files inside the TV, which can't be.
    nonisolated static func icon(in item: [String: Any]) -> String? {
        for size in ["extraLargeIcon", "largeIcon", "mediumLargeIcon", "icon"] {
            if let address = item[size] as? String, address.hasPrefix("http"), let parts = URLComponents(string: address), parts.path.count > 1 {
                return parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
            }
        }
        return nil
    }

    private func readPower(_ payload: [String: Any]) {
        let now = (payload["state"] as? String ?? "").lowercased()
        let next = (payload["processing"] as? String ?? "").lowercased()
        // TVs from before webOS 4 don't have this call. If they answer at all, they are on.
        guard !now.isEmpty else { return }
        let resting = ["standby", "suspend", "power off"].contains { now.contains($0) || next.contains($0) }
        state = resting ? .standby : .on
        screenOff = now.contains("screen off")
        if !resting { wakingUntil = .distantPast }
    }

    private func readVolume(_ payload: [String: Any]) {
        let status = payload["volumeStatus"] as? [String: Any] ?? payload
        if let level = status["volume"] as? Int { volume = level < 0 ? nil : level }
        loudest = status["adjustVolume"] as? Bool == false ? nil : status["maxVolume"] as? Int ?? 100
        if let mute = (status["muteStatus"] ?? status["muted"] ?? status["mute"]) as? Bool { muted = mute }
    }

    private func handle(_ text: String) {
        let message = Self.object(text)
        guard let id = message["id"] as? String else { return }
        let payload = message["payload"] as? [String: Any] ?? [:]
        let failed = message["type"] as? String == "error" || payload["returnValue"] as? Bool == false
        if let reply = waiting.removeValue(forKey: id) {
            if failed { reply.resume(throwing: LinkError.badReply) } else { reply.resume(returning: payload) }
        } else if !failed {
            followers[id]?(payload)
        }
    }

    // MARK: Commands

    @discardableResult
    func request(_ uri: String, _ payload: [String: Any] = [:]) async throws -> [String: Any] {
        guard let main else { throw LinkError.closed }
        nextID += 1
        let id = "ask\(nextID)"
        let limit = Task { [weak self] in
            try await Task.sleep(for: .seconds(8))
            self?.waiting.removeValue(forKey: id)?.resume(throwing: LinkError.timedOut)
        }
        defer { limit.cancel() }
        return try await withCheckedThrowingContinuation { reply in
            waiting[id] = reply
            main.send(Self.text(["id": id, "type": "request", "uri": "ssap://\(uri)", "payload": payload]))
        }
    }

    private func follow(_ uri: String, _ change: @escaping ([String: Any]) -> Void) {
        nextID += 1
        let id = "follow\(nextID)"
        followers[id] = change
        main?.send(Self.text(["id": id, "type": "subscribe", "uri": "ssap://\(uri)", "payload": ["subscribe": true]]))
    }

    /// Sends without waiting for the TV's answer.
    func tell(_ uri: String, _ payload: [String: Any] = [:]) {
        nextID += 1
        main?.send(Self.text(["id": "tell\(nextID)", "type": "request", "uri": "ssap://\(uri)", "payload": payload]))
    }

    func press(_ button: String) {
        // The TV's own menu opens over the box's picture, and then the arrows belong to the menu.
        if ["MENU", "QMENU"].contains(button) { menuUntil = Date().addingTimeInterval(15) }
        let inMenu = Date() < menuUntil && ["UP", "DOWN", "LEFT", "RIGHT", "ENTER", "BACK"].contains(button)
        if inMenu { menuUntil = Date().addingTimeInterval(15) }
        switch inMenu ? nil : liveBox {
        case .virgin(let box):
            if let key = VirginAccount.key(for: button, arrows: tv.virgin?.arrows == true) { return virgin?.press(key, on: box.id) ?? () }
        case .sky(let box):
            if let code = SkyLink.code(for: button, arrows: tv.sky?.arrows == true) { return box.press(code) }
        case nil: break
        }
        pressOnTV(button)
    }

    private func pressOnTV(_ button: String) {
        // The other TV's box may be the one with these keys.
        if ["SKY", "VIRGIN"].contains(where: button.hasPrefix) { return }
        key("type:button\nname:\(button)\n\n")
    }
    func move(_ x: Int, _ y: Int) { pointer?.send("type:move\ndx:\(x)\ndy:\(y)\ndown:0\n\n") }
    func scroll(_ y: Int) { pointer?.send("type:scroll\ndx:0\ndy:\(y)\n\n") }
    func click() { key("type:click\n\n") }

    /// A key pressed while the link is still coming up is kept for a moment, not lost.
    private func key(_ text: String) {
        if let pointer {
            pointer.send(text)
        } else if state == .connecting {
            queued.append((Date(), text))
        }
    }

    func setMuted(_ on: Bool) {
        muted = on
        tell("audio/setMute", ["mute": on])
    }

    func setVolume(_ level: Int) {
        volume = level
        tell("audio/setVolume", ["volume": level])
    }

    func turnOff() {
        tell("system/turnOff")
        state = .standby
    }

    /// The magic packets are sent by the caller. This covers a TV that still answers in standby.
    func wake() {
        wakingUntil = Date().addingTimeInterval(25)
        if state == .standby { tell("system/turnOn") }
    }

    func launch(_ app: TVApp) {
        menuUntil = .distantPast
        tell("com.webos.applicationManager/launch", ["id": app.id])
    }

    // MARK: Sound, screen and picture

    func setSound(_ output: String) async -> Bool {
        guard (try? await request("com.webos.service.apiadapter/audio/changeSoundOutput", ["output": output])) != nil else { return false }
        soundOutput = output
        return true
    }

    /// Turns only the picture off. The sound carries on, and any key brings the picture back.
    func setScreen(off: Bool) async -> Bool {
        let action = off ? "turnOffScreen" : "turnOnScreen"
        for service in ["com.webos.service.tvpower/power/", "com.webos.service.tv.power/"] {
            if (try? await request(service + action, ["standbyMode": "active"])) != nil {
                screenOff = off
                return true
            }
        }
        return false
    }

    func readPicture() async {
        let reply = try? await request("settings/getSystemSettings", ["category": "picture", "keys": ["pictureMode"]])
        if let mode = (reply?["settings"] as? [String: Any])?["pictureMode"] as? String { pictureMode = mode }
    }

    /// TVs give remotes no direct way to change the picture, so if asking fails, go through a message that closes at once.
    /// Only the TV's own report afterwards counts as success.
    func setPicture(_ mode: String) async -> Bool {
        let change: [String: Any] = ["category": "picture", "settings": ["pictureMode": mode]]
        if (try? await request("settings/setSystemSettings", change)) == nil {
            let uri = "luna://com.webos.settingsservice/setSystemSettings"
            let step: [String: Any] = ["uri": uri, "params": change]
            let alert: [String: Any] = [
                "message": " ", "buttons": [["label": "", "onClick": uri, "params": change] as [String: Any]],
                "onclose": step, "onfail": step,
            ]
            if let id = try? await request("system.notifications/createAlert", alert)["alertId"] as? String {
                try? await request("system.notifications/closeAlert", ["alertId": id])
            }
        }
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(300))
            await readPicture()
            if pictureMode == mode { return true }
        }
        pictureLocked = true
        return false
    }

    // MARK: Sending things to the TV

    func say(_ message: String) { tell("system.notifications/createToast", ["message": message]) }

    func openYouTube(_ video: String) -> Bool {
        guard let app = match(TVApp(id: "youtube.leanback.v4", title: "YouTube")) else { return false }
        let address = "https://www.youtube.com/tv?v=" + video
        tell("com.webos.applicationManager/launch",
             ["id": app.id, "contentId": video, "params": ["contentTarget": address, "contentId": video]])
        return true
    }

    /// Shows a photo or video from an address on the home network. Falls back to the TV's browser.
    func open(media: URL, page: URL, type: String, title: String) async {
        let item: [String: Any] = ["target": media.absoluteString, "title": title, "description": "", "mimeType": type, "iconSrc": "", "loop": false]
        if (try? await request("media.viewer/open", item)) == nil { open(page: page) }
    }

    func open(page: URL) { tell("system.launcher/open", ["target": page.absoluteString]) }

    func show(_ input: TVInput) {
        menuUntil = .distantPast
        tell("tv/switchInput", ["inputId": input.id])
    }

    /// The same app can have another id on another TV, so fall back to its name.
    func match(_ app: TVApp) -> TVApp? {
        apps.first { $0.id == app.id }
            ?? apps.first { $0.title.caseInsensitiveCompare(app.title) == .orderedSame }
            ?? apps.first { $0.title.lowercased().hasPrefix(app.title.lowercased()) }
    }

    /// Changes the text on the TV from what it was to what it is now.
    func type(from old: String, to new: String) {
        let same = zip(old, new).prefix { $0 == $1 }.count
        let gone = old.count - same
        if gone > 0 { tell("com.webos.service.ime/deleteCharacters", ["count": gone]) }
        let added = String(new.dropFirst(same))
        if !added.isEmpty { tell("com.webos.service.ime/insertText", ["text": added, "replace": 0]) }
    }

    func enterText() { tell("com.webos.service.ime/sendEnterKey") }

    // MARK: Messages

    /// Asks whatever is at an address if it is a webOS TV. Shows nothing on the TV.
    nonisolated static func identify(_ host: String, open: WireOpener) async -> String? {
        for address in ["wss://\(host):3001", "ws://\(host):3000"] {
            guard let url = URL(string: address), let wire = try? await open(url) else { continue }
            defer { wire.close() }
            wire.send(text(["id": "hello", "type": "hello", "payload": [String: Any]()]))
            guard let reply = try? await receive(from: wire, within: 3) else { continue }
            let payload = object(reply)["payload"] as? [String: Any] ?? [:]
            if (payload["deviceOS"] as? String)?.lowercased() == "webos" { return payload["deviceUUID"] as? String ?? host }
        }
        return nil
    }

    nonisolated private static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    nonisolated private static func text(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The registration that open-source webOS remotes use (see aiowebostv, Apache 2.0).
    nonisolated static func registration(key: String?, signed: Bool) -> String {
        let open = ["LAUNCH", "LAUNCH_WEBAPP", "APP_TO_APP", "CLOSE", "TEST_OPEN", "TEST_PROTECTED", "CONTROL_AUDIO",
                    "CONTROL_DISPLAY", "CONTROL_INPUT_JOYSTICK", "CONTROL_INPUT_MEDIA_RECORDING",
                    "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_TV", "CONTROL_POWER", "CONTROL_TV_SCREEN",
                    "READ_APP_STATUS", "READ_CURRENT_CHANNEL", "READ_INPUT_DEVICE_LIST", "READ_NETWORK_STATE",
                    "READ_RUNNING_APPS", "READ_TV_CHANNEL_LIST", "WRITE_NOTIFICATION_TOAST", "READ_POWER_STATE",
                    "READ_COUNTRY_INFO", "CONTROL_INPUT_TEXT", "CONTROL_MOUSE_AND_KEYBOARD", "READ_INSTALLED_APPS",
                    "READ_SETTINGS"]
        let guarded = ["TEST_SECURE", "CONTROL_INPUT_TEXT", "CONTROL_MOUSE_AND_KEYBOARD", "READ_INSTALLED_APPS",
                       "READ_LGE_SDX", "READ_NOTIFICATIONS", "SEARCH", "WRITE_SETTINGS", "WRITE_NOTIFICATION_ALERT",
                       "CONTROL_POWER", "READ_CURRENT_CHANNEL", "READ_RUNNING_APPS", "READ_UPDATE_INFO",
                       "UPDATE_FROM_REMOTE_APP", "READ_LGE_TV_INPUT_EVENTS", "READ_TV_CURRENT_TIME"]
        var manifest: [String: Any] = ["appVersion": "1.1", "manifestVersion": 1]
        if signed {
            manifest["permissions"] = open
            manifest["signatures"] = [["signature": signature, "signatureVersion": 1] as [String: Any]]
            manifest["signed"] = [
                "appId": "com.lge.test", "created": "20140509", "vendorId": "com.lge",
                "serial": "2f930e2d2cfe083771f68e4fe7bb07", "permissions": guarded,
                "localizedAppNames": ["": "LG Remote App", "ko-KR": "리모컨 앱", "zxx-XX": "ЛГ Rэмotэ AПП"],
                "localizedVendorNames": ["": "LG Electronics"],
            ] as [String: Any]
        } else {
            manifest["permissions"] = Array(Set(open + guarded)).sorted()
        }
        var payload: [String: Any] = ["forcePairing": false, "pairingType": "PROMPT", "manifest": manifest]
        if let key { payload["client-key"] = key }
        return text(["type": "register", "id": "register_0", "payload": payload])
    }

    nonisolated private static let signature =
        "eyJhbGdvcml0aG0iOiJSU0EtU0hBMjU2Iiwia2V5SWQiOiJ0ZXN0LXNpZ25pbm"
        + "ctY2VydCIsInNpZ25hdHVyZVZlcnNpb24iOjF9.hrVRgjCwXVvE2OOSpDZ58hR"
        + "+59aFNwYDyjQgKk3auukd7pcegmE2CzPCa0bJ0ZsRAcKkCTJrWo5iDzNhMBWRy"
        + "aMOv5zWSrthlf7G128qvIlpMT0YNY+n/FaOHE73uLrS/g7swl3/qH/BGFG2Hu4"
        + "RlL48eb3lLKqTt2xKHdCs6Cd4RMfJPYnzgvI4BNrFUKsjkcu+WD4OO2A27Pq1n"
        + "50cMchmcaXadJhGrOqH5YmHdOCj5NSHzJYrsW0HPlpuAx/ECMeIZYDh6RMqaFM"
        + "2DXzdKX9NmmyqzJ3o/0lkk/N97gfVRLW5hA29yeAwaCViZNCP8iC9aO0q9fQoj"
        + "oa7NQnAtw=="
}
