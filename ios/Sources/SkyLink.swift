import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// Controls a Sky Q box over the home network, with no account.
/// The messages follow sky-remote by Dal Hundal and pyskyqremote by Roger Selwyn (MIT).
@MainActor
@Observable
final class SkyLink {
    enum Power: Sendable { case unknown, on, standby, off }

    nonisolated let host: String
    private(set) var power = Power.unknown
    /// The channel or recording on screen, in words. A Sky Q Mini doesn't say.
    private(set) var showing = ""
    /// Goes up each time a key didn't get through.
    private(set) var missed = 0

    @ObservationIgnored private let open: WireOpener
    @ObservationIgnored private let web: URLSession
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private var queue: [Int] = []
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var channels: [Int: String] = [:]
    @ObservationIgnored private var isMini = false
    @ObservationIgnored private var player: String?
    @ObservationIgnored private var lookedForPlayer = false

    init(_ host: String, open: @escaping WireOpener) {
        self.host = host
        self.open = open
        web = Self.newWeb()
    }

    nonisolated private static func newWeb() -> URLSession {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 3
        return URLSession(configuration: setup)
    }

    func start() {
        guard loop == nil else { return }
        run += 1
        let mine = run
        loop = Task { [weak self] in
            while let self, self.run == mine {
                await self.refresh()
                try? await Task.sleep(for: .seconds(self.power == .on ? 5 : 12))
            }
        }
    }

    func stop() {
        run += 1
        loop?.cancel()
        loop = nil
        queue = []
    }

    // MARK: What the box is doing

    private func refresh() async {
        let info = await json("system/information")
        // Being stopped cuts the question off, which says nothing about the box.
        guard !Task.isCancelled else { return }
        guard let info else {
            // The keys can still work when the box won't talk about itself.
            let answers = (try? await open(Self.keys(host))).map { $0.close(); return true } ?? false
            guard !Task.isCancelled else { return }
            power = answers ? .on : .off
            showing = ""
            return
        }
        power = info["activeStandby"] as? Bool == true ? .standby : .on
        isMini = info["deviceType"] as? String == "MULTIROOMSTB"
        guard power == .on, !isMini else { showing = ""; return }
        if channels.isEmpty, let list = await json("services")?["services"] as? [[String: Any]] {
            for item in list {
                guard let number = item["c"] as? String, let name = item["t"] as? String,
                      let id = (item["sid"] as? String).flatMap({ Int($0) }) ?? item["sid"] as? Int else { continue }
                channels[id] = "\(number) \(name)"
            }
        }
        showing = await onScreen()
    }

