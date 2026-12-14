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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.content.spokenLabel)
    }

    // MARK: - Non-card states

    private var statusView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: entry.content.statusSymbolName)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(verbatim: entry.content.statusHeadline)
                .font(.subheadline)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = entry.content.statusDetail {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Text(entry.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Card layouts

    @ViewBuilder
    private func cardView(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: cardSize == .small ? 5 : 7) {
            header(card)

            switch card.layout {
            case .metric:
                metricBody(card)
            case .list:
                listBody(card)
            case .progress:
                progressBody(card)
            }

            Spacer(minLength: 0)
            footer(card)
        }
    }

    private func header(_ card: WidgetCard) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: card.resolvedIconName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(card.accent.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: card.title)
                    .font(.headline)
                    .lineLimit(1)
                if cardSize != .small, let subtitle = card.subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func metricBody(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let value = card.payload.value {
                Text(verbatim: value)
                    .font(cardSize == .small ? .title2 : .largeTitle)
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
        }

        let rows = Array(card.payload.rows.prefix(AgentCardContent.maxRows(for: .metric, size: cardSize)))
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    rowView(row, accent: card.accent.color)
                }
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
            VStack(alignment: .leading, spacing: cardSize == .small ? 5 : 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    rowView(row, accent: card.accent.color)
                }
            }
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
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    rowView(row, accent: card.accent.color)
                }
            }
        }
    }

    private func rowView(_ row: WidgetCardRow, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let symbol = row.tone.symbolName {
                    Image(systemName: symbol)
                        .font(.caption2)
                        .foregroundStyle(row.tone.color)
                }
                Text(verbatim: row.label)
                    .font(.caption)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let value = row.value {
                    Text(verbatim: value)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(row.tone.color)
                        .lineLimit(1)
                }
            }
            if let progress = row.progress {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(row.tone == .neutral ? accent : row.tone.color)
                    .scaleEffect(x: 1, y: 0.75, anchor: .center)
            }
        }
    }

    @ViewBuilder
    private func footer(_ card: WidgetCard) -> some View {
        if let updatedAt = card.updatedAt {
            HStack(spacing: 3) {
                Text(updatedAt, style: .relative)
                Text("widget.card.ago")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
            Text(entry.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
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
