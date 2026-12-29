import Foundation
import Network

/// iOS's own WebSocket. TVs sign their own certificates, so any certificate is accepted from a home address.
final class WebWire: NSObject, Wire, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var opening: CheckedContinuation<Void, Error>?
    private var answered = true

    static func open(_ url: URL) async throws -> any Wire {
        let wire = WebWire()
        do {
            try await wire.connect(url)
        } catch {
            wire.close()
            throw error
        }
        return wire
    }

    private override init() { super.init() }

    private func connect(_ url: URL) async throws {
        let setup = URLSessionConfiguration.ephemeral
        setup.waitsForConnectivity = false
        setup.connectionProxyDictionary = [:]
        session = URLSession(configuration: setup, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = 8 << 20
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            lock.withLock { opening = done }
            task.resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.opened(.failure(LinkError.timedOut))
            }
        }
    }

    private func opened(_ result: Result<Void, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { opening = nil }
            return opening
        }
        waiting?.resume(with: result)
    }

    func send(_ text: String) {
        task.send(.string(text)) { [weak self] error in
            if error != nil { self?.close() }
        }
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    /// A TV that lost power never says goodbye. No answer since the last ping means it has gone.
    func ping() {
        let gone = lock.withLock { () -> Bool in
            defer { answered = false }
            return !answered
        }
        if gone { return close() }
        task.sendPing { [weak self] error in
            guard let self, error == nil else { return }
            self.lock.withLock { self.answered = true }
        }
    }

    func close() {
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        opened(.failure(error ?? LinkError.closed))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust, HomeNetwork.isHome(space.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// A plain connection that sends and receives lines of text, for the TiVo box.
final class LineWire: Wire, @unchecked Sendable {
    private let link: NWConnection
    private let queue = DispatchQueue(label: "line")
    private var buffer = Data()

    private init(_ host: String, _ port: UInt16) {
        link = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    static func open(_ host: String, _ port: UInt16) async throws -> any Wire {
        let wire = LineWire(host, port)
        wire.link.start(queue: wire.queue)
        for _ in 0..<30 {
            switch wire.link.state {
            case .ready: return wire
            case .failed, .cancelled: throw LinkError.closed
            default: try? await Task.sleep(for: .milliseconds(100))
            }
        }
        wire.close()
        throw LinkError.timedOut
    }

    func send(_ text: String) {
        link.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }

    func receive() async throws -> String {
        while true {
            if let end = buffer.firstIndex(where: { $0 == 13 || $0 == 10 }) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer = Data(buffer[(end + 1)...])
                if line.isEmpty { continue }
                return line
            }
            let more: Data = try await withCheckedThrowingContinuation { done in
                link.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                    if let data, !data.isEmpty { done.resume(returning: data) } else { done.resume(throwing: error ?? LinkError.closed) }
                }
            }
            buffer.append(more)
        }
    }

    func ping() {}
    func close() { link.cancel() }
}

enum Wires {
    static let open: WireOpener = { url in
        if url.scheme == "tcp" { return try await LineWire.open(url.host() ?? "", UInt16(url.port ?? BoxLink.port)) }
        return try await WebWire.open(url)
    }
}

enum HomeNetwork {
    static func isHome(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }

    /// This phone's Wi-Fi address.
    static func wifiAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        for item in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: text)
            }
        }
        return nil
    }

    /// Sends the wake-up signal straight to the TV's address, and to the whole network where iOS allows that.
    static func wake(host: String, macs: [String]) {
        var targets = [host, "255.255.255.255"]
        let parts = host.split(separator: ".")
        if parts.count == 4 { targets.append(parts.prefix(3).joined(separator: ".") + ".255") }
        let link = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard link >= 0 else { return }
        defer { Darwin.close(link) }
        var yes: Int32 = 1
        setsockopt(link, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        for mac in macs {
            let bytes = mac.split(whereSeparator: { ":-".contains($0) }).compactMap { UInt8($0, radix: 16) }
            guard bytes.count == 6 else { continue }
            let packet = [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in bytes }
            for target in targets {
                for port in [UInt16(9), 7] {
                    var address = sockaddr_in()
                    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    address.sin_family = sa_family_t(AF_INET)
                    address.sin_port = port.bigEndian
                    guard inet_pton(AF_INET, target, &address.sin_addr) == 1 else { continue }
                    _ = withUnsafePointer(to: &address) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(link, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
    }
}

struct FoundTV: Identifiable, Sendable {
    var id: String { host }
    let name: String
    let host: String
    let uuid: String
}

/// Finds LG TVs by trying every address on the Wi-Fi, and takes their names from AirPlay.
enum TVFinder {
    static func find() async -> [FoundTV] {
        async let names = airplayNames()
        async let hosts = answering([3001, 3000])
        let (named, open) = await (names, hosts)
        return await withTaskGroup(of: FoundTV?.self) { group in
            for host in Set(open + named.keys) {
                group.addTask {
                    guard let uuid = await TVLink.identify(host, open: Wires.open) else { return nil }
                    return FoundTV(name: named[host] ?? "TV", host: host, uuid: uuid)
                }
            }
            var found: [FoundTV] = []
            for await tv in group { if let tv { found.append(tv) } }
            return found.sorted { $0.name < $1.name }
        }
    }

    /// Addresses of Virgin V6 and TiVo boxes that have Network Remote Control on.
    static func boxes() async -> [String] { await answering([UInt16(BoxLink.port)]).sorted() }

    private static func answering(_ ports: [UInt16]) async -> [String] {
        guard let mine = HomeNetwork.wifiAddress(), HomeNetwork.isHome(mine) else { return [] }
        let base = mine.split(separator: ".").prefix(3).joined(separator: ".")
        let all = (1...254).map { "\(base).\($0)" }.filter { $0 != mine }
        var open: [String] = []
        for start in stride(from: 0, to: all.count, by: 64) {
            await withTaskGroup(of: String?.self) { group in
                for host in all[start..<min(start + 64, all.count)] {
                    group.addTask {
                        for port in ports {
                            if await answers(host, port) { return host }
                        }
                        return nil
                    }
                }
                for await host in group { if let host { open.append(host) } }
            }
        }
        return open
    }

    private static func answers(_ host: String, _ port: UInt16) async -> Bool {
        let link = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        link.start(queue: .global())
        defer { link.cancel() }
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(100))
            switch link.state {
            case .ready: return true
            case .failed, .cancelled: return false
            case .waiting(let error):
                if case .posix(.ECONNREFUSED) = error { return false }
            default: break
            }
        }
        return false
    }

    private static func airplayNames() async -> [String: String] {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: .tcp)
        browser.start(queue: .global())
        try? await Task.sleep(for: .seconds(4))
        let results = browser.browseResults
        browser.cancel()
        var names: [String: String] = [:]
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint, case let .bonjour(record) = result.metadata,
                  record.dictionary["manufacturer"]?.uppercased().hasPrefix("LG") == true,
                  let host = await address(of: result.endpoint) else { continue }
            names[host] = name.replacingOccurrences(of: "[LG] webOS TV ", with: "")
        }
        return names
    }

    private static func address(of endpoint: NWEndpoint) async -> String? {
        let options = NWParameters.tcp
        (options.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let link = NWConnection(to: endpoint, using: options)
        link.start(queue: .global())
        defer { link.cancel() }
        for _ in 0..<15 {
            if case .ready = link.state, case let .hostPort(host, _)? = link.currentPath?.remoteEndpoint {
                return "\(host)".components(separatedBy: "%").first
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }
}
