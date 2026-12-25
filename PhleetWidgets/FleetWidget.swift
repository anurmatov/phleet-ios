import SwiftUI
import WidgetKit

/// One reading of the fleet, and when it was taken.
struct FleetEntry: TimelineEntry {
    let date: Date
    let content: GlanceContent
}

/// Reads the fleet for the widget.
///
/// The widget signs in on its own, from the sign-in the app keeps in the app group, the same way
/// a shortcut does: one token minted for the read and kept nowhere. It never writes anything —
/// not to the server, and not to the credential.
///
/// Each reading requests the saved refresh cadence. WidgetKit decides when it runs.
struct FleetProvider: TimelineProvider {

    func placeholder(in context: Context) -> FleetEntry {
        FleetEntry(date: Date(), content: .example)
    }

    func getSnapshot(in context: Context, completion: @escaping (FleetEntry) -> Void) {
        // The gallery shows an example: it must not sign in, and must not show one person's
        // fleet in a picker.
        if context.isPreview {
            completion(FleetEntry(date: Date(), content: .example))
            return
        }
        Task {
            let content = await Self.readContent()
            completion(FleetEntry(date: Date(), content: content))
        }
    }

    private static func readContent() async -> GlanceContent {
        await GlanceContent.load(using: QuickActions.live(
            readSeenPositions: { WidgetPreferences.shared.seenPositions(for: $0) }
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FleetEntry>) -> Void) {
        Task {
            let content = await Self.readContent()
            let now = Date()
            let cadence = WidgetPreferences.shared.cadence
            completion(
                Timeline(
                    entries: [FleetEntry(date: now, content: content)],
                    policy: .after(now.addingTimeInterval(cadence.seconds))
                )
            )
        }
    }
}

/// The fleet at a glance, on the home screen and the lock screen.
struct FleetWidget: Widget {

    static let kind = "FleetWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: FleetProvider()) { entry in
            FleetWidgetView(entry: entry)
        }
        .configurationDisplayName(Text("glance.widget.name"))
        .description(Text("glance.widget.description"))
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

@main
struct PhleetWidgets: WidgetBundle {
    var body: some Widget {
        FleetWidget()
        AgentCardWidget()
    }
}
