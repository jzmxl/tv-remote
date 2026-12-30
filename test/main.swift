// Runs the app's real connection code against two pretend TVs. See run.sh.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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

    func send(_ data: Data) {
        try? input.fileHandleForWriting.write(contentsOf: Data("{\"b\":\"\(data.base64EncodedString())\"}\n".utf8))
    }

    func receiveData() async throws -> Data {
        guard let line = await lines.next(),
              let object = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) as? [String: String],
              let data = object["b"].flatMap({ Data(base64Encoded: $0) }) else { throw LinkError.closed }
        return data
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

// Virgin TV 360
var kept: Data?
let store = VirginAccount.Store(load: { kept }, save: { kept = $0 })
let address = URL(string: "http://127.0.0.4:8360")!
func saved() -> VirginAccount.Session? { kept.flatMap { try? JSONDecoder().decode(VirginAccount.Session.self, from: $0) } }
await until("reads the sign-in key however the page stores it") {
    VirginAccount.token(from: "\"first\"") == "first" && VirginAccount.token(from: "first") == "first" && VirginAccount.token(from: "null") == nil
}
let blankCookie = "ACCESSTOKEN=;Version=1;Domain=virginmedia.com;Path=/;Secure;Max-Age=0;HttpOnly; Expires: Wed, 21 Oct 2015 00:00:00 GMT"
await until("a blank cookie beside the real one is ignored, in any order") {
    ["ACCESSTOKEN=ey.J-a_b;Path=/, \(blankCookie), CLAIMSTOKEN=x", "\(blankCookie), CLAIMSTOKEN=x;Expires=Wed, 30-Dec-2026 09:00:00 GMT, ACCESSTOKEN=ey.J-a_b;Path=/"]
        .allSatisfy { VirginAccount.cookies(in: $0) == ["ACCESSTOKEN": "ey.J-a_b", "CLAIMSTOKEN": "x"] } && VirginAccount.cookies(in: blankCookie).isEmpty
}
var virgin = VirginAccount(home: address, store: store, open: Test.opener)
virgin.start()
await until("Virgin: does nothing until signed in") { virgin.state == .signedOut && log(4).isEmpty }
virgin.signIn(token: "made-up")
await until("Virgin: a used or wrong key asks to sign in again") { virgin.state == .signInAgain && kept == nil }
virgin.signIn(token: "first")
await until("Virgin: signs in, finds the box and what is on") { virgin.state == .ready && virgin.boxes.first?.showing == "101 BBC One HD" }
await until("Virgin: the next key is saved, not the used one") { saved()?.refreshToken == "key-2" && saved()?.household == "house_gb" }
one.virgin = virgin
let boxID = virgin.boxes[0].id
one.tv.virgin = SavedBox(id: boxID, input: one.input(named: "virgin")?.appID)
await until("the box's input is found by its name") { one.tv.virgin?.input == "com.webos.app.hdmi3" }
one.press("CHANNELUP")
await until("away from the box, channel keys go to the TV") { log(2).last == "button CHANNELUP" }
one.show(one.inputs[2])
await until("on the box's input, the box is live") { one.liveBox != nil }
["1", "0", "8", "GUIDE", "UP", "ENTER", "BACK", "VOLUMEUP"].forEach(one.press)
await until("box keys go to the box once each and in order, volume to the TV") {
    log(4).filter { $0.hasPrefix("key") } == ["1", "0", "8", "Guide", "ArrowUp", "Enter", "Escape"].map { "key " + $0 } && log(2).last == "button VOLUMEUP"
}
["MENU", "DOWN", "ENTER"].forEach(one.press)
await until("in the TV's own menu, arrows go to the TV") { Array(log(2).suffix(3)) == ["button MENU", "button DOWN", "button ENTER"] }
virgin.press("Power", on: boxID)
await until("box goes to standby") { one.liveBox?.asleep == true }

// The app was closed: the saved key and cookies carry on without another sign-in.
virgin.stop()
let refreshes = log(4).filter { $0.hasPrefix("refresh") }.count
virgin = VirginAccount(home: address, store: store, open: Test.opener)
one.virgin = virgin
virgin.start()
await until("Virgin: reopening doesn't use up another key") { virgin.state == .ready && log(4).filter { $0.hasPrefix("refresh") }.count == refreshes }
// What version 1.2.1 left on the phone: a good key, but a useless cookie. It should mend itself without signing in again.
if var blank = saved() { blank.cookies = ["ACCESSTOKEN": ""]; blank.spare = nil; virgin.stop(); kept = try! JSONEncoder().encode(blank) }
virgin = VirginAccount(home: address, store: store, open: Test.opener)
one.virgin = virgin
virgin.start()
await until("Virgin: a blank saved cookie mends itself") { virgin.state == .ready && virgin.boxes.count == 1 && saved()?.refreshToken == "key-3" }
if var stale = saved() { stale.spare = nil; stale.cookies = ["ACCESSTOKEN": "stale"]; virgin.stop(); kept = try! JSONEncoder().encode(stale) }
virgin = VirginAccount(home: address, store: store, open: Test.opener)
one.virgin = virgin
virgin.start()
await until("Virgin: an expired sign-in renews itself") { virgin.state == .ready && saved()?.refreshToken == "key-4" }

