import AVFoundation

typealias PCMStream = AsyncThrowingStream<[Float], Error>

@MainActor
protocol LocalCapture: AnyObject {
    func start() throws -> PCMStream
    func stop()
}

// AVAudioConverter requests input synchronously. Each conversion owns one
// buffer, consumed at most once before the audio tap returns.
private final class ConverterInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

@MainActor
final class MicrophoneCapture: LocalCapture {
    private let engine = AVAudioEngine()
    private var output: PCMStream.Continuation?
    private var interruption: NSObjectProtocol?

    func start() throws -> PCMStream {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: format, to: target) else { throw RecognitionError.capture }
        let (stream, continuation) = PCMStream.makeStream(bufferingPolicy: .bufferingOldest(128))
        output = continuation
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: nil
        ) { _ in continuation.finish(throwing: RecognitionError.capture) }
        input.installTap(onBus: 0, bufferSize: 4096, format: format,
                         block: Self.tap(converter, target, continuation))
        try engine.start()
        return stream
    }

    private nonisolated static func tap(_ converter: AVAudioConverter, _ target: AVAudioFormat,
                                        _ output: PCMStream.Continuation) -> AVAudioNodeTapBlock {
        { input, _ in
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate))
            guard let pcm = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                output.finish(throwing: RecognitionError.capture)
                return
            }
            let source = ConverterInput(input)
            let status = converter.convert(to: pcm, error: nil) { _, flag in
                let buffer = source.take()
                flag.pointee = buffer == nil ? .noDataNow : .haveData
                return buffer
            }
            guard status != .error, let channel = pcm.floatChannelData?[0] else {
                output.finish(throwing: RecognitionError.capture)
                return
            }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
            if case .dropped = output.yield(samples) { output.finish(throwing: RecognitionError.capture) }
        }
    }

    func stop() {
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        if let output {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            output.finish()
            self.output = nil
        }
        DeviceConversationAudio.endRecordingSession(AVAudioSession.sharedInstance())
    }
}

/// Scripted launches never ask for the microphone or fetch weights.
@MainActor
final class ScriptedCapture: LocalCapture {
    private var output: PCMStream.Continuation?
    func start() -> PCMStream {
        let (stream, continuation) = PCMStream.makeStream()
        output = continuation
        continuation.yield([Float](repeating: 0, count: 32_000))
        Task {
            try? await Task.sleep(for: .seconds(1))
            continuation.yield([0])
        }
        return stream
    }
    func stop() { output?.finish() }
}

final class ScriptedDecoder: LocalDecoder {
    func detect(_ samples: [Float], candidates: [String]) -> String? { candidates.first }
    func start(language: String) {}
    func push(_ samples: [Float]) -> Data {
        if samples.count == 1 {
            return Data(#"[{"type":"partial","open":[{"text":"preview"}]}]"#.utf8)
        }
        return Data(#"[{"type":"commit","words":[{"text":"Live"}]},{"type":"partial","open":[{"text":"pre"}]}]"#.utf8)
    }
    func finish() -> Data { Data(#"[{"type":"commit","words":[{"text":"dictation"}]}]"#.utf8) }
}
