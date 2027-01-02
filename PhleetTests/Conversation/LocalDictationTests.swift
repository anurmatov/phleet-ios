import XCTest
@testable import Phleet

final class LocalDictationTests: XCTestCase {
    private final class Decoder: LocalDecoder {
        var detected: String? = "ky"
        var expectedCandidates = ["kk", "ky"]
        var detections = 0
        var started: [String] = []
        var input: [Float] = []
        func detect(_ samples: [Float], candidates: [String]) -> String? {
            XCTAssertEqual(candidates, expectedCandidates)
            detections += 1
            return detected
        }
        func start(language: String) { started.append(language) }
        func push(_ samples: [Float]) -> Data {
            input += samples
            return Data("[]".utf8)
        }
        func finish() -> Data { Data(#"[{"type":"commit","words":[{"text":"Final"}]}]"#.utf8) }
    }

    func testAutoLocksOnceReplaysAndHandlesEarlyDone() throws {
        for count in [800, 32000] {
            let decoder = Decoder()
            var session = LocalRecognition(decoder: decoder, candidates: ["kk", "ky"], language: "")
            let input = [Float](repeating: 0.25, count: count)
            try session.push(input)
            try session.push([0.5])
            XCTAssertEqual(try session.finish(), "Final")
            XCTAssertEqual(decoder.input, input + [0.5])
            XCTAssertEqual(decoder.started, ["ky"])
            XCTAssertEqual(decoder.detections, 1)
        }
    }

    func testDedicatedEnglishAndSharedRussianUkrainian() throws {
        XCTAssertEqual(SpeechAsset.english.rawValue, "en.tzf")
        XCTAssertEqual(SpeechAsset.russianUkrainian.rawValue, "en-ru-uk.tzf")
        let candidates = SpeechAsset.english.languages + SpeechAsset.russianUkrainian.languages
        XCTAssertEqual(candidates, ["en", "ru", "uk"])
        for code in ["en", "en-US", "ru", "uk"] {
            let decoder = Decoder()
            decoder.expectedCandidates = candidates
            decoder.detected = code
            var session = LocalRecognition(decoder: decoder, candidates: candidates, language: "")
            try session.push([0.1], stopping: true)
            let route = try TinyDecoder.route(XCTUnwrap(decoder.started.first))
            XCTAssertEqual(route.pack, code.hasPrefix("en") ? .english : .russianUkrainian)
            XCTAssertEqual(route.language, code.hasPrefix("en") ? "en-US" : code)
        }
        let decoder = Decoder()
        var explicit = LocalRecognition(decoder: decoder, candidates: ["en"], language: "en")
        try explicit.push([0.1])
        XCTAssertEqual(try TinyDecoder.route(XCTUnwrap(decoder.started.first)).language, "en-US")
        XCTAssertEqual(decoder.detections, 0)
    }

    func testOldCombinedPackAloneCannotStartDedicatedEnglish() throws {
        let decoder = Decoder()
        decoder.expectedCandidates = SpeechAsset.russianUkrainian.languages
        XCTAssertEqual(decoder.expectedCandidates, ["ru", "uk"])
        decoder.detected = "en-US"
        for language in ["", "en"] {
            var session = LocalRecognition(decoder: decoder, candidates: decoder.expectedCandidates, language: language)
            XCTAssertThrowsError(try session.push([0.1], stopping: true))
        }
        XCTAssertTrue(decoder.started.isEmpty)
    }

    func testSilenceAndExplicitLanguage() throws {
        let decoder = Decoder()
        decoder.detected = nil
        var auto = LocalRecognition(decoder: decoder, candidates: ["kk", "ky"], language: "")
        try auto.push([0])
        XCTAssertEqual(try auto.finish(), "")
        XCTAssertTrue(decoder.started.isEmpty)
        var explicit = LocalRecognition(decoder: decoder, candidates: ["kk", "ky"], language: "kk")
        try explicit.push([0.1])
        XCTAssertEqual(decoder.started, ["kk"])
        XCTAssertEqual(decoder.detections, 1)
    }

    func testPartialIsReplacedAndNeverAppendedToFinal() throws {
        var preview = DictationPreview()
        try preview.apply(Data(#"[{"type":"commit","words":[{"text":"Hello"}]},{"type":"partial","open":[{"text":"old"}]}]"#.utf8))
        try preview.apply(Data(#"[{"type":"partial","open":[{"text":"new"}],"tail":[{"text":"word"}]}]"#.utf8))
        XCTAssertEqual(preview.partial, "new word")
        try preview.apply(Data(#"[{"type":"commit","words":[{"text":"there"}]}]"#.utf8))
        XCTAssertEqual(preview, DictationPreview(committed: "Hello there"))
    }

    func testNativeVersionAndInvalidModelRejection() throws {
        XCTAssertEqual(TinyDecoder.version, 11)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let packs = SpeechPacks(root: folder)
        for item in SpeechAsset.core + [.english] { try Data([1, 2, 3]).write(to: packs.file(item)) }
        let decoder = TinyDecoder(packs: packs)
        XCTAssertThrowsError(try decoder.start(language: "en"))
        XCTAssertThrowsError(try decoder.detect([0], candidates: ["en"]))
    }

    @MainActor
    func testVerifiedInstallationPersistenceAndLastRemoval() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAACA0vLrCgpLUoFAO5A5QUHAAAA"))
        let hash = "675e86870019ec97b2547dd518979a7a73aae63c52351cf24482fce62be0ca4e"
        var packs = SpeechPacks(root: folder, fetch: { _ in bytes }, digest: { $0 == .english ? "invalid" : hash })
        do {
            try await packs.install(.english) { _, _ in }
            XCTFail("accepted wrong hash")
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }
        packs.digest = { _ in hash }
        let prefs = InMemoryPreferenceStore()
        let settings = DictationSettings(preferences: prefs, packs: packs)
        XCTAssertTrue(settings.local)
        XCTAssertTrue(settings.installed.isEmpty)
        settings.local = false
        XCTAssertFalse(DictationSettings(preferences: prefs, packs: packs).local)
        settings.local = true
        await settings.change(.english)
        XCTAssertEqual(settings.installed, [.english])
        XCTAssertEqual(try Data(contentsOf: packs.file(.english)), Data("fixture".utf8))
        XCTAssertTrue(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        await settings.change(.russianUkrainian)
        XCTAssertEqual(settings.installed, [.english, .russianUkrainian])
        settings.language = "ru"
        let restored = DictationSettings(preferences: prefs, packs: packs)
        XCTAssertTrue(restored.local)
        XCTAssertEqual(restored.language, "ru")
        await restored.change(.kyrgyz)
        await restored.change(.english)
        XCTAssertEqual(restored.language, "ru")
        XCTAssertEqual(packs.installed, [.russianUkrainian, .kyrgyz])
        await restored.change(.russianUkrainian)
        XCTAssertEqual(restored.language, "")
        XCTAssertEqual(packs.installed, [.kyrgyz])
        await restored.change(.kyrgyz)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
