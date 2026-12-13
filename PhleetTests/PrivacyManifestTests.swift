import XCTest

final class PrivacyManifestTests: XCTestCase {
    func testAppAndExtensionsBundleValidPrivacyManifests() throws {
        let app = Bundle.main
        let plugIns = try XCTUnwrap(app.builtInPlugInsURL)
        for (bundleURL, usesDefaults) in [
            (app.bundleURL, true),
            (plugIns.appendingPathComponent("PhleetWidgets.appex"), false),
            (plugIns.appendingPathComponent("PhleetShare.appex"), false),
        ] {
            let data = try Data(contentsOf: bundleURL.appendingPathComponent("PrivacyInfo.xcprivacy"))
            var format = PropertyListSerialization.PropertyListFormat.xml
            let manifest = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any]
            )
            XCTAssertEqual(format, .xml)
            XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
            XCTAssertEqual(manifest["NSPrivacyCollectedDataTypes"] as? [[String: String]], [])
            let accessed = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
            XCTAssertEqual(accessed.count, usesDefaults ? 1 : 0)
            if usesDefaults {
                XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPIType"] as? String,
                               "NSPrivacyAccessedAPICategoryUserDefaults")
                XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"])
            }
        }
    }
}
