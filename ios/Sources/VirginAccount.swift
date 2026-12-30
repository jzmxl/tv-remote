import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// Controls Virgin TV 360 boxes the way Virgin's own app does: through the account, over the internet.
/// The messages follow lghorizon-python by Rudolf Offereins (MIT).
@MainActor
@Observable
final class VirginAccount {
    enum State: Equatable { case signedOut, connecting, ready, signInAgain, failed(String) }

    struct Box: Identifiable, Equatable, Sendable {
        enum Power: Sendable { case unknown, on, standby, off }
        let id: String
        var name: String
        var power = Power.unknown
        /// The channel or app on screen, in words.
        var showing = ""
    }

    struct Channel: Sendable { let id: String, number: String, name: String }

    /// What is kept between launches. Virgin's refresh token works once, and each use returns the next one.
    struct Session: Codable, Sendable {
        var refreshToken: String
        var household = ""
        var cookies: [String: String] = [:]
        /// The same sign-in from the body of the answer, in case the cookie is refused.
        var spare: String?
        var expires = 0.0
    }

    struct Store {
        var load: () -> Data?
        var save: (Data?) -> Void
    }

    private enum Problem: Error { case signIn, web(Int), badReply, anonymous }

    private(set) var state = State.signedOut
    private(set) var boxes: [Box] = []

    @ObservationIgnored private var channels: [Channel] = []
    @ObservationIgnored private var session: Session? {
        didSet { store.save(session.flatMap { try? JSONEncoder().encode($0) }) }
    }
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let open: WireOpener
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let web: URLSession
    @ObservationIgnored private var services: [String: String] = [:]
    @ObservationIgnored private var mqtt: MQTTClient?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    /// What the app was doing, for the message if it fails.
    @ObservationIgnored private var step = ""
    @ObservationIgnored private let me = VirginAccount.newID(10)

    nonisolated static let address = URL(string: "https://spark-prod-gb.gnp.cloud.virgintvgo.virginmedia.com")!

    init(home: URL = VirginAccount.address, store: Store, open: @escaping WireOpener) {
        self.home = home
        self.store = store
        self.open = open
        let setup = URLSessionConfiguration.ephemeral
        setup.httpShouldSetCookies = false
        setup.httpCookieAcceptPolicy = .never
        setup.timeoutIntervalForRequest = 15
        web = URLSession(configuration: setup)
        session = store.load().flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
        if session != nil { state = .connecting }
    }

    var signedIn: Bool { session != nil }
    func box(_ id: String) -> Box? { boxes.first { $0.id == id } }

    // MARK: Signing in

    /// Takes the token that Virgin's own page keeps after sign-in. It must be used straight away.
    func signIn(token: String) {
        stop()
        session = Session(refreshToken: token)
        start()
    }

    func signOut() {
        stop()
        session = nil
        boxes = []
        state = .signedOut
    }

    /// The page stores its token as a JSON string.
    nonisolated static func token(from stored: String) -> String? {
        let decoded = (try? JSONSerialization.jsonObject(with: Data(stored.utf8), options: .fragmentsAllowed)) as? String
        let token = (decoded ?? stored).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n"))
        return token.isEmpty || token == "null" ? nil : token
    }

    // MARK: Connection

    func start() {
        guard loop == nil, session != nil else { return }
        run += 1
        let mine = run
        state = .connecting
        loop = Task { [weak self] in await self?.keepConnected(mine) }
    }

    func stop() {
        run += 1
        loop?.cancel()
        loop = nil
        mqtt?.close()
        mqtt = nil
    }