    private func onScreen() async -> String {
        if !lookedForPlayer {
            // The box lists its services in numbered pages, and the one that knows what is playing moves about.
            for index in 0..<50 {
                guard let page = await text("http://\(host):49153/description\(index).xml") else { continue }
                if page.isEmpty { return "" }
                if let path = Self.player(in: page) { player = path; break }
            }
            lookedForPlayer = true
        }
        guard let player, let url = URL(string: "http://\(host):49153\(player)") else { return "" }
        let service = "urn:schemas-nds-com:service:SkyPlay:2"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#GetMediaInfo\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
            s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:GetMediaInfo xmlns:u="\(service)">\
            <InstanceID>0</InstanceID></u:GetMediaInfo></s:Body></s:Envelope>
            """.utf8)
        guard let (data, _) = try? await web.data(for: request),
              let playing = String(decoding: data, as: UTF8.self).firstMatch(of: #/<(?:\w+:)?CurrentURI>\s*([^<\s]*)/#).map({ String($0.1) }) else { return "" }
        if playing.hasPrefix("xsi://"), let id = Int(playing.dropFirst(6), radix: 16) { return channels[id] ?? "" }
        if playing.contains("pvr") {
            let id = playing.split(separator: "/").last.map(String.init) ?? ""
            return await json("pvr/details/P\(id)")?["t"] as? String ?? "Recording"
        }
        return ""
    }

    nonisolated static func player(in page: String) -> String? {
        guard page.contains("SkyControl") else { return nil }
        for part in page.components(separatedBy: "<service>") where part.contains("urn:nds-com:serviceId:SkyPlay<") {
            return part.firstMatch(of: #/<controlURL>\s*([^<\s]+)/#).map { String($0.1) }
        }
        return nil
    }

    private func json(_ path: String) async -> [String: Any]? {
        guard let url = URL(string: "http://\(host):9006/as/\(path)"), let (data, _) = try? await web.data(from: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Nil when that page is missing, and empty when the box isn't answering at all.
    private func text(_ address: String) async -> String? {
        var request = URLRequest(url: URL(string: address)!)
        request.setValue("SKYPLUS_skyplus", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await web.data(for: request) else { return "" }
        return (response as? HTTPURLResponse)?.statusCode == 200 ? String(decoding: data, as: UTF8.self) : nil
    }

    // MARK: Keys

    func press(_ code: Int) {
        // A held arrow makes keys faster than the box takes them. Don't let it run on after it is let go.
        guard queue.count < 12, queue.filter({ $0 == code }).count < 3 else { return }
        queue.append(code)
        guard sender == nil else { return }
        // The box takes a few seconds to wake or sleep, so look again sooner than usual.
        if code == 0 {
            Task { [weak self] in
                for wait in [1.5, 3, 4] {
                    try? await Task.sleep(for: .seconds(wait))
                    await self?.refresh()
                }
            }
        }
        sender = Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                if await !self.send(next) {
                    self.missed += 1
                    self.queue = []
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            self?.sender = nil
        }
    }

    func tune(_ number: String) { number.compactMap(\.wholeNumberValue).forEach { press(48 + $0) } }

    /// Each key press is a short conversation of its own: repeat back what the box says until it is ready, then send the key.
    private func send(_ code: Int) async -> Bool {
        guard let wire = try? await open(Self.keys(host)) else { return false }
        let limit = Task {
            try await Task.sleep(for: .seconds(3))
            wire.close()
        }
        defer { limit.cancel(); wire.close() }
        var echo = 12
        while let heard = try? await wire.receiveData() {
            if heard.count < 24 {
                wire.send(Data(heard.prefix(echo)))
                echo = 1
                continue
            }
            let key = [UInt8(224 + code / 16), UInt8(code % 16)]
            wire.send(Data([4, 1, 0, 0, 0, 0] + key))
            wire.send(Data([4, 0, 0, 0, 0, 0] + key))
            // Closing straight away could cut the key off.
            try? await Task.sleep(for: .milliseconds(60))
            return true
        }
        return false
    }

    nonisolated private static func keys(_ host: String) -> URL { URL(string: "tcp://\(host):49160")! }

    /// The box's number for a key on the remote. Nil means that the key is for the TV.
    nonisolated static func code(for button: String, arrows: Bool) -> Int? {
        if button.count == 1, let digit = button.first?.wholeNumberValue { return 48 + digit }
        let own = ["CHANNELUP": 6, "CHANNELDOWN": 7, "GUIDE": 11, "LIST": 241, "INFO": 14, "TELETEXT": 15, "RECORD": 67,
                   "PLAY": 64, "PAUSE": 65, "STOP": 66, "FASTFORWARD": 69, "REWIND": 71, "RED": 32, "GREEN": 33, "YELLOW": 34, "BLUE": 35,
                   "SKYPOWER": 0, "SKYOPTIONS": 8, "SKYSEARCH": 10]
        let moving = ["UP": 16, "DOWN": 17, "LEFT": 18, "RIGHT": 19, "ENTER": 1, "BACK": 2]
        return own[button] ?? (arrows ? moving[button] : nil)
    }

    // MARK: Finding boxes

    struct Found: Identifiable, Sendable {
        var id: String { host }
        let host: String
        let name: String
        /// Sky Stream and Sky Glass answer too, but take no keys.
        let works: Bool
    }

    nonisolated static func identify(_ host: String) async -> Found? {
        guard let url = URL(string: "http://\(host):9006/as/system/information"), let (data, _) = try? await newWeb().data(from: url),
              let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let kind = info["deviceType"] as? String else { return nil }
        switch kind {
        case "GATEWAYSTB": return Found(host: host, name: "Sky Q main box", works: true)
        case "MULTIROOMSTB": return Found(host: host, name: "Sky Q Mini", works: true)
        case "IPSETTOPBOX": return Found(host: host, name: "Sky Stream", works: false)
        case "TV": return Found(host: host, name: "Sky Glass", works: false)
        default: return Found(host: host, name: "Sky box", works: true)
        }
    }
}
