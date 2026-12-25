import XCTest

final class PrivacyManifestTests: XCTestCase {
    func testAppAndExtensionsBundleValidPrivacyManifests() throws {
        let app = Bundle.main
        let plugIns = try XCTUnwrap(app.builtInPlugInsURL)
        for (bundleURL, defaultsReasons) in [
            (app.bundleURL, ["CA92.1", "1C8F.1"]),
            (plugIns.appendingPathComponent("PhleetWidgets.appex"), ["1C8F.1"]),
            (plugIns.appendingPathComponent("PhleetShare.appex"), ["1C8F.1"]),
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
            XCTAssertEqual(accessed.count, defaultsReasons.isEmpty ? 0 : 1)
            if !defaultsReasons.isEmpty {
                XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPIType"] as? String,
                               "NSPrivacyAccessedAPICategoryUserDefaults")
                XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], defaultsReasons)
            }
        }
    }
}
