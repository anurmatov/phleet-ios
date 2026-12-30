import AppIntents
import SwiftUI
import WidgetKit

/// Renders a declarative `WidgetCard` or an explicit non-card state.
struct AgentCardWidgetView: View {

    let entry: AgentCardEntry

    @Environment(\.widgetFamily) private var family

    private var cardSize: AgentCardSize {
        switch family {
        case .accessoryRectangular: return .accessory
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
                if cardSize == .accessory {
                    accessory(card)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: entry.content.spokenLabel))
                } else {
                    cardView(card)
                }
            case .signedOut, .unreachable, .empty, .notFound:
                if cardSize == .accessory {
                    Text(verbatim: entry.content.statusHeadline).font(.caption)
                } else {
                    statusView
                }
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
                if card.layout == .grid || card.layout == .table ||
                    card.payload.sparkline != nil || card.payload.segments != nil {
                    ViewThatFits(in: .vertical) {
                        richBody(card, compact: false).fixedSize(horizontal: false, vertical: true)
                        richBody(card, compact: true)
                    }
                } else {
                    switch card.layout {
                    case .metric: metricBody(card)
                    case .progress: progressBody(card)
                    default: listBody(card)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func accessory(_ card: WidgetCard) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: card.title).bold()
            if let value = card.payload.value, card.layout != .list {
                Text(verbatim: value).monospacedDigit()
            }
            if card.layout == .table, let row = card.payload.table?.rows.first {
                HStack {
                    toneSymbol(row.tone)
                    Text(verbatim: row.cells.joined(separator: " · "))
                }
            } else if let row = card.payload.rows.first {
                rowView(row, accent: .primary, compact: true, valuePriority: 1)
            } else if let slice = AgentCardContent.slices(card.payload.segments ?? []).first {
                Text(verbatim: "\(slice.label) \(slice.percentage)")
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func richBody(_ card: WidgetCard, compact: Bool) -> some View {
        let payload = card.payload
        let limit = AgentCardContent.maxRows(for: card.layout, size: cardSize)
        return VStack(alignment: .leading, spacing: 3) {
            if card.layout != .list, let value = payload.value {
                HStack(spacing: 5) {
                    Text(verbatim: value).bold().monospacedDigit()
                    if let delta = payload.delta {
                        Text(verbatim: delta).font(.caption2).foregroundStyle(card.accent.color)
                    }
                }
                .font(cardSize == .large ? .title2 : .subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            if let points = payload.sparkline {
                HStack(spacing: 3) {
                    if let tone = payload.sparklineTone { toneSymbol(tone) }
                    sparkline(AgentCardContent.normalizedSparkline(points),
                              color: payload.sparklineTone?.color ?? card.accent.color)
                }
                .frame(height: cardSize == .large ? 36 : 14)
            }
            if let segments = payload.segments {
                segmentBar(AgentCardContent.slices(segments), compact: compact)
            }
            if card.layout == .progress, let progress = payload.progress {
                ProgressView(value: progress).tint(card.accent.color)
            }
            richRows(card, limit: compact ? (card.layout == .grid ? 2 : 1) : limit)
            if !compact, cardSize == .medium, let subtitle = card.subtitle {
                subtitleText(subtitle)
            }
        }
        .font(.system(size: cardSize == .large ? 12 : 10))
    }

    private func sparkline(_ points: [Double], color: Color) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let line = Path { path in
                for (index, value) in points.enumerated() {
                    let x = width * CGFloat(index) / CGFloat(points.count - 1)
                    let point = CGPoint(x: x, y: 1 + (height - 2) * CGFloat(1 - value))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            Path { area in
                area.addPath(line)
                area.addLine(to: CGPoint(x: width, y: height))
                area.addLine(to: CGPoint(x: 0, y: height))
                area.closeSubpath()
            }.fill(color.opacity(0.12))
            line.stroke(color, lineWidth: 1.5)
        }
    }

    private func segmentBar(_ slices: [AgentCardContent.Slice], compact: Bool) -> some View {
        let columns = cardSize == .small ? 2 : 4
        let visible = compact && cardSize == .small ? columns : slices.count
        return VStack(alignment: .leading, spacing: 2) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(slices.indices, id: \.self) { i in
                        Rectangle().fill(slices[i].accent.color)
                            .frame(width: proxy.size.width * CGFloat(slices[i].share))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 6)
            ForEach(0..<((visible + columns - 1) / columns), id: \.self) { line in
                HStack(spacing: 4) {
                    ForEach(Array(slices.indices.dropFirst(line * columns).prefix(columns)), id: \.self) { i in
                        HStack(spacing: 2) {
                            Circle().fill(slices[i].accent.color).frame(width: 5, height: 5)
                            Text(verbatim: slices[i].label)
                            Text(verbatim: slices[i].percentage).monospacedDigit().layoutPriority(1)
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func richRows(_ card: WidgetCard, limit: Int) -> some View {
        if card.layout == .table, let table = card.payload.table {
            VStack(spacing: 2) {
                tableLine(table, row: nil).bold()
                ForEach(Array(table.rows.indices.prefix(limit)), id: \.self) { index in
                    tableLine(table, row: table.rows[index])
                }
            }
        } else if card.layout == .grid {
            let rows = Array(card.payload.rows.prefix(limit))
            Grid(horizontalSpacing: 4, verticalSpacing: 3) {
                ForEach(0..<((rows.count + 1) / 2), id: \.self) { line in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            let index = line * 2 + column
                            if index < rows.count {
                                rowView(rows[index], accent: card.accent.color, compact: true, valuePriority: 1)
                                    .padding(3)
                                    .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                            } else {
                                Color.clear.gridCellUnsizedAxes(.vertical)
                            }
                        }
                    }
                }
            }
        } else {
            cardRows(Array(card.payload.rows.prefix(limit)), accent: card.accent.color, compact: true)
        }
    }

    private func tableLine(_ table: WidgetTable, row: WidgetTableRow?) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width / CGFloat(table.columns.count)
            HStack(spacing: 0) {
                ForEach(table.columns.indices, id: \.self) { i in
                    let column = table.columns[i]
                    HStack(spacing: 2) {
                        if i == 0, let row { toneSymbol(row.tone) }
                        Text(verbatim: row?.cells[i] ?? column.label)
                            .foregroundStyle(i == 0 ? Color.primary : row?.tone.color ?? Color.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 1)
                    .frame(width: width, alignment: column.align == .right ? .trailing :
                            column.align == .center ? .center : .leading)
                }
            }
        }
        .frame(height: cardSize == .large ? 16 : 12)
    }

    @ViewBuilder
    private func toneSymbol(_ tone: WidgetTone) -> some View {
        if let symbol = tone.symbolName {
            Image(systemName: symbol).foregroundStyle(tone.color)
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
                toneSymbol(row.tone)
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
