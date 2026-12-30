import Foundation

/// One tap that sets up any of the TVs.
struct TVScene: Codable, Identifiable, Hashable, Sendable {
    var id = UUID().uuidString
    var name: String
    var steps: [Step]

    struct Step: Codable, Hashable, Identifiable, Sendable {
        enum Power: String, Codable, CaseIterable, Sendable { case leave, on, off }
        /// The TV's own id.
        var id: String
        var power = Power.leave
        var app: TVApp?
        /// An input's id and name. Takes the place of an app.
        var input: TVApp?
        var volume: Int?
        var channel: String?
        /// The channel is for the Sky box rather than the Virgin one.
        var sky: Bool?
    }

    func summary(_ name: (String) -> String?) -> String {
        let used = steps.filter { $0.power != .leave && name($0.id) != nil }
        if used.isEmpty { return "Nothing set yet" }
        if used.allSatisfy({ $0.power == .off }) {
            return used.count == 1 ? "\(name(used[0].id)!) off" : used.count == 2 ? "Both TVs off" : "\(used.count) TVs off"
        }
        return used.filter { $0.power == .on }.map { step in
            let what = step.channel.map { $0.isEmpty ? (step.sky == true ? "Sky box" : "Virgin box") : "Channel " + $0 } ?? step.app?.title ?? step.input?.title
            return [used.count > 1 ? name(step.id)! : nil, what ?? "On", step.volume.map { "volume \($0)" }].compactMap { $0 }.joined(separator: ", ")
        }
        .joined(separator: "; ")
    }

    /// Runs every step at once. Returns what went wrong, in words.
    @MainActor
    func run(on links: [TVLink], wake: @escaping @MainActor (TVLink) -> Void) async -> [String] {
        await withTaskGroup(of: String?.self) { group in
            for step in steps {
                guard step.power != .leave, let link = links.first(where: { $0.id == step.id }) else { continue }
                group.addTask { @MainActor in await Self.run(step, on: link, wake: wake) }
            }
            var problems: [String] = []
            for await problem in group { if let problem { problems.append(problem) } }
            return problems
        }
    }

    @MainActor
    private static func run(_ step: Step, on link: TVLink, wake: @MainActor (TVLink) -> Void) async -> String? {
        if step.power == .off {
            if link.isOn { link.turnOff() }
            return nil
        }
        if !link.isOn {
            wake(link)
            guard await wait(20, until: { link.isOn }) else { return "\(link.tv.name) didn't turn on" }
        }
        // A TV that has only just connected needs a moment to list its apps.
        if step.app != nil { _ = await wait(8) { !link.apps.isEmpty } }
        if step.input != nil || step.channel != nil { _ = await wait(8) { !link.inputs.isEmpty } }
        if let level = step.volume { link.setVolume(level) }
        if let channel = step.channel, let box = step.sky == true ? link.tv.sky : link.tv.virgin {
            if let input = link.inputs.first(where: { $0.appID == box.input }) { link.show(input) }
            if channel.isEmpty { return nil }
            guard await link.tune(channel) else { return "The \(step.sky == true ? "Sky" : "Virgin") box on \(link.tv.name) didn't answer" }
        } else if let app = step.app {
            guard let here = link.match(app) else { return "\(link.tv.name) doesn't have \(app.title)" }
            link.launch(here)
        } else if let input = step.input {
            guard let here = link.inputs.first(where: { $0.id == input.id }) else { return "\(link.tv.name) doesn't have \(input.title)" }
            link.show(here)
        }
        return nil
    }

    @MainActor
    static func wait(_ seconds: Double, until ready: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !ready() {
            guard Date() < end else { return false }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return true
    }

    /// The video id in any kind of YouTube link.
    static func youTubeVideo(in text: String) -> String? {
        guard let link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let host = link.host?.lowercased(),
              host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        let parts = link.path.split(separator: "/").map(String.init)
        let found = link.queryItems?.first { $0.name == "v" }?.value
            ?? (host == "youtu.be" ? parts.first : nil)
            ?? (["shorts", "live", "embed"].contains(parts.first) ? parts.dropFirst().first : nil)
        guard let found, found.count == 11, found.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { return nil }
        return found
    }
}
