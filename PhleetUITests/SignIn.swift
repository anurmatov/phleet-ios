import XCTest

/// Signing in, as every journey after setup begins.
///
/// The scripted backend's stand-in for the camera "scans" a valid setup code, so nothing here
/// types: a journey that merely needs to be signed in should not depend on the keyboard.
enum SignIn {

    /// Launches with the scripted backend, scans, connects, and waits for the fleet.
    static func launch(
        extraArguments: [String] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [LaunchArguments.scriptedBackend] + extraArguments
        app.launch()

        let scan = element(in: app, .setupScan)
        XCTAssertTrue(
            scan.waitForExistence(timeout: 30),
            "the setup screen never appeared",
            file: file,
            line: line
        )
        scan.tap()

        // As long as the other two waits here: on a cold simulator the first launch is slow enough
        // that reading the code overran ten seconds (PR #30's first UI test, 2026-11-13).
        let connect = element(in: app, .setupConnect)
        if !connect.waitForExistence(timeout: 5),
           scan.exists, scan.isHittable, scan.isEnabled {
            scan.tap()
        }
        XCTAssertTrue(
            connect.waitForExistence(timeout: 25),
            "the setup code was not read",
            file: file,
            line: line
        )
        connect.tap()

        // Wait for signed-in fleet content. At accessibility text sizes, sections above Agents
        // (Needs you and Provider Quotas) push `.fleetAgent` below SwiftUI's lazy List fold, so
        // accept either `.fleetGate` or `.fleetAgent` as proof the initial refresh completed.
        let fleetContent = app.descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier == %@ OR identifier == %@",
                    AccessibilityIdentifier.fleetGate.identifier,
                    AccessibilityIdentifier.fleetAgent.identifier
                )
            )
            .firstMatch
        if !fleetContent.waitForExistence(timeout: 5),
           connect.exists, connect.isHittable, connect.isEnabled {
            connect.tap()
        }
        XCTAssertTrue(
            fleetContent.waitForExistence(timeout: 25),
            "the fleet never appeared after signing in",
            file: file,
            line: line
        )
        return app
    }

    /// Queried across every element type on purpose: the assertion is about the accessibility
    /// contract, not about which control SwiftUI happened to render.
    static func element(
        in app: XCUIApplication,
        _ identifier: AccessibilityIdentifier
    ) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: identifier.identifier)
            .firstMatch
    }
}
