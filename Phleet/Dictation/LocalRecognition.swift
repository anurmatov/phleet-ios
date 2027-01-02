import Foundation
import TinyASR

struct DictationPreview: Equatable, Sendable {
    var committed = ""
    var partial = ""

    private struct Event: Decodable {
        struct Word: Decodable { let text: String }
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    mutating func apply(_ json: Data) throws {
        for event in try JSONDecoder().decode([Event].self, from: json) {
            switch event.type {
            case "commit", "replace":
                if event.type == "replace" { committed = "" }
                let words = (event.words ?? []).map(\.text)
                committed = ([committed] + words).filter { !$0.isEmpty }.joined(separator: " ")
                partial = ""
            case "partial":
                partial = ((event.open ?? []) + (event.tail ?? [])).map(\.text).joined(separator: " ")
            default: break
            }
        }
    }
}

enum RecognitionError: Error { case invalidModel, capture }

protocol LocalDecoder: AnyObject {
    func detect(_ samples: [Float], candidates: [String]) throws -> String?
    func start(language: String) throws
    func push(_ samples: [Float]) throws -> Data
    func finish() throws -> Data
}

/// One consumer owns every native handle, including while draining on Done.
struct LocalRecognition {
    let decoder: LocalDecoder
    let candidates: [String]
    let language: String
    private(set) var preview = DictationPreview()
    private var buffer: [Float] = []
    private var started = false

    init(decoder: LocalDecoder, candidates: [String], language: String) {
        self.decoder = decoder
        self.candidates = candidates
        self.language = language
    }

    mutating func push(_ samples: [Float], stopping: Bool = false) throws {
        var input = samples
        if !started {
            var code = language
            if code.isEmpty {
                buffer += samples
                guard !buffer.isEmpty, stopping || buffer.count >= 32_000 else { return }
                guard let detected = try decoder.detect(buffer, candidates: candidates) else {
                    // Retain a short overlap across silent windows.
                    buffer = Array(buffer.suffix(3_200))
                    return
                }
                code = detected
                input = buffer
                buffer = []
            }
            // TinyLID and saved settings use "en"; the dedicated TZF8 session uses "en-US".
            if code == "en-US" { code = "en" }
            guard candidates.contains(code) else { throw RecognitionError.invalidModel }
            try decoder.start(language: code)
            started = true
        }
        if !input.isEmpty { try preview.apply(decoder.push(input)) }
    }

    mutating func finish() throws -> String {
        if !started { try push([], stopping: true) }
        guard started else { return "" }
        try preview.apply(decoder.finish())
        return preview.committed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class TinyDecoder: LocalDecoder {
    private let packs: SpeechPacks
    private var detector: OpaquePointer?
    private var models: OpaquePointer?
    private var session: OpaquePointer?

    init(packs: SpeechPacks) { self.packs = packs }

    deinit {
        tinyasr_session_free(session)
        tinyasr_free(models)
        tinylid_free(detector)
    }

    static var version: UInt32 { tinyasr_version() }

    func detect(_ samples: [Float], candidates: [String]) throws -> String? {
        if detector == nil {
            let lid = try Data(contentsOf: packs.file(.lid))
            let vad = try Data(contentsOf: packs.file(.vad))
            detector = lid.withUnsafeBytes { tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            guard let detector, vad.withUnsafeBytes({ bytes in
                tinylid_set_vad(detector, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }) == 0 else { throw RecognitionError.invalidModel }
        }
        var code = [CChar](repeating: 0, count: 32)
        let result = tinylid_detect(detector, samples, samples.count, candidates.joined(separator: ","), &code, 32, nil)
        guard result >= 0 else { throw RecognitionError.invalidModel }
        return result == 1 ? code.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : nil
    }

    static func route(_ code: String) throws -> (pack: SpeechAsset, language: String) {
        guard let pack = SpeechAsset.packs.first(where: { $0.languages.contains(code) })
        else { throw RecognitionError.invalidModel }
        return (pack, pack == .english ? "en-US" : code)
    }

    func start(language: String) throws {
        guard Self.version == 11 else { throw RecognitionError.invalidModel }
        let route = try Self.route(language)
        tinylid_free(detector)
        detector = nil
        models = tinyasr_load_file(packs.file(route.pack).path, packs.file(.vad).path, nil, 0)
        guard let models else { throw RecognitionError.invalidModel }
        session = tinyasr_session_new(models, route.language, nil, 0, 0, nil, 0)
        guard session != nil else { throw RecognitionError.invalidModel }
    }

    func push(_ samples: [Float]) throws -> Data {
        try copy(tinyasr_session_push(session, samples, samples.count))
    }

    func finish() throws -> Data { try copy(tinyasr_session_finish(session)) }

    private func copy(_ result: UnsafePointer<CChar>?) throws -> Data {
        guard let result else { throw RecognitionError.invalidModel }
        return Data(bytes: result, count: strlen(result))
    }
}
