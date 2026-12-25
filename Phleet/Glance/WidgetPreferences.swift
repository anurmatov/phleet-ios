import Foundation

enum WidgetCadence: Int, CaseIterable {
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60

    static let standard: Self = .fifteenMinutes
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

/// App Group preferences. Only the cadence and read positions are shared, never chat text.
struct WidgetPreferences {
    static let cadenceKey = "phleet.widget.cadenceMinutes"

    let defaults: UserDefaults?

    static var shared: Self { Self(defaults: UserDefaults(suiteName: AppGroup.identifier)) }

    var cadence: WidgetCadence {
        get { WidgetCadence(rawValue: defaults?.integer(forKey: Self.cadenceKey) ?? 0) ?? .standard }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Self.cadenceKey) }
    }

    func seenPositions(for clientInstanceId: String) -> [String: Int] {
        defaults?.dictionary(forKey: positionKey(clientInstanceId)) as? [String: Int] ?? [:]
    }

    func saveSeenPositions(_ positions: [String: Int], for clientInstanceId: String) {
        defaults?.set(positions.isEmpty ? nil : positions, forKey: positionKey(clientInstanceId))
    }

    private func positionKey(_ clientInstanceId: String) -> String {
        "phleet.widget.seenPositions." + clientInstanceId
    }
}
