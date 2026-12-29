import Foundation
import Observation

/// The connection to a Virgin V6 or TiVo box, using its Network Remote Control.
@MainActor
@Observable
final class BoxLink {
    nonisolated let host: String
    private(set) var connected = false
    private(set) var channel = ""
    /// Why the box turned down the last channel change, in words.
    private(set) var problem = ""

    @ObservationIgnored private let open: WireOpener
    @ObservationIgnored private var wire: (any Wire)?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var run = 0

    nonisolated static let port = 31339

    init(_ host: String, open: @escaping WireOpener) {
        self.host = host
        self.open = open
    }

    func start() {
        guard loop == nil else { return }
        run += 1
        let mine = run
        loop = Task { [weak self] in await self?.keepConnected(mine) }
    }

    func stop() {
        run += 1
        loop?.cancel()
        loop = nil
        hangUp()
    }

    private func hangUp() {
        wire?.close()
        wire = nil
        connected = false
        queue = []
    }

    private func keepConnected(_ mine: Int) async {
        while run == mine {
            if let new = try? await open(URL(string: "tcp://\(host):\(Self.port)")!) {
                guard run == mine else { return new.close() }
                wire = new
                connected = true
                while let line = try? await new.receive(), run == mine { read(line) }
            }
            guard run == mine else { return }
            hangUp()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Lines look like "CH_STATUS 0101 LOCAL" or "CH_FAILED NO_LIVE".
    private func read(_ line: String) {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1 else { return }
        if words[0] == "CH_STATUS", let number = Int(words[1]) {
            channel = String(number)
            problem = ""
        } else if words[0] == "CH_FAILED" {
            problem = ["NO_LIVE": "Go to live TV on the box first", "RECORDING": "The box is busy recording",
                       "INVALID_CHANNEL": "The box doesn't have that channel"][words[1]] ?? "The box couldn't change channel"
        }
    }

    // MARK: Commands

    func press(_ code: String) { send("IRCODE " + code) }

    func tune(_ number: String) {
        problem = ""
        send("TELEPORT LIVETV")
        send("SETCH " + number)
    }

    /// The box drops commands that arrive too close together.
    private func send(_ command: String) {
        guard connected, queue.count < 12 else { return }
        queue.append(command)
        guard sender == nil else { return }
        sender = Task { [weak self] in
            while let self, let next = self.queue.first {
                self.queue.removeFirst()
                self.wire?.send(next + "\r")
                try? await Task.sleep(for: .milliseconds(next.hasPrefix("TELEPORT") ? 700 : 110))
            }
            self?.sender = nil
        }
    }

    /// The box's name for a key on the remote. Nil means that the key is for the TV.
    nonisolated static func code(for button: String, arrows: Bool) -> String? {
        if button.count == 1, button.first?.isNumber == true { return "NUM" + button }
        let own = ["CHANNELUP": "CHANNELUP", "CHANNELDOWN": "CHANNELDOWN", "GUIDE": "GUIDE", "LIST": "NOWSHOWING", "INFO": "INFO",
                   "RECORD": "RECORD", "PLAY": "PLAY", "PAUSE": "PAUSE", "STOP": "STOP", "REWIND": "REVERSE", "FASTFORWARD": "FORWARD",
                   "RED": "ACTION_A", "GREEN": "ACTION_B", "YELLOW": "ACTION_C", "BLUE": "ACTION_D"]
        let moving = ["UP": "UP", "DOWN": "DOWN", "LEFT": "LEFT", "RIGHT": "RIGHT", "ENTER": "SELECT", "BACK": "BACK", "EXIT": "EXIT"]
        return own[button] ?? (arrows ? moving[button] : nil)
    }
}
