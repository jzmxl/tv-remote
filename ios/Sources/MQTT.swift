import Foundation

/// The small part of MQTT 3.1.1 that Virgin's service needs, carried over a WebSocket.
@MainActor
final class MQTTClient {
    enum Problem: Error { case refused(Int), closed }

    var received: ((_ topic: String, _ message: Data) -> Void)?
    private let wire: any Wire
    private var buffer = Data()
    private var nextID: UInt16 = 0

    init(_ wire: any Wire) { self.wire = wire }

    func connect(clientID: String, user: String, password: String) async throws {
        var body = Self.text("MQTT") + Data([4, 0xC2, 0, 60])
        body += Self.text(clientID) + Self.text(user) + Self.text(password)
        send(0x10, body)
        let (kind, answer) = try await next()
        guard kind >> 4 == 2, answer.count == 2 else { throw Problem.closed }
        if answer[1] != 0 { throw Problem.refused(Int(answer[1])) }
    }

    func subscribe(_ topics: [String]) {
        let topicList = topics.reduce(Data()) { $0 + Self.text($1) + Data([0]) }
        send(0x82, newID() + topicList)
    }

    /// Virgin's own clients send with "exactly once" delivery, so a key press is never doubled.
    func publish(_ topic: String, _ message: Data) {
        send(0x34, Self.text(topic) + newID() + message)
    }

    func ping() { send(0xC0, Data()) }
    func close() { wire.close() }

    /// Handles messages until the connection ends.
    func listen() async throws {
        while true {
            let (kind, body) = try await next()
            switch kind >> 4 {
            case 3: // A message.
                guard body.count >= 2 else { continue }
                let length = Int(body[0]) << 8 | Int(body[1])
                let quality = (kind >> 1) & 3
                let start = 2 + length + (quality > 0 ? 2 : 0)
                guard body.count >= start else { continue }
                if quality > 0 { send(quality == 1 ? 0x40 : 0x50, Data(body[(2 + length)..<start])) }
                received?(String(decoding: body[2..<(2 + length)], as: UTF8.self), Data(body[start...]))
            case 5: send(0x62, body) // It has our message, so release it.
            case 6: send(0x70, body)
            default: break
            }
        }
    }

    private func next() async throws -> (UInt8, Data) {
        while true {
            if let packet = takePacket() { return packet }
            buffer += try await wire.receiveData()
        }
    }

    private func takePacket() -> (UInt8, Data)? {
        guard buffer.count >= 2 else { return nil }
        var length = 0, shift = 0, at = 1
        while true {
            guard at < buffer.count, at < 5 else { return nil }
            let byte = buffer[at]
            length |= Int(byte & 0x7F) << shift
            shift += 7
            at += 1
            if byte & 0x80 == 0 { break }
        }
        guard buffer.count >= at + length else { return nil }
        let packet = (buffer[0], Data(buffer[at..<(at + length)]))
        buffer = Data(buffer[(at + length)...])
        return packet
    }

    private func send(_ kind: UInt8, _ body: Data) {
        var head = Data([kind]), left = body.count
        repeat {
            let byte = UInt8(left & 0x7F)
            left >>= 7
            head.append(left > 0 ? byte | 0x80 : byte)
        } while left > 0
        wire.send(head + body)
    }

    private func newID() -> Data {
        nextID = nextID == .max ? 1 : nextID + 1
        return Data([UInt8(nextID >> 8), UInt8(nextID & 0xFF)])
    }

    private static func text(_ string: String) -> Data {
        let bytes = Data(string.utf8)
        return Data([UInt8(bytes.count >> 8 & 0xFF), UInt8(bytes.count & 0xFF)]) + bytes
    }
}
