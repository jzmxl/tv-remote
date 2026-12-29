import AppIntents
import SwiftUI
import WidgetKit

@main
struct TVWidgets: WidgetBundle {
    var body: some Widget {
        TVRowsWidget()
        ScenesWidget()
        AllOffControl()
        MuteControl()
        SceneControl()
    }
}

private enum Paint {
    static let back = Color(red: 0.12, green: 0.12, blue: 0.14)
    static let key = Color(white: 0.23)
    static let scene = Color(red: 0.23, green: 0.21, blue: 0.40)
    static let red = Color(red: 0.97, green: 0.60, blue: 0.62)
}

struct SetupEntry<Setup: WidgetConfigurationIntent>: TimelineEntry {
    let date: Date
    let setup: Setup
}

/// The buttons never change by themselves, so one entry is enough.
struct Provider<Setup: WidgetConfigurationIntent>: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SetupEntry<Setup> { SetupEntry(date: .now, setup: Setup()) }
    func snapshot(for configuration: Setup, in context: Context) async -> SetupEntry<Setup> { SetupEntry(date: .now, setup: configuration) }
    func timeline(for configuration: Setup, in context: Context) async -> Timeline<SetupEntry<Setup>> {
        Timeline(entries: [SetupEntry(date: .now, setup: configuration)], policy: .never)
    }
}

private struct WidgetKey<Act: AppIntent>: View {
    let name: String
    var symbol: String?
    var fill = Paint.key
    var ink = Color.white
    let act: Act

    var body: some View {
        Button(intent: act) {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 17, weight: .semibold)) }
                else { Text(name).font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6) }
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 16).fill(fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

// MARK: Medium: a row for each TV

struct RowsSetup: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "TVs"
    static let description = IntentDescription("Type the names exactly as they are in the app.")
    @Parameter(title: "First TV", default: "Living Room") var first: String
    @Parameter(title: "Second TV", default: "Bedroom") var second: String
}

struct TVRowsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TVRows", intent: RowsSetup.self, provider: Provider<RowsSetup>()) { entry in
            VStack(spacing: 8) {
                row(entry.setup.first)
                if !entry.setup.second.isEmpty { row(entry.setup.second) }
            }
            .containerBackground(Paint.back, for: .widget)
        }
        .configurationDisplayName("TV keys")
        .description("Power, volume and mute for each TV.")
        .supportedFamilies([.systemMedium])
    }

    private func row(_ tv: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tv).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(white: 0.8)).lineLimit(1)
            HStack(spacing: 8) {
                WidgetKey(name: "\(tv) power", symbol: "power", ink: Paint.red, act: TVKeyIntent("power", tv: tv))
                WidgetKey(name: "\(tv) volume down", symbol: "minus", act: TVKeyIntent("down", tv: tv))
                WidgetKey(name: "\(tv) volume up", symbol: "plus", act: TVKeyIntent("up", tv: tv))
                WidgetKey(name: "\(tv) mute", symbol: "speaker.slash.fill", act: TVKeyIntent("mute", tv: tv))
            }
        }
    }
}

// MARK: Small: two scenes

struct ScenesSetup: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Scenes"
    static let description = IntentDescription("Type the names exactly as they are in the app.")
    @Parameter(title: "First scene", default: "Film night") var first: String
    @Parameter(title: "Second scene", default: "Bedtime") var second: String
}

struct ScenesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TVScenes", intent: ScenesSetup.self, provider: Provider<ScenesSetup>()) { entry in
            VStack(spacing: 8) {
                WidgetKey(name: entry.setup.first, fill: Paint.scene, act: TVSceneIntent(name: entry.setup.first))
                if !entry.setup.second.isEmpty { WidgetKey(name: entry.setup.second, act: TVSceneIntent(name: entry.setup.second)) }
            }
            .containerBackground(Paint.back, for: .widget)
        }
        .configurationDisplayName("TV scenes")
        .description("Run a scene with one tap.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: Control Centre, Lock Screen and Action button

struct AllOffControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "TVAllOff") {
            ControlWidgetButton(action: TVKeyIntent("off")) { Label("TVs off", systemImage: "power") }
        }
        .displayName("All TVs off")
    }
}

struct MuteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "TVMute") {
            ControlWidgetButton(action: TVKeyIntent("mute")) { Label("Mute TV", systemImage: "speaker.slash.fill") }
        }
        .displayName("Mute TV")
    }
}

struct SceneControlSetup: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "TV scene"
    @Parameter(title: "Scene", default: "Film night") var scene: String
}

struct SceneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "TVScene", intent: SceneControlSetup.self) { setup in
            ControlWidgetButton(action: TVSceneIntent(name: setup.scene)) { Label(setup.scene, systemImage: "play.tv") }
        }
        .displayName("TV scene")
    }
}
