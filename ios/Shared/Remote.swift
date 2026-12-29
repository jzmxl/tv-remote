import AppIntents

/// Something to do to the TVs from outside the app: Siri, Shortcuts, a widget or Control Centre.
enum TVCommand: Sendable {
    case allOff
    case turnOn(String), turnOff(String), togglePower(String?)
    case mute(String?)
    case volume(Int, String?), step(Int, String?)
    case open(TVAppName, String?)
    case scene(String)
}

struct TVAppName: Sendable { let id: String, title: String }

struct TVProblem: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

/// The app fills this in when it starts. In the widget's own process it stays empty.
enum Remote {
    @MainActor static var perform: ((TVCommand) async throws -> String)?

    @MainActor @discardableResult
    static func run(_ command: TVCommand) async throws -> String {
        guard let perform else { throw TVProblem(text: "Open TV Remote once first") }
        return try await perform(command)
    }
}

// A sideloaded widget can't share saved data with its app. iOS runs these audio intents inside the app,
// which already knows the TVs, so the widget only has to pass on a name.

struct TVKeyIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Press a TV key"
    static let isDiscoverable = false

    @Parameter(title: "TV") var tv: String
    @Parameter(title: "Key") var key: String

    init() {}
    init(_ key: String, tv: String = "") {
        self.key = key
        self.tv = tv
    }

    func perform() async throws -> some IntentResult {
        let which = tv.isEmpty ? nil : tv
        switch key {
        case "power": try await Remote.run(.togglePower(which))
        case "mute": try await Remote.run(.mute(which))
        case "up": try await Remote.run(.step(2, which))
        case "down": try await Remote.run(.step(-2, which))
        default: try await Remote.run(.allOff)
        }
        return .result()
    }
}

struct TVSceneIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Run a TV scene by name"
    static let isDiscoverable = false

    @Parameter(title: "Scene") var name: String

    init() {}
    init(name: String) { self.name = name }

    func perform() async throws -> some IntentResult {
        try await Remote.run(.scene(name))
        return .result()
    }
}
