import AppIntents
import SwiftUI
import WidgetKit

/// One selectable widget card offered in the iOS Edit Widget sheet.
struct WidgetCardEntity: AppEntity {

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.card.entity.type")
    static let defaultQuery = WidgetCardQuery()

    let id: String
    let title: String
    let subtitle: String?

    init(id: String, title: String, subtitle: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
    }

    init(card: WidgetCard) {
        self.id = card.id
        self.title = card.title
        self.subtitle = card.subtitle
    }

    var displayRepresentation: DisplayRepresentation {
        if let subtitle, !subtitle.isEmpty {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
        }
        return DisplayRepresentation(title: "\(title)")
    }
}

/// Fetches available cards from the orchestrator for the Edit Widget picker.
struct WidgetCardQuery: EntityQuery {

    func entities(for identifiers: [String]) async throws -> [WidgetCardEntity] {
        let wanted = Set(identifiers)
        guard !wanted.isEmpty else { return [] }
        let cards = (try? await QuickActions.live().widgetCards()) ?? []
        let matched = cards.filter { wanted.contains($0.id) }.map(WidgetCardEntity.init(card:))
        if matched.count == wanted.count {
            return matched
        }
        // Keep identifiers that were deleted or temporarily unreachable so the widget renders
        // an explicit unavailable state instead of silently switching to another card.
        let found = Set(matched.map(\.id))
        let missing = identifiers
            .filter { !found.contains($0) }
            .map { WidgetCardEntity(id: $0, title: $0) }
        return matched + missing
    }

    func suggestedEntities() async throws -> [WidgetCardEntity] {
        let cards = (try? await QuickActions.live().widgetCards()) ?? []
        return cards.map(WidgetCardEntity.init(card:))
    }

    func defaultResult() async -> WidgetCardEntity? {
        guard let cards = try? await QuickActions.live().widgetCards(),
              let preferred = AgentCardContent.preferredCard(from: cards)
        else { return nil }
        return WidgetCardEntity(card: preferred)
    }
}

/// Lets a person pin either `provider-quotas` or any agent-authored card per widget instance.
struct SelectWidgetCardIntent: WidgetConfigurationIntent {

    static let title: LocalizedStringResource = "widget.card.intent.title"
    static let description = IntentDescription("widget.card.intent.description")

    @Parameter(title: "widget.card.intent.card")
    var card: WidgetCardEntity?

    init() {}
}

/// One reading of a widget card, and when it was taken.
struct AgentCardEntry: TimelineEntry {
    let date: Date
    let content: AgentCardContent
}

/// Reads the configured card (or default `provider-quotas`) for `AgentCardWidget`.
struct AgentCardProvider: AppIntentTimelineProvider {

    /// Matches `FleetProvider`: asks the system to refresh every 15 minutes.
    static let refreshSeconds: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> AgentCardEntry {
        AgentCardEntry(date: Date(), content: .example)
    }

    func snapshot(for configuration: SelectWidgetCardIntent, in context: Context) async -> AgentCardEntry {
        // Gallery preview must never sign in or reveal real host data.
        if context.isPreview {
            return AgentCardEntry(date: Date(), content: .example)
        }
        let content = await AgentCardContent.load(
            selectedId: configuration.card?.id,
            selectedTitle: configuration.card?.title,
            using: QuickActions.live()
        )
        return AgentCardEntry(date: Date(), content: content)
    }

    func timeline(for configuration: SelectWidgetCardIntent, in context: Context) async -> Timeline<AgentCardEntry> {
        let content = await AgentCardContent.load(
            selectedId: configuration.card?.id,
            selectedTitle: configuration.card?.title,
            using: QuickActions.live()
        )
        let now = Date()
        return Timeline(
            entries: [AgentCardEntry(date: now, content: content)],
            policy: .after(now.addingTimeInterval(Self.refreshSeconds))
        )
    }
}

/// Configurable Home Screen widget for live provider quotas and agent-authored declarative cards.
struct AgentCardWidget: Widget {

    static let kind = AgentCardContent.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectWidgetCardIntent.self,
            provider: AgentCardProvider()
        ) { entry in
            AgentCardWidgetView(entry: entry)
        }
        .configurationDisplayName(Text("widget.card.name"))
        .description(Text("widget.card.description"))
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryRectangular
        ])
    }
}
