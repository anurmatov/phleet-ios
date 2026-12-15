import AppIntents
import WidgetKit

/// Refreshes agent cards without opening the app; the timeline provider owns all data loading.
struct RefreshAgentCardIntent: AppIntent {
    static let title: LocalizedStringResource = "widget.card.refresh"
    static let openAppWhenRun = false
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        perform { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
    }

    func perform(reloadTimelines: (String) -> Void) -> some IntentResult {
        reloadTimelines(AgentCardContent.widgetKind)
        return .result()
    }
}
