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

// Version 1.1
let speaker = await one.setSound("external_arc"), blue = await one.setSound("bt_soundbar")
await until("sound output changes, and a refusal is noticed") { speaker && !blue && one.soundOutput == "external_arc" }
let dark1 = await one.setScreen(off: true), dark2 = await two.setScreen(off: true)
await until("picture off with sound on, older and newer TVs") { dark1 && dark2 && one.screenOff && two.screenOff && one.isOn }
_ = await one.setScreen(off: false); _ = await two.setScreen(off: false)
await until("picture back on") { !one.screenOff && !two.screenOff }
let game1 = await one.setPicture("game"), game2 = await two.setPicture("game")
await until("picture mode changes, and a TV that refuses says so") { game1 && one.pictureMode == "game" && !game2 && two.pictureLocked }
one.say("Dinner's ready")
await until("message on the TV") { log(2).contains(#"call system.notifications/createToast {"message": "Dinner's ready"}"#) }
let links = ["https://youtu.be/dQw4w9WgXcQ?si=abc", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=9", "https://m.youtube.com/shorts/dQw4w9WgXcQ"]
await until("YouTube links are read, other links are not") {
    links.allSatisfy { TVScene.youTubeVideo(in: $0) == "dQw4w9WgXcQ" } && TVScene.youTubeVideo(in: "https://notyoutube.com/watch?v=dQw4w9WgXcQ") == nil
}
let played = one.openYouTube("dQw4w9WgXcQ")
await until("YouTube link opens in the TV's app") { played && one.showing == "YouTube AdFree" && log(2).contains { $0.contains(#""contentId": "dQw4w9WgXcQ""#) } }

one.setBox(SavedBox(host: "127.0.0.4"))
await until("Virgin box connects, finds its input and gives its channel") { one.box?.channel == "101" && one.tv.box?.input == "com.webos.app.hdmi3" }
one.press("CHANNELUP")
await until("away from the box, channel keys go to the TV") { log(2).last == "button CHANNELUP" }
one.show(one.inputs[2])
await until("on the box's input, the box is live") { one.liveBox != nil }
["1", "0", "8", "GUIDE", "UP", "VOLUMEUP"].forEach(one.press)
await until("box keys go to the box, the rest to the TV") {
    let all = log(2).suffix(6)
    return Set(all) == ["box IRCODE NUM1", "box IRCODE NUM0", "box IRCODE NUM8", "box IRCODE GUIDE", "button UP", "button VOLUMEUP"]
        && all.filter { $0.hasPrefix("box") } == ["box IRCODE NUM1", "box IRCODE NUM0", "box IRCODE NUM8", "box IRCODE GUIDE"]
}
one.setBox(SavedBox(host: "127.0.0.4", input: "com.webos.app.hdmi3", arrows: true))
one.press("ENTER")
await until("arrows and OK can go to the box too") { log(2).last == "box IRCODE SELECT" }
one.box?.tune("999")
await until("a channel the box lacks says so") { one.box?.problem == "The box doesn't have that channel" }

let jellyfin = TVApp(id: "org.jellyfin.webos", title: "Jellyfin")
let film = TVScene(name: "Film night", steps: [.init(id: one.id, power: .on, app: jellyfin, volume: 20), .init(id: two.id, power: .off)])
await until("scene in words") { film.summary { [one.id: "Living Room", two.id: "Bedroom"][$0] } == "Living Room, Jellyfin, volume 20" }
var problems = await film.run(on: [one, two]) { $0.wake() }
await until("scene: one TV set up, the other off") { problems.isEmpty && one.showing == "Jellyfin" && one.volume == 20 && two.state == .standby }
problems = await TVScene(name: "Match", steps: [.init(id: one.id, power: .on, volume: 12, channel: "501"),
                                                .init(id: two.id, power: .on, input: TVApp(id: "HDMI_1", title: "PS5"))]).run(on: [one, two]) { $0.wake() }
await until("scene: wakes a TV, picks an input and a box channel") { problems.isEmpty && two.showing == "PS5" && one.box?.channel == "501" }
problems = await TVScene(name: "Odd", steps: [.init(id: two.id, power: .on, app: TVApp(id: "nope", title: "Nope"))]).run(on: [one, two]) { $0.wake() }
await until("scene: a missing app is reported") { problems == ["Bedroom doesn't have Nope"] }
one.setBox(nil)
await until("box can be removed") { one.box == nil && one.liveBox == nil }

for _ in 0..<5 { one.restart() }
await until("survives being reopened quickly") { one.isOn }
print("All passed")
exit(0)
