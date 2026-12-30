import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Accent colour hint for a declarative widget card.
///
/// Unknown values fall back to `.blue` so newer orchestrators never break decoding.
enum WidgetAccent: String, Codable, Hashable, Sendable, CaseIterable {
    case neutral
    case blue
    case green
    case amber
    case red
    case purple

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = raw.flatMap(Self.init(rawValue:)) ?? .blue
    }
}

/// Visual layout for a declarative widget card.
///
/// Unknown layouts fall back gracefully to `.list`.
enum WidgetLayout: String, Codable, Hashable, Sendable, CaseIterable {
    case metric
    case list
    case progress
    case grid
    case table

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = raw.flatMap(Self.init(rawValue:)) ?? .list
    }
}

/// Semantic tone for a row inside a widget card.
///
/// Never relied on by colour alone: paired with a symbol and an accessible word.
enum WidgetTone: String, Codable, Hashable, Sendable, CaseIterable {
    case neutral
    case good
    case warn
    case bad

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = raw.flatMap(Self.init(rawValue:)) ?? .neutral
    }

    /// Shape cue paired with colour on non-neutral rows.
    var symbolName: String? {
        switch self {
        case .neutral: return nil
        case .good: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        }
    }

    /// Spoken status label for VoiceOver, or `nil` for neutral rows.
    var accessibleLabel: String? {
        switch self {
        case .neutral:
            return nil
        case .good:
            return String(localized: "widget.tone.good", bundle: .main)
        case .warn:
            return String(localized: "widget.tone.warn", bundle: .main)
        case .bad:
            return String(localized: "widget.tone.bad", bundle: .main)
        }
    }
}

/// One row inside a widget card's payload.
struct WidgetCardRow: Codable, Hashable, Sendable {
    let label: String
    let value: String?
    /// Normalized progress in `0...1`, or `nil` when absent or non-finite.
    let progress: Double?
    let tone: WidgetTone

    init(
        label: String,
        value: String? = nil,
        progress: Double? = nil,
        tone: WidgetTone = .neutral
    ) {
        self.label = label
        self.value = value
        self.progress = Self.clampProgress(progress)
        self.tone = tone
    }

    private enum CodingKeys: String, CodingKey {
        case label, value, progress, tone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let label = try container.decode(String.self, forKey: .label)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .label,
                in: container,
                debugDescription: "a widget row needs a label"
            )
        }
        let rawValue = container.lenient(String.self, .value)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            label: label,
            value: rawValue?.isEmpty == true ? nil : rawValue,
            progress: container.lenient(Double.self, .progress),
            tone: container.lenient(WidgetTone.self, .tone) ?? .neutral
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(label, forKey: .label)
        try container.encodeIfPresent(value, forKey: .value)
        try container.encodeIfPresent(progress, forKey: .progress)
        try container.encode(tone, forKey: .tone)
    }

    fileprivate static func clampProgress(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite else { return nil }
        return min(1.0, max(0.0, raw))
    }
}

struct WidgetSegment: Codable, Hashable, Sendable {
    let label: String
    let value: Double
    var accent: WidgetAccent?
}

enum WidgetTableAlign: String, Codable, Hashable, Sendable {
    case left, center, right

    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(Self.init(rawValue:)) ?? .left
    }
}

struct WidgetTableColumn: Codable, Hashable, Sendable {
    let label: String
    let align: WidgetTableAlign

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        label = try fields.decode(String.self, forKey: .label)
        align = fields.lenient(WidgetTableAlign.self, .align) ?? .left
    }
}

struct WidgetTableRow: Codable, Hashable, Sendable {
    let cells: [String]
    let tone: WidgetTone

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        cells = try fields.decode([String].self, forKey: .cells)
        tone = fields.lenient(WidgetTone.self, .tone) ?? .neutral
    }
}

struct WidgetTable: Codable, Hashable, Sendable {
    let columns: [WidgetTableColumn]
    let rows: [WidgetTableRow]

    var isValid: Bool {
        (1...4).contains(columns.count) && (1...6).contains(rows.count)
            && columns.allSatisfy { !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && rows.allSatisfy { $0.cells.count == columns.count }
    }
}

/// Layout-specific body of a widget card.
struct WidgetCardPayload: Codable, Hashable, Sendable {
    let value: String?
    let delta: String?
    /// Normalized progress in `0...1`, or `nil` when absent or non-finite.
    let progress: Double?
    let rows: [WidgetCardRow]
    let sparkline: [Double]?
    let sparklineTone: WidgetTone?
    let segments: [WidgetSegment]?
    let table: WidgetTable?

