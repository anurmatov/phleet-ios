import CryptoKit
import SwiftUI
import zlib

enum SpeechAsset: String, Sendable {
    case vad = "silero_vad.onnx", lid = "tinylid.bin"
    case english = "en.tzf", russianUkrainian = "en-ru-uk.tzf", kyrgyz = "kk-ky.tzf"

    static let packs: [Self] = [.english, .russianUkrainian, .kyrgyz]
    static let core: [Self] = [.vad, .lid]

    var languages: [String] {
        switch self {
        case .english: ["en"]
        case .russianUkrainian: ["ru", "uk"]
        case .kyrgyz: ["kk", "ky"]
        default: []
        }
    }

    var digest: String {
        switch self {
        case .vad: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"
        case .lid: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"
        case .english: "90099a89382206519d84202a902d818cac6779187932e2b1f4571c48ba314574"
        case .russianUkrainian: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"
        case .kyrgyz: "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12"
        }
    }

    static func download(_ asset: Self) async throws -> Data {
        let base = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/92e3cd22052e233b2eec70f91f5fafb6ceda338b/models/"
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: URL(string: base + asset.rawValue + ".gz")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https"
        else { throw URLError(.badServerResponse) }
        return data
    }
}

struct SpeechPacks: Sendable {
    var root = URL.applicationSupportDirectory.appending(path: "TinyASR")
    var fetch: @Sendable (SpeechAsset) async throws -> Data = { try await SpeechAsset.download($0) }
    var digest: @Sendable (SpeechAsset) -> String = { $0.digest }

    func file(_ asset: SpeechAsset) -> URL { root.appending(path: asset.rawValue) }

    var installed: [SpeechAsset] {
        SpeechAsset.packs.filter { pack in
            (SpeechAsset.core + [pack]).allSatisfy { FileManager.default.fileExists(atPath: file($0).path) }
        }
    }

    func install(_ pack: SpeechAsset, progress: @Sendable (Int, Int) async -> Void) async throws {
        let fm = FileManager.default
        var directory = root
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let staging = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let assets = SpeechAsset.core.filter { !fm.fileExists(atPath: file($0).path) } + [pack]
        for (index, asset) in assets.enumerated() {
            await progress(index, assets.count)
            let data = try await fetch(asset)
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest(asset),
                  data.starts(with: [0x1f, 0x8b]) else { throw URLError(.cannotDecodeContentData) }
            let archive = staging.appending(path: "download.gz")
            try data.write(to: archive)
            try Self.inflate(archive, into: staging.appending(path: asset.rawValue))
        }
        // Publish the pack last. A partial install never qualifies as ready.
        try Task.checkCancellation()
        for asset in assets {
            try fm.moveItem(at: staging.appending(path: asset.rawValue), to: file(asset))
        }
    }

    private static func inflate(_ source: URL, into output: URL) throws {
        guard let input = gzopen(source.path, "rb") else { throw URLError(.cannotOpenFile) }
        defer { gzclose(input) }
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = bytes.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
            guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
            if count == 0 { break }
            try handle.write(contentsOf: Data(bytes.prefix(Int(count))))
        }
    }

    func remove(_ pack: SpeechAsset) throws {
        try FileManager.default.removeItem(at: installed.count == 1 ? root : file(pack))
    }
}

@MainActor
@Observable
final class DictationSettings {
    let packs: SpeechPacks
    let scripted: Bool
    private let preferences: PreferenceStore
    var local: Bool { didSet { preferences.setBool(!local, forKey: "dictation.server") } }
    var language: String { didSet { preferences.setString(language, forKey: "dictation.language") } }
    private(set) var installed: [SpeechAsset]
    private(set) var progress: String?
    private(set) var failed: SpeechAsset?

    init(preferences: PreferenceStore, packs: SpeechPacks = SpeechPacks(), scripted: Bool = false) {
        self.preferences = preferences
        self.packs = packs
        self.scripted = scripted
        local = !preferences.bool(forKey: "dictation.server")
        let available = scripted ? [SpeechAsset.english] : packs.installed
        installed = available
        let saved = preferences.string(forKey: "dictation.language") ?? ""
        language = available.flatMap(\.languages).contains(saved) ? saved : ""
    }

    func change(_ pack: SpeechAsset) async {
        guard progress == nil else { return }
        failed = nil
        progress = "Preparing…"
        defer { progress = nil }
        do {
            if scripted {
                if installed.contains(pack) { installed.removeAll { $0 == pack } }
                else { installed.append(pack) }
            } else {
                if installed.contains(pack) { try packs.remove(pack) }
                else {
                    try await packs.install(pack) { index, total in
                        await MainActor.run { self.progress = "Downloading file \(index + 1) of \(total)…" }
                    }
                }
                installed = packs.installed
            }
            if !installed.flatMap(\.languages).contains(language) { language = "" }
        } catch {
            failed = pack
        }
    }
}

struct DictationSection: View {
    @Bindable var settings: DictationSettings

    var body: some View {
        Section("Voice dictation") {
            Picker("Engine", selection: $settings.local) {
                Text("Server Whisper").tag(false)
                Text("On-device TinyASR").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityIdentifier.dictationEngine.identifier)
            .accessibilityLabel(AccessibilityIdentifier.dictationEngine.localizedLabel)
            if settings.local {
                Picker("Language", selection: $settings.language) {
                    Text("Auto").tag("")
                    ForEach(settings.installed.flatMap(\.languages), id: \.self) { code in
                        Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
                    }
                }
                .accessibilityIdentifier(AccessibilityIdentifier.dictationLanguage.identifier)
                .accessibilityLabel(AccessibilityIdentifier.dictationLanguage.localizedLabel)
                Text("Auto detects one language per recording. The first download includes 5.8 MiB of shared files.")
                    .font(.caption)
                ForEach(SpeechAsset.packs, id: \.self) { pack in
                    let ready = settings.installed.contains(pack)
                    VStack(alignment: .leading) {
                        switch pack {
                        case .english: Text("English · 33.7 MiB")
                        case .russianUkrainian: Text("Russian, Ukrainian · 31.9 MiB")
                        case .kyrgyz: Text("Kazakh, Kyrgyz · 36 MiB")
                        case .vad, .lid: EmptyView()
                        }
                        Button(role: ready ? .destructive : nil) {
                            Task { await settings.change(pack) }
                        } label: {
                            Text(settings.failed == pack ? "Failed — Retry" : ready ? "Delete pack" : "Download")
                        }
                        .accessibilityIdentifier(AccessibilityIdentifier.dictationPack.identifier + "." + pack.rawValue)
                        .accessibilityHint(AccessibilityIdentifier.dictationPack.localizedLabel)
                        .disabled(settings.progress != nil)
                    }
                }
                if let progress = settings.progress { ProgressView { Text(progress) } }
                Text("TinyASR by dkaraush · TelegramMessenger models · Apache 2.0").font(.caption2)
            }
        }
    }
}
