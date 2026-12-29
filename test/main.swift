// Runs the app's real connection code against two pretend TVs. See run.sh.
import Foundation

final class RelayWire: Wire, @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe()
    private var lines: AsyncLineReader

    init(_ url: URL) throws {
        lines = AsyncLineReader(output.fileHandleForReading)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", CommandLine.arguments[1], url.absoluteString]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    static func open(_ url: URL) async throws -> any Wire {
        let wire = try RelayWire(url)
        _ = try await wire.receive()
        return wire
    }

    func send(_ text: String) {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func receive() async throws -> String {
        guard let line = await lines.next() else { throw LinkError.closed }
        return try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) as! String
    }

    func ping() {}
    func close() { process.terminate() }
}

final class AsyncLineReader: @unchecked Sendable {
    private let handle: FileHandle
    private var buffer = Data()
    private let queue = DispatchQueue(label: "lines")
    init(_ handle: FileHandle) { self.handle = handle }
    func next() async -> String? {
        await withCheckedContinuation { done in
            queue.async {
                while true {
                    if let end = self.buffer.firstIndex(of: 10) {
                        let line = String(decoding: self.buffer[self.buffer.startIndex..<end], as: UTF8.self)
                        self.buffer = Data(self.buffer[(end + 1)...])
                        return done.resume(returning: line)
                    }
                    let more = self.handle.availableData
                    if more.isEmpty { return done.resume(returning: nil) }
                    self.buffer.append(more)
                }
            }
        }
    }
}

@MainActor func until(_ what: String, _ seconds: Double = 8, _ test: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if test() { print("ok    \(what)"); return }
        try? await Task.sleep(for: .milliseconds(50))
    }
    print("FAIL  \(what)", one.state, two.state, shy.state, gone.state)
    exit(1)
}

@MainActor func log(_ n: Int) -> [String] {
    ((try? String(contentsOfFile: CommandLine.arguments[n], encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}

signal(SIGPIPE, SIG_IGN)
enum Test { static let opener: WireOpener = { try await RelayWire.open($0) } }
let one = TVLink(SavedTV(name: "Living Room", host: "127.0.0.1"), open: Test.opener)
let two = TVLink(SavedTV(name: "Bedroom", host: "127.0.0.2"), open: Test.opener)
let shy = TVLink(SavedTV(name: "Refuses", host: "127.0.0.3"), open: Test.opener)
let gone = TVLink(SavedTV(name: "Off", host: "127.0.0.9"), open: Test.opener)

let found = await TVLink.identify("127.0.0.1", open: Test.opener)
await until("finds a TV without a prompt on its screen") { found == "uuid-127.0.0.1" && log(2).isEmpty }
one.start(); two.start(); shy.start(); gone.start()
await until("shows it is waiting for Accept on the TV") { one.state == .pairing }
await until("both TVs connect") { one.isOn && two.isOn }
await until("older TV, plain port, signed registration") { !one.tv.unsigned && one.tv.key == "key-127.0.0.1" }
await until("newer TV, secure port, plain registration") { two.tv.unsigned && two.tv.key == "key-127.0.0.2" }
await until("a declined TV says so") { shy.state == .refused }
await until("a missing TV shows as off") { gone.state == .off }
await until("reads volume, input, apps and network address") {
    one.volume == 12 && one.showing == "Virgin TV" && one.apps.count == 8 && one.tv.macs.count == 2 && one.wantsText
}

for tv in [one, two] { ["1", "0", "UP", "ENTER", "VOLUMEUP"].forEach(tv.press) }
await until("keys reach both TVs, in order") {
    let want = ["button 1", "button 0", "button UP", "button ENTER", "button VOLUMEUP"]
    return Array(log(2).suffix(5)) == want && Array(log(3).suffix(5)) == want
}
await until("volume follows the TV") { one.volume == 13 && two.volume == 13 }
one.press("HOME")
await until("a key for one TV stays on that TV") { log(2).last == "button HOME" && log(3).last == "button VOLUMEUP" }
one.launch(one.match(TVApp(id: "somewhere.else", title: "YouTube"))!)
await until("opens an app by name when its id differs") { one.showing == "YouTube AdFree" }
one.type(from: "", to: "fast"); one.type(from: "fast", to: "far 🏎️"); one.enterText()
await until("typing and correcting text") { log(2).contains("text far 🏎️") }
two.setMuted(true)
await until("mute") { two.muted && log(3).contains(#"call audio/setMute {"mute": true}"#) }
two.turnOff()
await until("turning one off leaves the other on") { two.state == .standby && one.isOn }
two.wake()
await until("turning it back on from standby") { two.isOn }

one.stop(); one.start(); one.press("MUTE")
await until("reconnects without asking to pair again") { one.isOn && log(2).contains("recognised") }
await until("a key pressed while reconnecting is not lost") { log(2).last == "button MUTE" }
for _ in 0..<5 { one.restart() }
await until("survives being reopened quickly") { one.isOn }
print("All passed")
exit(0)
