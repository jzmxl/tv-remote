import AppIntents

// Siri, Shortcuts and the Action button.

struct TVChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV"
    static let defaultQuery = TVChoiceQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct TVChoiceQuery: EntityQuery {
    @MainActor private var all: [TVChoice] { Hub.shared.links.map { TVChoice(id: $0.id, name: $0.tv.name) } }
    @MainActor func entities(for identifiers: [String]) async throws -> [TVChoice] { all.filter { identifiers.contains($0.id) } }
    @MainActor func suggestedEntities() async throws -> [TVChoice] { all }
}

struct SceneChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneChoiceQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SceneChoiceQuery: EntityQuery {
    @MainActor private var all: [SceneChoice] { Hub.shared.scenes.map { SceneChoice(id: $0.id, name: $0.name) } }
    @MainActor func entities(for identifiers: [String]) async throws -> [SceneChoice] { all.filter { identifiers.contains($0.id) } }
    @MainActor func suggestedEntities() async throws -> [SceneChoice] { all }
}

struct AppChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "TV app"
    static let defaultQuery = AppChoiceQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AppChoiceQuery: EntityQuery {
    @MainActor private var all: [AppChoice] { Hub.shared.knownApps.map { AppChoice(id: $0.id, name: $0.title) } }
    @MainActor func entities(for identifiers: [String]) async throws -> [AppChoice] { all.filter { identifiers.contains($0.id) } }
    @MainActor func suggestedEntities() async throws -> [AppChoice] { all }
}

struct AllTVsOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn off all TVs"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.allOff)
        return .result(dialog: "\(text)")
    }
}

struct TurnTVOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn off a TV"
    @Parameter(title: "TV") var tv: TVChoice
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.turnOff(tv.id))
        return .result(dialog: "\(text)")
    }
}

struct TurnTVOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn on a TV"
    @Parameter(title: "TV") var tv: TVChoice
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.turnOn(tv.id))
        return .result(dialog: "\(text)")
    }
}

struct OpenTVAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open an app on the TV"
    static let description = IntentDescription("Leave the TV empty to use the ones chosen in the app.")
    @Parameter(title: "App") var app: AppChoice
    @Parameter(title: "TV") var tv: TVChoice?
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$app) on \(\.$tv)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.open(TVAppName(id: app.id, title: app.name), tv?.id))
        return .result(dialog: "\(text)")
    }
}

struct TVVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set the TV volume"
    @Parameter(title: "Volume", inclusiveRange: (0, 100)) var level: Int
    @Parameter(title: "TV") var tv: TVChoice?
    static var parameterSummary: some ParameterSummary { Summary("Set the volume to \(\.$level) on \(\.$tv)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.volume(level, tv?.id))
        return .result(dialog: "\(text)")
    }
}

struct MuteTVIntent: AppIntent {
    static let title: LocalizedStringResource = "Mute or unmute the TV"
    @Parameter(title: "TV") var tv: TVChoice?
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.mute(tv?.id))
        return .result(dialog: "\(text)")
    }
}

struct RunTVSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a TV scene"
    @Parameter(title: "Scene") var scene: SceneChoice
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await Remote.run(.scene(scene.name))
        return .result(dialog: "\(text)")
    }
}

/// iOS needs the app's name in each phrase. It also answers to "Telly", which is set in project.yml.
struct TVShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AllTVsOffIntent(), phrases: ["Turn off \(.applicationName)", "Turn off all TVs with \(.applicationName)"],
                    shortTitle: "All TVs off", systemImageName: "power")
        AppShortcut(intent: RunTVSceneIntent(), phrases: ["Start \(\.$scene) on \(.applicationName)", "\(.applicationName) \(\.$scene)"],
                    shortTitle: "Run a scene", systemImageName: "play.tv")
        AppShortcut(intent: OpenTVAppIntent(), phrases: ["Open \(\.$app) on \(.applicationName)", "Put \(\.$app) on \(.applicationName)"],
                    shortTitle: "Open an app", systemImageName: "square.grid.2x2")
        AppShortcut(intent: TurnTVOnIntent(), phrases: ["Turn on \(\.$tv) \(.applicationName)", "Turn on \(\.$tv) with \(.applicationName)"],
                    shortTitle: "Turn on a TV", systemImageName: "tv")
        AppShortcut(intent: TurnTVOffIntent(), phrases: ["Turn off \(\.$tv) \(.applicationName)", "Turn off \(\.$tv) with \(.applicationName)"],
                    shortTitle: "Turn off a TV", systemImageName: "tv.slash")
        AppShortcut(intent: MuteTVIntent(), phrases: ["Mute \(.applicationName)", "Unmute \(.applicationName)"],
                    shortTitle: "Mute", systemImageName: "speaker.slash")
        AppShortcut(intent: TVVolumeIntent(), phrases: ["Set \(.applicationName) volume", "Change \(.applicationName) volume"],
                    shortTitle: "Volume", systemImageName: "speaker.wave.2")
    }
}