// A TV saved by version 1.1, with its TiVo settings, must keep its pairing.
let old = #"{"id":"a","name":"NANO81T6A","host":"192.168.0.103","key":"paired","macs":[],"unsigned":true,"box":{"host":"192.168.0.9","arrows":true}}"#
await until("TVs saved by version 1.1 stay paired") {
    let tv = try? JSONDecoder().decode(SavedTV.self, from: Data(old.utf8))
    return tv?.key == "paired" && tv?.virgin == nil
}

let jellyfin = TVApp(id: "org.jellyfin.webos", title: "Jellyfin")
let film = TVScene(name: "Film night", steps: [.init(id: one.id, power: .on, app: jellyfin, volume: 20), .init(id: two.id, power: .off)])
await until("scene in words") { film.summary { [one.id: "Living Room", two.id: "Bedroom"][$0] } == "Living Room, Jellyfin, volume 20" }
var problems = await film.run(on: [one, two]) { $0.wake() }
await until("scene: one TV set up, the other off") { problems.isEmpty && one.showing == "Jellyfin" && one.volume == 20 && two.state == .standby }
problems = await TVScene(name: "Match", steps: [.init(id: one.id, power: .on, volume: 12, channel: "501"),
                                                .init(id: two.id, power: .on, input: TVApp(id: "HDMI_1", title: "PS5"))]).run(on: [one, two]) { $0.wake() }
await until("scene: wakes a TV, picks an input and a box channel") { problems.isEmpty && two.showing == "PS5" && virgin.boxes[0].showing == "501 Sky Sports" }
problems = await TVScene(name: "Odd", steps: [.init(id: two.id, power: .on, app: TVApp(id: "nope", title: "Nope"))]).run(on: [one, two]) { $0.wake() }
await until("scene: a missing app is reported") { problems == ["Bedroom doesn't have Nope"] }
await until("the biggest icon that can be fetched is found for each app") { one.icons["netflix"] == "/icons/netflix.png" && one.icons.count == 8 }

// Sky Q
let skyFound = await SkyLink.identify("127.0.0.6"), miniFound = await SkyLink.identify("127.0.0.7"), noSky = await SkyLink.identify("127.0.0.9")
await until("Sky: a main box and a Mini are told apart") { skyFound?.name == "Sky Q main box" && miniFound?.name == "Sky Q Mini" && noSky == nil }
one.setSky(SavedBox(id: "127.0.0.6", input: "com.webos.app.hdmi1"))
await until("Sky: finds what is on, without signing in") { one.sky?.power == .on && one.sky?.showing == "101 BBC One HD" }
one.press("CHANNELUP")
await until("Sky: on the Virgin input, keys still go to the Virgin box") { log(4).last == "key ChannelUp" && log(5).isEmpty }
one.show(one.inputs[0])
await until("Sky: on its own input, the Sky box is live") { one.liveBox?.brand == "Sky" }
["4", "0", "1", "GUIDE", "UP", "ENTER", "BACK", "LIST", "VOLUMEUP"].forEach(one.press)
await until("Sky: keys go to the box once each and in order, volume to the TV") {
    log(5) == ["52", "48", "49", "11", "16", "1", "2", "241"].map { "sky " + $0 } && log(2).last == "button VOLUMEUP"
}
await until("Sky: the new channel shows", 12) { one.liveBox?.showing == "401 SkySp Main HD" }
["MENU", "UP"].forEach(one.press)
await until("Sky: in the TV's own menu, arrows go to the TV") { log(2).last == "button UP" && log(5).count == 8 }
one.press("SKYPOWER")
await until("Sky: standby is noticed", 12) { one.liveBox?.asleep == true }
problems = await TVScene(name: "News", steps: [.init(id: one.id, power: .on, channel: "103", sky: true)]).run(on: [one, two]) { $0.wake() }
await until("Sky: a scene wakes the box and changes channel", 12) { problems.isEmpty && one.liveBox?.showing == "103 ITV1 HD" }
let miniLink = SkyLink("127.0.0.7", open: Test.opener), lost = SkyLink("127.0.0.9", open: Test.opener)
miniLink.start(); lost.start()
await until("Sky: a Mini works, though it won't say what is on") { miniLink.power == .on && miniLink.showing.isEmpty }
await until("Sky: a box that isn't there shows as off") { lost.power == .off }
lost.press(1)
await until("Sky: a key that didn't get through is noticed") { lost.missed == 1 }
for _ in 0..<30 { miniLink.press(16) }
miniLink.stop(); lost.stop(); one.setSky(nil)
await until("Sky: box can be removed") { one.sky == nil && one.liveBox == nil }

virgin.signOut()
await until("signing out forgets the account") { kept == nil && one.liveBox == nil && virgin.state == .signedOut }

for _ in 0..<5 { one.restart() }
await until("survives being reopened quickly") { one.isOn }
print("All passed")
exit(0)
