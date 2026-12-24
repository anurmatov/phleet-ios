import AVFoundation
import XCTest
@testable import Phleet

@MainActor
final class ComposerAndVideoTests: XCTestCase {
    func testTrailingActionPrioritizesActiveDictationThenNonemptyDraft() {
        XCTAssertEqual(ComposerAction.select(text: "", hasAttachments: false, stt: true, state: .idle), .mic)
        XCTAssertEqual(ComposerAction.select(text: "Hi", hasAttachments: false, stt: true, state: .idle), .send)
        XCTAssertEqual(ComposerAction.select(text: "", hasAttachments: true, stt: true, state: .idle), .send)
        XCTAssertEqual(ComposerAction.select(text: "", hasAttachments: false, stt: false, state: .idle), .send)
        XCTAssertEqual(ComposerAction.select(text: "Hi", hasAttachments: true, stt: true, state: .recording), .stopRecording)
        XCTAssertEqual(ComposerAction.select(text: "", hasAttachments: false, stt: true, state: .transcribing), .cancelDictation)
        XCTAssertEqual(ComposerAction.select(text: "", hasAttachments: false, stt: true, state: .requestingPermission),
                       .cancelDictation)
    }

    func testVideoRetriesOversizeFirstExportAndCleansBothFiles() async throws {
        let source = URL(fileURLWithPath: "/synthetic-source.mov")
        var presets: [String] = []
        var outputs: [URL] = []
        let result = try await VideoPreparation.prepare(source, maxBytes: 4) { input, output, preset in
            XCTAssertEqual(input, source)
            XCTAssertEqual(output.pathExtension, "mp4")
            if let previous = outputs.last {
                XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
            }
            presets.append(preset)
            outputs.append(output)
            try Data(repeating: 1, count: presets.count == 1 ? 5 : 4).write(to: output)
        }
        XCTAssertEqual(presets, [AVAssetExportPresetMediumQuality, AVAssetExportPreset640x480])
        XCTAssertEqual(result.count, 4)
        XCTAssertTrue(outputs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testVideoThatNeverFitsReportsTooLargeAndCleansUp() async {
        var outputs: [URL] = []
        do {
            _ = try await VideoPreparation.prepare(URL(fileURLWithPath: "/synthetic-source.mov"), maxBytes: 3) { _, output, _ in
                outputs.append(output)
                try Data(repeating: 1, count: 4).write(to: output)
            }
            XCTFail("An oversized video must be refused")
        } catch {
            XCTAssertEqual(error as? VideoPreparation.Failure, .tooLarge)
        }
        XCTAssertEqual(outputs.count, 2)
        XCTAssertTrue(outputs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }
}
