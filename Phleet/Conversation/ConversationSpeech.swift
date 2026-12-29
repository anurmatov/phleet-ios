import AVFoundation
import Foundation
import Observation

@MainActor
protocol ConversationAudio: AnyObject {
    func requestPermission() async -> Bool
    func startRecording(onEnd: @escaping (Bool) -> Void) throws
    func finishRecording() throws -> Data
    func cancelRecording()
    func play(_ data: Data, onEnd: @escaping (Bool) -> Void) throws
    func stopPlayback()
}

@MainActor
@Observable
final class ConversationSpeech {
    enum State: Equatable {
        case idle, requestingPermission, recording, transcribing
        case loading(String), playing(String)
    }

    enum Failure: Equatable {
        case permission, dictation, playback, missingPack

        var message: String.LocalizationValue {
            switch self {
            case .missingPack: "Download a language pack in Settings → Voice dictation."
            case .permission: "conversation.speech.permissionDenied"
            case .dictation: "conversation.speech.dictationFailed"
            case .playback: "conversation.speech.playbackFailed"
            }
        }
    }

    private let audio: any ConversationAudio
    private let transcribe: (Data) async throws -> String
    private let synthesize: (String) async throws -> Data
    @ObservationIgnored private var work: Task<Void, Never>?
    private(set) var state: State = .idle
    private(set) var failure: Failure?

    init(
        audio: any ConversationAudio,
        transcribe: @escaping (Data) async throws -> String,
        synthesize: @escaping (String) async throws -> Data
    ) {
        self.audio = audio
        self.transcribe = transcribe
        self.synthesize = synthesize
    }

    private(set) var preview: DictationPreview?
    @ObservationIgnored private var capture: LocalCapture?

    func startLocal(_ settings: DictationSettings, append: @escaping (String) -> Void) {
        guard preview == nil else { return }
        cancel()
        let languages = settings.installed.flatMap(\.languages)
        guard !languages.isEmpty else { fail(.missingPack); return }
        let language = settings.language
        let scripted = settings.scripted
        let packs = settings.packs
        preview = DictationPreview()
        state = .requestingPermission
        work = Task { [weak self] in
            guard let self else { return }
            if !scripted {
                let allowed = await audio.requestPermission()
                guard !Task.isCancelled else { return }
                guard allowed else { fail(.permission); return }
            }
            do {
                try Task.checkCancellation()
                let input: LocalCapture = scripted ? ScriptedCapture() : MicrophoneCapture()
                capture = input
                let stream = try input.start()
                state = .recording
                let text = try await Self.recognize(stream, packs: packs, scripted: scripted,
                                                    candidates: languages, language: language) { [weak self] value in
                    if !Task.isCancelled { self?.preview = value }
                }
                guard !Task.isCancelled, state == .transcribing else { return }
                preview = nil
                state = .idle
                if !text.isEmpty { append(text) }
            } catch {
                if !Task.isCancelled { fail(.dictation) }
            }
        }
    }

    private nonisolated static func recognize(
        _ stream: PCMStream, packs: SpeechPacks, scripted: Bool, candidates: [String], language: String,
        update: @MainActor (DictationPreview) -> Void
    ) async throws -> String {
        let decoder: LocalDecoder = scripted ? ScriptedDecoder() : TinyDecoder(packs: packs)
        var recognition = LocalRecognition(decoder: decoder, candidates: candidates, language: language)
        for try await samples in stream {
            try Task.checkCancellation()
            try recognition.push(samples)
            await update(recognition.preview)
        }
        try Task.checkCancellation()
        return try recognition.finish()
    }

    func finishLocal() {
        guard preview != nil, state == .recording else { return }
        state = .transcribing
        capture?.stop()
        capture = nil
    }

    func isListening(to id: String) -> Bool {
        state == .loading(id) || state == .playing(id)
    }