    private func keepConnected(_ mine: Int) async {
        var wait = 2.0
        while run == mine {
            let started = Date()
            do {
                try await connect(mine)
            } catch Problem.signIn {
                guard run == mine else { return }
                session = nil
                state = .signInAgain
                loop = nil
                return
            } catch let problem {
                guard run == mine else { return }
                switch problem {
                case Problem.web(let code):
                    state = .failed("Virgin answered with error \(code) while \(step)")
                    if code == 429 { wait = 60 }
                case Problem.anonymous: state = .failed("Virgin didn't recognise the sign-in while \(step)")
                case MQTTClient.Problem.refused(let code): state = .failed("Virgin refused the box connection (\(code))")
                default: state = .failed("Lost Virgin's service while \(step)")
                }
            }
            mqtt?.close()
            mqtt = nil
            if Date().timeIntervalSince(started) > 60 { wait = 2 }
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 60)
            if run == mine { state = .connecting }
        }
    }

    private func connect(_ mine: Int) async throws {
        guard let current = session else { throw Problem.signIn }
        step = "renewing the sign-in"
        if (current.cookies["ACCESSTOKEN"] ?? "").isEmpty || current.expires < Date().timeIntervalSince1970 + 86400 { try await refresh() }
        step = "reading its settings"
        let config = try await get(home.absoluteString + "/gb/en/config-service/conf/web/backoffice.json") as? [String: Any] ?? [:]
        services = config.compactMapValues { ($0 as? [String: Any])?["URL"] as? String }
        guard let household = session?.household, let people = services["personalizationService"],
              let security = services["authorizationService"], let broker = services["mqttBroker"].flatMap(URL.init(string:)) else { throw Problem.badReply }

        step = "finding your box"
        let customer = try await get(people + "/v1/customer/\(household)?with=profiles%2Cdevices", mine: true) as? [String: Any] ?? [:]
        let found = (customer["assignedDevices"] as? [[String: Any]] ?? []).compactMap { item -> Box? in
            guard let id = item["deviceId"] as? String else { return nil }
            let name = (item["settings"] as? [String: Any])?["deviceFriendlyName"] as? String
            return Box(id: id, name: name ?? "Virgin box")
        }
        guard run == mine else { throw Problem.badReply }
        boxes = found.map { new in box(new.id) ?? new }
        if channels.isEmpty, let linear = services["linearService"], let city = customer["cityId"] {
            // Only for names and direct channel changes, so the keys still work without it.
            let list = try? await get(linear + "/v2/channels?cityId=\(city)&language=en&productClass=Orion-DASH") as? [[String: Any]]
            channels = (list ?? []).compactMap { item in
                guard let id = item["id"] as? String, let name = item["name"] as? String, let number = item["logicalChannelNumber"] else { return nil }
                return Channel(id: id, number: "\(number)", name: name)
            }
        }

        step = "asking to connect to the box"
        guard let token = (try await get(security + "/v1/mqtt/token") as? [String: Any])?["token"] as? String else { throw Problem.badReply }
        step = "connecting to the box"
        let new = MQTTClient(try await open(broker))
        guard run == mine else { new.close(); throw Problem.badReply }
        mqtt = new
        try await new.connect(clientID: me, user: household, password: token)
        new.received = { [weak self] in self?.read($0, $1) }
        new.subscribe([household, "\(household)/\(me)", "\(household)/+/status"])
        publish("\(household)/\(me)/status", ["source": me, "state": "ONLINE_RUNNING", "deviceType": "HGO"])
        state = .ready
        boxes.forEach { askWhatsOn($0.id) }

        let keeper = Task { [weak new] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                new?.ping()
            }
        }
        defer { keeper.cancel() }
        try await new.listen()
    }

    // MARK: Web requests

    private func refresh() async throws {
        guard let old = session else { throw Problem.signIn }
        var request = URLRequest(url: home.appendingPathComponent("auth-service/v1/authorization/refresh"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["refreshToken": old.refreshToken])
        let (data, response) = try await web.data(for: request)
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let answer = response as? HTTPURLResponse else { throw Problem.badReply }
        guard answer.statusCode < 300 else {
            let error = reply["error"] as? [String: Any]
            let message = (error?["message"] as? String ?? "").lowercased()
            let refused = [97401, 97402].contains(error?["statusCode"] as? Int ?? 0) || message.contains("refresh token not found")
            throw refused || answer.statusCode == 401 ? Problem.signIn : Problem.web(answer.statusCode)
        }
        guard let token = reply["refreshToken"] as? String, let household = reply["householdId"] as? String else { throw Problem.badReply }
        var cookies: [String: String] = [:]
        for (key, value) in answer.allHeaderFields where "\(key)".lowercased() == "set-cookie" {
            cookies.merge(Self.cookies(in: "\(value)")) { $1 }
        }
        let access = reply["accessToken"] as? String
        if cookies["ACCESSTOKEN"] == nil { cookies["ACCESSTOKEN"] = access }
        // Saved at once: the old token is already used up.
        session = Session(refreshToken: token, household: household, cookies: cookies, spare: access,
                          expires: (reply["refreshTokenExpiry"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// Virgin sends a blank cookie that clears the old sign-in, with a badly formed date, next to the real one.
    /// iOS joins them all into one line, so read it by hand and never let a blank win.
    nonisolated static func cookies(in header: String) -> [String: String] {
        var found: [String: String] = [:]
        for match in header.matches(of: #/(?:^|,\s*)([A-Za-z0-9_\-]+)=([^;,]*)/#) {
            let value = match.2.trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { found[String(match.1)] = value }
        }
        return found
    }

    /// With `mine`, an answer about an anonymous visitor counts as being signed out. Virgin gives one instead of an error.
    private func get(_ address: String, mine: Bool = false, again: Bool = true) async throws -> Any {
        guard let url = URL(string: address) else { throw Problem.badReply }
        var request = URLRequest(url: url)
        // The sign-in only ever goes to Virgin's own server.
        if url.host == home.host, let cookies = session?.cookies, !cookies.isEmpty {
            request.setValue(cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await web.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = try? JSONSerialization.jsonObject(with: data)
        let anonymous = mine && (object as? [String: Any])?["customerId"] as? String == "anonymous"
        if code == 401 || anonymous {
            if let spare = session?.spare, spare != session?.cookies["ACCESSTOKEN"] {
                session?.cookies["ACCESSTOKEN"] = spare
                return try await get(address, mine: mine, again: again)
            }
            guard again else { throw anonymous ? Problem.anonymous : Problem.web(code) }
            try await refresh()
            return try await get(address, mine: mine, again: false)
        }
        guard (200..<300).contains(code) else { throw Problem.web(code) }
        guard let object else { throw Problem.badReply }
        return object
    }

    // MARK: Messages from the boxes

    private func read(_ topic: String, _ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let source = message["source"] as? String, let index = boxes.firstIndex(where: { $0.id == source }) else { return }
        if topic.hasSuffix("/status") {
            let was = boxes[index].power
            switch message["state"] as? String {
            case "ONLINE_RUNNING": boxes[index].power = .on
            case "ONLINE_STANDBY": boxes[index].power = .standby
            default: boxes[index].power = .off
            }
            if boxes[index].power != .on { boxes[index].showing = "" } else if was != .on { askWhatsOn(source) }
        } else if message["type"] as? String == "CPE.uiStatus", let status = message["status"] as? [String: Any] {
            boxes[index].power = .on
            boxes[index].showing = showing(status)
        }
    }

    private func showing(_ status: [String: Any]) -> String {
        if (status["uiStatus"] as? String)?.lowercased() == "apps" {
            return (status["appsState"] as? [String: Any])?["appName"] as? String ?? ""
        }
        let player = status["playerState"] as? [String: Any]
        guard let id = (player?["source"] as? [String: Any])?["channelId"] as? String,
              let channel = channels.first(where: { $0.id == id }) else { return "" }
        return "\(channel.number) \(channel.name)"
    }

    private func askWhatsOn(_ box: String) {
        send(["id": Self.newID(8), "type": "CPE.getUiStatus", "source": me], to: box)
    }

    // MARK: Commands

    func press(_ key: String, on box: String) {
        send(["type": "CPE.KeyEvent", "runtimeType": "key", "id": Self.newID(8), "source": box.lowercased(),
              "status": ["w3cKey": key, "eventType": "keyDownUp"]], to: box)
    }

    func tune(_ number: String, on box: String) {
        // Where a number is listed twice, the last is usually the HD one.
        guard let channel = channels.last(where: { $0.number == number }) else {
            return number.forEach { press(String($0), on: box) }
        }
        send(["id": Self.newID(8), "type": "CPE.pushToTV", "source": ["clientId": me, "friendlyDeviceName": "TV Remote"],
              "status": ["sourceType": "linear", "source": ["channelId": channel.id], "relativePosition": 0, "speed": 1] as [String: Any]], to: box)
    }

    private func send(_ message: [String: Any], to box: String) {
        guard let household = session?.household else { return }
        publish("\(household)/\(box)", message)
    }

    private func publish(_ topic: String, _ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        mqtt?.publish(topic, data)
    }

    nonisolated private static func newID(_ length: Int) -> String {
        String((0..<length).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
    }

    /// The box's name for a key on the remote. Nil means that the key is for the TV.
    nonisolated static func key(for button: String, arrows: Bool) -> String? {
        if button.count == 1, button.first?.isNumber == true { return button }
        let own = ["CHANNELUP": "ChannelUp", "CHANNELDOWN": "ChannelDown", "GUIDE": "Guide", "LIST": "MediaTopMenu", "INFO": "Info",
                   "RECORD": "MediaRecord", "PLAY": "MediaPlayPause", "PAUSE": "MediaPlayPause", "STOP": "MediaStop",
                   "REWIND": "MediaRewind", "FASTFORWARD": "MediaFastForward", "TELETEXT": "Teletext", "CC": "Subtitle", "SAP": "AudioTrack",
                   "RED": "Red", "GREEN": "Green", "YELLOW": "Yellow", "BLUE": "Blue",
                   "VIRGINPOWER": "Power", "VIRGINOPTIONS": "ContextMenu", "VIRGINTV": "TV"]
        let moving = ["UP": "ArrowUp", "DOWN": "ArrowDown", "LEFT": "ArrowLeft", "RIGHT": "ArrowRight", "ENTER": "Enter", "BACK": "Escape"]
        return own[button] ?? (arrows ? moving[button] : nil)
    }
}
