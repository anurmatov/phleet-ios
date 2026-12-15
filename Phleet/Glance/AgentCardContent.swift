import Foundation

/// Size classes supported by `AgentCardWidget`, kept independent of WidgetKit so row-budget rules
/// can be verified in the app's unit test target.
enum AgentCardSize: Equatable, Sendable {
    case small
    case medium
    case large
}

/// What `AgentCardWidget` shows: a loaded declarative card, or a clear reason none is shown.
///
/// Kept free of WidgetKit so all state transitions, default selection, and VoiceOver labels are
/// unit-tested directly in `PhleetTests`.
struct AgentCardContent: Equatable, Sendable {

    /// Shared `WidgetCenter` kind identifier used by both `AgentCardWidget` and app refresh hooks.
    static let widgetKind = "AgentCardWidget"

    enum State: Equatable, Sendable {
        /// A card was fetched from the orchestrator.
        case card(WidgetCard)
        /// No sign-in this phone's extensions can read.
        case signedOut
        /// The orchestrator did not answer or returned an error.
        case unreachable
        /// The orchestrator answered, but has no widget cards (or is older than `/api/widgets`).
        case empty
        /// The specifically configured card no longer exists (404).
        case notFound(cardTitle: String?)
    }

    let state: State

    static let signedOut = AgentCardContent(state: .signedOut)
    static let unreachable = AgentCardContent(state: .unreachable)
    static let empty = AgentCardContent(state: .empty)

    static func notFound(cardTitle: String? = nil) -> AgentCardContent {
        let trimmed = cardTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentCardContent(state: .notFound(cardTitle: trimmed?.isEmpty == true ? nil : trimmed))
    }

    /// Synthetic preview card shown in the widget gallery and before first load.
    /// Never signs in and carries no real host or account data.
    static let exampleCard = WidgetCard(
        id: WidgetCard.providerQuotasID,
        title: "Provider Quotas",
        subtitle: "3 providers",
        accent: .blue,
        icon: "gauge.with.dots.needle.67percent",
        layout: .list,
        readOnly: true,
        createdByAgent: "system",
        updatedAt: nil,
        payload: WidgetCardPayload(
            rows: [
                WidgetCardRow(label: "Claude 5h", value: "73% left · 1h", progress: 0.73, tone: .good),
                WidgetCardRow(label: "Codex 7d", value: "84% left · 4d", progress: 0.84, tone: .good),
                WidgetCardRow(label: "Gemini 5h", value: "35% left · 2h", progress: 0.35, tone: .warn)
            ]
        )
    )

    static let example = AgentCardContent(state: .card(exampleCard))

    /// Picks the default card when the widget has not been pinned to a specific card:
    /// prefers `provider-quotas` when present, otherwise the first available card.
    static func preferredCard(from cards: [WidgetCard]) -> WidgetCard? {
        cards.first { $0.id == WidgetCard.providerQuotasID } ?? cards.first
    }

    /// Maximum rows displayed for a layout and widget size so rows never clip.
    static func maxRows(for layout: WidgetLayout, size: AgentCardSize) -> Int {
        switch (layout, size) {
        case (.list, .small): return 3
        case (.list, .medium): return 5
        case (.list, .large): return 6
        case (.metric, .small): return 2
        case (.metric, .medium), (.metric, .large): return 3
        case (.progress, .small): return 1
        case (.progress, .medium): return 2
        case (.progress, .large): return 4
        }
    }

    /// Loads either the configured card (`GET /api/widgets/{id}`) or the preferred default card
    /// (`GET /api/widgets`) without ever fabricating zero data on failure.
    static func load(
        selectedId: String?,
        selectedTitle: String? = nil,
        using actions: QuickActions
    ) async -> AgentCardContent {
        let trimmedId = selectedId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            if !trimmedId.isEmpty {
                if let card = try await actions.widgetCard(id: trimmedId) {
                    return AgentCardContent(state: .card(card))
                }
                return .notFound(cardTitle: selectedTitle)
            }
            let cards = try await actions.widgetCards()
            if let preferred = preferredCard(from: cards) {
                return AgentCardContent(state: .card(preferred))
            }
            return .empty
        } catch QuickActions.Failure.signedOut {
            return .signedOut
        } catch {
            return .unreachable
        }
    }

    // MARK: - Words and symbols

    /// Symbol shown for non-card states.
    var statusSymbolName: String {
        switch state {
        case .card(let card):
            return card.resolvedIconName
        case .signedOut:
            return "person.crop.circle.badge.questionmark"
        case .unreachable:
            return "wifi.slash"
        case .empty:
            return WidgetCard.fallbackIconName
        case .notFound:
            return "questionmark.square.dashed"
        }
    }

    /// Headline shown for non-card states.
    var statusHeadline: String {
        switch state {
        case .card(let card):
            return card.title
        case .signedOut:
            return String(localized: "glance.signedOut", bundle: .main)
        case .unreachable:
            return String(localized: "glance.unreachable", bundle: .main)
        case .empty:
            return String(localized: "widget.card.empty", bundle: .main)
        case .notFound:
            return String(localized: "widget.card.notFound", bundle: .main)
        }
    }

    /// Secondary guidance shown for non-card states that offer a next step.
    var statusDetail: String? {
        switch state {
        case .notFound:
            return String(localized: "widget.card.notFound.hint", bundle: .main)
        case .card, .signedOut, .unreachable, .empty:
            return nil
        }
    }

    /// Complete VoiceOver description, pairing row tones with spoken words rather than colour alone.
    var spokenLabel: String {
        switch state {
        case .signedOut, .unreachable, .empty:
            return statusHeadline
        case .notFound(let cardTitle):
            var parts: [String] = []
            if let cardTitle { parts.append(cardTitle) }
            parts.append(statusHeadline)
            if let detail = statusDetail { parts.append(detail) }
            return parts.joined(separator: ". ")
        case .card(let card):
            var parts = [card.title]
            if let subtitle = card.subtitle { parts.append(subtitle) }
            if let value = card.payload.value { parts.append(value) }
            if let delta = card.payload.delta { parts.append(delta) }
            if let progress = card.payload.progress {
                parts.append("\(Int((progress * 100).rounded()))%")
            }
            for row in card.payload.rows {
                var rowParts = [row.label]
                if let value = row.value {
                    rowParts.append(value)
                } else if let progress = row.progress {
                    rowParts.append("\(Int((progress * 100).rounded()))%")
                }
                if let tone = row.tone.accessibleLabel { rowParts.append(tone) }
                parts.append(rowParts.joined(separator: ", "))
            }
            return parts.joined(separator: ". ")
        }
    }
}
