import XCTest
@testable import Phleet

final class WidgetPreferencesTests: XCTestCase {
    func testCadenceDefaultsRoundTripsAcrossReadersAndIgnoresUnknownValues() throws {
        let name = "widget-preferences-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = WidgetPreferences(defaults: defaults)
        XCTAssertEqual(preferences.cadence, .fifteenMinutes)
        XCTAssertEqual(WidgetCadence.allCases.map(\.seconds), [900, 1800, 3600])

        for cadence in WidgetCadence.allCases {
            preferences.cadence = cadence
            let reader = WidgetPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
            XCTAssertEqual(reader.cadence, cadence)
        }

        defaults.set(5, forKey: WidgetPreferences.cadenceKey)
        XCTAssertEqual(preferences.cadence, .fifteenMinutes)
    }

    func testReadPositionsBelongToTheSignInAndCanBeClearedIndependently() throws {
        let name = "widget-preferences-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = WidgetPreferences(defaults: defaults)
        preferences.cadence = .oneHour
        preferences.saveSeenPositions(["builder": 8], for: "first")
        XCTAssertEqual(preferences.seenPositions(for: "first"), ["builder": 8])
        XCTAssertEqual(preferences.seenPositions(for: "second"), [:])

        preferences.saveSeenPositions([:], for: "first")
        XCTAssertEqual(preferences.seenPositions(for: "first"), [:])
        XCTAssertEqual(preferences.cadence, .oneHour)
    }
}