    @discardableResult
    func toggleDictation(append: @escaping (String) -> Void) -> Task<Void, Never>? {
        if state == .recording { return stopDictation(append: append) }
        if state == .requestingPermission || state == .transcribing {
            cancel()
            return nil
        }
        cancel()
        state = .requestingPermission
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let allowed = await audio.requestPermission()
            guard !Task.isCancelled else { return }
            guard allowed else {
                fail(.permission)
                return
            }
            do {
                try audio.startRecording { [weak self] completed in
                    guard let self, state == .recording else { return }
                    if completed { stopDictation(append: append) }
                    else { fail(.dictation) }
                }
                state = .recording
            } catch {
                fail(.dictation)
            }
        }
        work = task
        return task
    }

    @discardableResult
    private func stopDictation(append: @escaping (String) -> Void) -> Task<Void, Never>? {
        let bytes: Data
        do {
            bytes = try audio.finishRecording()
        } catch {
            fail(.dictation)
            return nil
        }
        state = .transcribing
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let words = try await transcribe(bytes).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !Task.isCancelled else { return }
                state = .idle
                if !words.isEmpty { append(words) }
            } catch where !Task.isCancelled {
                fail(.dictation)
            } catch { }
        }
        work = task
        return task
    }

    @discardableResult
    func togglePlayback(id: String, text: String) -> Task<Void, Never>? {
        let wasListening = isListening(to: id)
        cancel()
        guard !wasListening else { return nil }
        state = .loading(id)
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let bytes = try await synthesize(text)
                guard !Task.isCancelled else { return }
                try audio.play(bytes) { [weak self] completed in
                    guard let self, isListening(to: id) else { return }
                    if completed { cancel() }
                    else { fail(.playback) }
                }
                state = .playing(id)
            } catch where !Task.isCancelled {
                fail(.playback)
            } catch { }
        }
        work = task
        return task
    }

    func cancel() {
        work?.cancel()
        work = nil
        capture?.stop()
        capture = nil
        preview = nil
        audio.cancelRecording()
        audio.stopPlayback()
        state = .idle
        failure = nil
    }

    private func fail(_ error: Failure) {
        cancel()
        failure = error
    }
}

/// The only code touching the hardware. Recorder files are private temporary copies and
/// playback stays in memory. Both APIs run on the main actor.
@MainActor
final class DeviceConversationAudio: NSObject, ConversationAudio, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    private enum AudioFailure: Error { case couldNotStart, noRecording }

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var player: AVAudioPlayer?
    private var recordingEnded: ((Bool) -> Void)?
    private var playbackEnded: ((Bool) -> Void)?

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func startRecording(onEnd: @escaping (Bool) -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        recordingURL = url
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            let recording = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 48_000,
            ])
            recorder = recording
            recordingEnded = onEnd
            recording.delegate = self
            // At 48 kbps this is under 1 MiB, well below the server's 8 MiB cap.
            guard recording.record(forDuration: 120) else { throw AudioFailure.couldNotStart }
        } catch {
            cancelRecording()
            throw error
        }
    }

    func finishRecording() throws -> Data {
        guard let url = recordingURL else { throw AudioFailure.noRecording }
        defer { cancelRecording() }
        recorder?.delegate = nil
        recorder?.stop()
        return try Data(contentsOf: url)
    }

    func cancelRecording() {
        guard let url = recordingURL else { return }
        recordingEnded = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        recordingURL = nil
        try? FileManager.default.removeItem(at: url)
        Self.endRecordingSession(AVAudioSession.sharedInstance())
    }

    // Release the input-only category once the recorder has stopped. Both native attachment
    // players can then start without reconfiguring the session during recording or TTS.
    static func endRecordingSession(_ session: AVAudioSession) {
        guard session.category == .record else { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.playback, mode: .default)
    }

    func play(_ data: Data, onEnd: @escaping (Bool) -> Void) throws {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let next = try AVAudioPlayer(data: data)
            player = next
            playbackEnded = onEnd
            next.delegate = self
            guard next.play() else { throw AudioFailure.couldNotStart }
        } catch {
            if player != nil { stopPlayback() }
            else { deactivate() }
            throw error
        }
    }

    func stopPlayback() {
        guard let player else { return }
        playbackEnded = nil
        player.delegate = nil
        player.stop()
        self.player = nil
        deactivate()
    }

    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        recordingFinished(ObjectIdentifier(recorder), success: flag)
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        recordingFinished(ObjectIdentifier(recorder), success: false)
    }

    private nonisolated func recordingFinished(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let recorder, ObjectIdentifier(recorder) == id else { return }
            recordingEnded?(success)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playbackFinished(ObjectIdentifier(player), success: flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        playbackFinished(ObjectIdentifier(player), success: false)
    }

    private nonisolated func playbackFinished(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let player, ObjectIdentifier(player) == id else { return }
            playbackEnded?(success)
        }
    }
}