    init(
        value: String? = nil,
        delta: String? = nil,
        progress: Double? = nil,
        rows: [WidgetCardRow] = [],
        sparkline: [Double]? = nil,
        sparklineTone: WidgetTone? = nil,
        segments: [WidgetSegment]? = nil,
        table: WidgetTable? = nil
    ) {
        self.value = value
        self.delta = delta
        self.progress = WidgetCardRow.clampProgress(progress)
        self.rows = rows
        let points = (sparkline ?? []).filter(\.isFinite).prefix(40)
        self.sparkline = points.count >= 2 ? Array(points) : nil
        self.sparklineTone = sparklineTone
        let slices = (segments ?? []).filter {
            $0.value.isFinite && $0.value > 0 && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.prefix(8)
        self.segments = slices.isEmpty ? nil : Array(slices)
        self.table = table?.isValid == true ? table : nil
    }

    private enum CodingKeys: String, CodingKey {
        case value, delta, progress, rows, sparkline, sparklineTone, segments, table
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = container.lenient(String.self, .value)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDelta = container.lenient(String.self, .delta)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            value: rawValue?.isEmpty == true ? nil : rawValue,
            delta: rawDelta?.isEmpty == true ? nil : rawDelta,
            progress: container.lenient(Double.self, .progress),
            rows: container.lenient(LossyList<WidgetCardRow>.self, .rows)?.items ?? [],
            sparkline: container.lenient(LossyList<Double>.self, .sparkline)?.items,
            sparklineTone: container.lenient(WidgetTone.self, .sparklineTone),
            segments: container.lenient(LossyList<WidgetSegment>.self, .segments)?.items,
            table: container.lenient(WidgetTable.self, .table)
        )
    }
}

/// One declarative widget card served by `GET /api/widgets` and `GET /api/widgets/{id}`.
struct WidgetCard: Codable, Hashable, Sendable, Identifiable {

    /// Reserved identifier of the orchestrator's built-in live provider-quotas card.
    static let providerQuotasID = "provider-quotas"

    /// Fallback SF Symbol when `icon` is missing or not a valid symbol on this OS.
    static let fallbackIconName = "square.grid.2x2"

    let id: String
    let title: String
    let subtitle: String?
    let accent: WidgetAccent
    let icon: String?
    let layout: WidgetLayout
    let readOnly: Bool
    let createdByAgent: String?
    let updatedAt: Date?
    let payload: WidgetCardPayload

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        accent: WidgetAccent = .blue,
        icon: String? = nil,
        layout: WidgetLayout = .list,
        readOnly: Bool = false,
        createdByAgent: String? = nil,
        updatedAt: Date? = nil,
        payload: WidgetCardPayload = WidgetCardPayload()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.accent = accent
        self.icon = icon
        self.layout = layout
        self.readOnly = readOnly
        self.createdByAgent = createdByAgent
        self.updatedAt = updatedAt
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, accent, icon, layout, readOnly, createdByAgent, updatedAt, payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .id,
                in: container,
                debugDescription: "a widget card needs an id"
            )
        }
        let title = try container.decode(String.self, forKey: .title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .title,
                in: container,
                debugDescription: "a widget card needs a title"
            )
        }
        let rawSubtitle = container.lenient(String.self, .subtitle)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawIcon = container.lenient(String.self, .icon)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawAgent = container.lenient(String.self, .createdByAgent)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        self.init(
            id: id,
            title: title,
            subtitle: rawSubtitle?.isEmpty == true ? nil : rawSubtitle,
            accent: container.lenient(WidgetAccent.self, .accent) ?? .blue,
            icon: rawIcon?.isEmpty == true ? nil : rawIcon,
            layout: container.lenient(WidgetLayout.self, .layout) ?? .list,
            readOnly: container.lenient(Bool.self, .readOnly) ?? false,
            createdByAgent: rawAgent?.isEmpty == true ? nil : rawAgent,
            updatedAt: container.lenient(String.self, .updatedAt).flatMap(ControlTimestamp.parse),
            payload: container.lenient(WidgetCardPayload.self, .payload) ?? WidgetCardPayload()
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(subtitle, forKey: .subtitle)
        try container.encode(accent, forKey: .accent)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encode(layout, forKey: .layout)
        try container.encode(readOnly, forKey: .readOnly)
        try container.encodeIfPresent(createdByAgent, forKey: .createdByAgent)
        if let updatedAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            try container.encode(formatter.string(from: updatedAt), forKey: .updatedAt)
        }
        try container.encode(payload, forKey: .payload)
    }

    /// Validated SF Symbol name, falling back to `fallbackIconName` if missing or unknown.
    var resolvedIconName: String {
        Self.validatedIconName(icon)
    }

    static func validatedIconName(
        _ candidate: String?,
        exists: (String) -> Bool = Self.systemSymbolExists
    ) -> String {
        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              exists(trimmed)
        else { return fallbackIconName }
        return trimmed
    }

    private static func systemSymbolExists(_ name: String) -> Bool {
        #if canImport(UIKit)
        return UIImage(systemName: name) != nil
        #else
        return true
        #endif
    }
}

/// Envelope returned by `GET /api/widgets`: `{ "widgets": [ WidgetCard, ... ] }`.
struct WidgetCardsResponse: Decodable, Sendable {
    let widgets: [WidgetCard]

    private enum CodingKeys: String, CodingKey {
        case widgets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.widgets = try container.decode(LossyList<WidgetCard>.self, forKey: .widgets).items
    }
}
