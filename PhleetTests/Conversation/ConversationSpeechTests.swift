import AVFoundation
import XCTest
@testable import Phleet

@MainActor
final class ConversationSpeechTests: XCTestCase {
    func testLocalCancelDiscardsPreviewAndDoneAppendsOnlyOnce() async throws {
        let settings = DictationSettings(preferences: InMemoryPreferenceStore(), scripted: true)
        settings.local = true
        let speech = ConversationSpeech(audio: FakeConversationAudio(), transcribe: { _ in
            XCTFail("Local audio must never go to the server")
            return ""
        }, synthesize: { _ in Data() })
        var draft = "Existing"
        for cancel in [true, false] {
            speech.startLocal(settings) { draft += " " + $0 }
            for _ in 0..<200 where speech.preview?.committed != "Live" {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(speech.preview?.committed, "Live")
            XCTAssertFalse(speech.preview?.partial.isEmpty ?? true)
            XCTAssertEqual(draft, "Existing")
            if cancel {
                speech.cancel()
                XCTAssertNil(speech.preview)
            } else {
                speech.finishLocal()
                speech.finishLocal()
            }
        }
        for _ in 0..<200 where speech.state != .idle { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(draft, "Existing Live dictation")
        XCTAssertNil(speech.preview)
        await settings.change(.english)
        speech.startLocal(settings) { _ in XCTFail("Missing models must not change the draft") }
        XCTAssertEqual(speech.failure, .missingPack)
    }

    func testDictationStopsBeforeUploadingAndAppendsToDraft() async {
        let audio = FakeConversationAudio()
        var draft = "Existing"
        let speech = ConversationSpeech(audio: audio, transcribe: { bytes in
            XCTAssertFalse(audio.isRecording)
            XCTAssertEqual(bytes, Data([1, 2]))
            return "  dictated words  "
        }, synthesize: { _ in Data() })
        let append: (String) -> Void = { draft += " " + $0 }

        let start = speech.toggleDictation(append: append)
        XCTAssertEqual(speech.state, .requestingPermission)
        await start?.value
        XCTAssertEqual(speech.state, .recording)
        XCTAssertTrue(audio.isRecording)
        let stop = speech.toggleDictation(append: append)
        XCTAssertEqual(speech.state, .transcribing)
        await stop?.value
        XCTAssertEqual(speech.state, .idle)
        XCTAssertEqual(draft, "Existing dictated words")
    }

    func testDictationTeardownLeavesSessionReadyForAttachmentPlayback() throws {
        let session = AVAudioSession.sharedInstance()
        let category = session.category
        let mode = session.mode
        let options = session.categoryOptions
        defer { try? session.setCategory(category, mode: mode, options: options) }

        // Set the category dictation uses without requesting microphone access in the simulator.
        try session.setCategory(.record, mode: .default)
        DeviceConversationAudio.endRecordingSession(session)
        XCTAssertEqual(session.category, .playback, "native attachment players do not replace the category")
        XCTAssertEqual(session.mode, .default)

        try session.setCategory(.playback, mode: .spokenAudio)
        DeviceConversationAudio.endRecordingSession(session)
        XCTAssertEqual(session.mode, .spokenAudio, "a playback session is not reconfigured")
    }

    func testDeniedPermissionAndFailedUploadNeverChangeDraft() async {
        let audio = FakeConversationAudio()
        audio.permission = false
        let speech = ConversationSpeech(audio: audio, transcribe: { _ in
            throw FleetAPIError.unexpectedStatus(502)
        }, synthesize: { _ in Data() })
        let append: (String) -> Void = { _ in XCTFail("draft must not change") }

        await speech.toggleDictation(append: append)?.value
        XCTAssertEqual(speech.failure, .permission)
        XCTAssertEqual(speech.state, .idle)
        XCTAssertFalse(audio.isRecording)

        audio.permission = true
        await speech.toggleDictation(append: append)?.value
        await speech.toggleDictation(append: append)?.value
        XCTAssertEqual(speech.failure, .dictation)
        XCTAssertFalse(audio.isRecording)
    }

    func testCancelReleasesRecordingAndDiscardsLateTranscript() async {
        let audio = FakeConversationAudio()
        let (transcripts, producer) = AsyncStream<String>.makeStream()
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let speech = ConversationSpeech(audio: audio, transcribe: { _ in
            signalStarted.yield(())
            var pending = transcripts.makeAsyncIterator()
            return await pending.next() ?? "late"
        }, synthesize: { _ in Data() })
        let append: (String) -> Void = { _ in XCTFail("canceled transcript") }

        await speech.toggleDictation(append: append)?.value
        speech.cancel()
        XCTAssertFalse(audio.isRecording)
        XCTAssertEqual(speech.state, .idle)

        await speech.toggleDictation(append: append)?.value
        let upload = speech.toggleDictation(append: append)
        var starting = started.makeAsyncIterator()
        _ = await starting.next()
        signalStarted.finish()
        speech.cancel()
        producer.yield("late result")
        producer.finish()
        await upload?.value
        XCTAssertEqual(speech.state, .idle)
        XCTAssertNil(speech.failure)
    }

    func testPlaybackSwitchesStopsAndClearsAfterAnError() async {
        let audio = FakeConversationAudio()
        let speech = ConversationSpeech(audio: audio, transcribe: { _ in "" }, synthesize: { text in
            if text == "broken" { throw FleetAPIError.unexpectedStatus(502) }
            return Data(text.utf8)
        })
        let first = speech.togglePlayback(id: "a", text: "first")
        XCTAssertTrue(speech.isListening(to: "a"))
        await first?.value
        XCTAssertEqual(speech.state, .playing("a"))

        let second = speech.togglePlayback(id: "b", text: "second")
        XCTAssertNil(audio.playing)
        await second?.value
        XCTAssertEqual(audio.playing, Data("second".utf8))
        XCTAssertFalse(speech.isListening(to: "a"))

        XCTAssertNil(speech.togglePlayback(id: "b", text: "second"))
        XCTAssertEqual(speech.state, .idle)
        XCTAssertNil(audio.playing)

        await speech.togglePlayback(id: "a", text: "first")?.value
        audio.endPlayback?(true)
        XCTAssertEqual(speech.state, .idle)
        XCTAssertNil(audio.playing)

        await speech.togglePlayback(id: "c", text: "broken")?.value
        XCTAssertEqual(speech.failure, .playback)
        XCTAssertEqual(speech.state, .idle)
        XCTAssertNil(audio.playing)
    }
}

@MainActor
private final class FakeConversationAudio: ConversationAudio {
    var permission = true
    var isRecording = false
    var playing: Data?
    var endPlayback: ((Bool) -> Void)?

    func requestPermission() async -> Bool { permission }
    func startRecording(onEnd: @escaping (Bool) -> Void) throws { isRecording = true }
    func finishRecording() throws -> Data {
        isRecording = false
        return Data([1, 2])
    }
    func cancelRecording() { isRecording = false }
    func play(_ data: Data, onEnd: @escaping (Bool) -> Void) throws {
        playing = data
        endPlayback = onEnd
    }
    func stopPlayback() {
        playing = nil
        endPlayback = nil
    }
}
