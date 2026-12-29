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
}

/// One open WebSocket. Sends keep their order; a failed send closes the wire, so `receive` throws.
protocol Wire: AnyObject, Sendable {
    func send(_ text: String)
    func receive() async throws -> String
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
    private(set) var foreground = ""
    private(set) var apps: [TVApp] = []
    private(set) var inputs: [TVInput] = []
    /// True while a text box is selected on the TV.
    private(set) var wantsText = false
    private(set) var wakingUntil = Date.distantPast

    var tv: SavedTV { didSet { if tv != oldValue { saved?(tv) } } }

    @ObservationIgnored var saved: ((SavedTV) -> Void)?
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
        loop = Task { [weak self] in await self?.keepConnected(mine) }
    }

    func stop() {
        run += 1
        loop?.cancel()
        loop = nil
        hangUp()
    }

    func restart() {
        stop()
        state = .connecting
        start()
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
        follow("com.webos.applicationManager/getForegroundAppInfo") { [weak self] in
            if let app = $0["appId"] as? String { self?.foreground = app }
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
        }
        if let list = try? await request("tv/getExternalInputList")["devices"] as? [[String: Any]] {
            inputs = list.compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                return TVInput(id: id, title: item["label"] as? String ?? id, appID: item["appId"] as? String ?? "",
                               connected: item["connected"] as? Bool ?? false)
            }
        }
        if let info = try? await request("com.webos.service.connectionmanager/getinfo") {
            let macs = ["wiredInfo", "wifiInfo"].compactMap { (info[$0] as? [String: Any])?["macAddress"] as? String }
            if !macs.isEmpty { tv.macs = macs }
        }
    }

    private func readPower(_ payload: [String: Any]) {
        let now = (payload["state"] as? String ?? "").lowercased()
        let next = (payload["processing"] as? String ?? "").lowercased()
        // TVs from before webOS 4 don't have this call. If they answer at all, they are on.
        guard !now.isEmpty else { return }
        let resting = ["standby", "suspend", "power off"].contains { now.contains($0) || next.contains($0) }
        state = resting ? .standby : .on
        if !resting { wakingUntil = .distantPast }
    }

    private func readVolume(_ payload: [String: Any]) {
        let status = payload["volumeStatus"] as? [String: Any] ?? payload
        if let level = status["volume"] as? Int { volume = level }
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

    func press(_ button: String) { key("type:button\nname:\(button)\n\n") }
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

    func launch(_ app: TVApp) { tell("com.webos.applicationManager/launch", ["id": app.id]) }
    func show(_ input: TVInput) { tell("tv/switchInput", ["inputId": input.id]) }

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
