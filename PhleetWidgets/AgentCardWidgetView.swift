import AppIntents
import SwiftUI
import WidgetKit

/// Renders a declarative `WidgetCard` (metric, list, or progress) or an explicit non-card state.
struct AgentCardWidgetView: View {

    let entry: AgentCardEntry

    @Environment(\.widgetFamily) private var family

    private var cardSize: AgentCardSize {
        switch family {
        case .systemLarge: return .large
        case .systemMedium: return .medium
        default: return .small
        }
    }

    // Label the content and refresh separately so VoiceOver can activate the button.
    var body: some View {
        Group {
            switch entry.content.state {
            case .card(let card):
                cardView(card)
            case .signedOut, .unreachable, .empty, .notFound:
                statusView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    // MARK: - Non-card states

    private var statusView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: entry.content.statusSymbolName)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                if entry.content.state != .signedOut {
                    refreshButton
                }
            }
            Text(verbatim: entry.content.statusHeadline)
                .font(.subheadline)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: entry.content.spokenLabel))
            if let detail = entry.content.statusDetail {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Text(entry.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Card layouts

    @ViewBuilder
    private func cardView(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: cardSize == .large ? 7 : 4) {
            if cardSize == .large, let subtitle = card.subtitle {
                VStack(alignment: .leading, spacing: 1) {
                    header(card)
                    subtitleText(subtitle)
                        .accessibilityHidden(true)
                }
            } else {
                header(card)
            }

            Group {
                switch card.layout {
                case .metric:
                    metricBody(card)
                case .list:
                    listBody(card)
                case .progress:
                    progressBody(card)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func header(_ card: WidgetCard) -> some View {
        HStack(spacing: 4) {
            Image(systemName: card.resolvedIconName)
                .foregroundStyle(card.accent.color)
                .accessibilityHidden(true)
            Text(verbatim: card.title)
                .lineLimit(1)
                .accessibilityLabel(Text(verbatim: entry.content.spokenLabel))
            Spacer(minLength: 4)
            Text(card.updatedAt ?? entry.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .accessibilityHidden(true)
            refreshButton
        }
        .font(.subheadline.weight(.semibold))
    }

    private var refreshButton: some View {
        Button(intent: RefreshAgentCardIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("widget.card.refresh"))
    }

    private func subtitleText(_ subtitle: String) -> some View {
        Text(verbatim: subtitle)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder
    private func metricBody(_ card: WidgetCard) -> some View {
        let rows = Array(card.payload.rows.prefix(AgentCardContent.maxRows(for: .metric, size: cardSize)))
        if cardSize == .medium, !rows.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                metricValue(card)
                    .frame(maxWidth: 104, alignment: .leading)
                cardRows(rows, accent: card.accent.color, compact: true, valuePriority: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            metricValue(card)
            cardRows(rows, accent: card.accent.color)
        }
    }

    private func metricValue(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let value = card.payload.value {
                Text(verbatim: value)
                    .font(cardSize == .small ? .title2 : cardSize == .medium ? .title : .largeTitle)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if let delta = card.payload.delta {
                Text(verbatim: delta)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(card.accent.color)
                    .lineLimit(1)
            }
            if cardSize == .medium, let subtitle = card.subtitle {
                subtitleText(subtitle)
            }
        }
    }

    @ViewBuilder
    private func listBody(_ card: WidgetCard) -> some View {
        let rows = Array(card.payload.rows.prefix(AgentCardContent.maxRows(for: .list, size: cardSize)))
        if rows.isEmpty {
            if let value = card.payload.value {
                Text(verbatim: value)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        } else {
            cardRows(rows, accent: card.accent.color, compact: cardSize == .medium)
        }
    }

    @ViewBuilder
    private func progressBody(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let value = card.payload.value {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: value)
                        .font(cardSize == .small ? .title3 : .title2)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let delta = card.payload.delta {
                        Text(verbatim: delta)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let progress = card.payload.progress {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(card.accent.color)
            }
        }

        let rows = Array(card.payload.rows.prefix(AgentCardContent.maxRows(for: .progress, size: cardSize)))
        cardRows(rows, accent: card.accent.color)
    }

    @ViewBuilder
    private func cardRows(
        _ rows: [WidgetCardRow],
        accent: Color,
        compact: Bool = false,
        valuePriority: Double = 0
    ) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    rowView(row, accent: accent, compact: compact, valuePriority: valuePriority)
                }
            }
        }
    }

    private func rowView(_ row: WidgetCardRow, accent: Color, compact: Bool, valuePriority: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let symbol = row.tone.symbolName {
                    Image(systemName: symbol)
                        .foregroundStyle(row.tone.color)
                }
                Text(verbatim: row.label)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let value = row.value {
                    Text(verbatim: value)
                        .monospacedDigit()
                        .foregroundStyle(row.tone.color)
                        .lineLimit(1)
                        .layoutPriority(valuePriority)
                }
            }
            // A medium card has room for five 12pt text lines plus the bars and row gaps.
            .font(compact ? .system(size: 10) : .caption)
            .frame(height: compact ? 12 : nil)
            if let progress = row.progress {
                GeometryReader { geometry in
                    let fraction = CGFloat(min(max(progress, 0), 1))
                    Capsule()
                        .fill(Color.secondary.opacity(0.2))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(row.tone == .neutral ? accent : row.tone.color)
                                .frame(width: geometry.size.width * fraction)
                        }
                }
                .frame(height: 3)
            }
        }
    }
}

private extension WidgetAccent {

    var color: Color {
        switch self {
        case .neutral: return .primary
        case .blue: return .blue
        case .green: return .green
        case .amber: return .orange
        case .red: return .red
        case .purple: return .purple
        }
    }
}

private extension WidgetTone {

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .good: return .green
        case .warn: return .orange
        case .bad: return .red
        }
    }
}
