import AVFoundation
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

enum LibraryVideo: Transferable {
    case ready(Data)
    case tooLarge

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation<LibraryVideo>(importedContentType: .movie) { received in
            // Photos owns the received file. Never use its URL beyond this callback.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let copy = directory.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            do {
                return .ready(try await VideoPreparation.prepare(copy))
            } catch VideoPreparation.Failure.tooLarge {
                return .tooLarge
            }
        }
    }
}

@MainActor
enum VideoPreparation {
    enum Failure: Error, Equatable {
        case exportUnavailable, unreadable, tooLarge
    }

    static func prepare(_ input: URL) async throws -> Data {
        try await prepare(input, maxBytes: ConversationModel.maxFileBytes, export: exportMP4)
    }

    /// Both presets encode H.264. Check the disk size before bringing an export into memory.
    static func prepare(
        _ input: URL,
        maxBytes: Int,
        export: (URL, URL, String) async throws -> Void
    ) async throws -> Data {
        for preset in [AVAssetExportPresetMediumQuality, AVAssetExportPreset640x480] {
            try Task.checkCancellation()
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            try await export(input, output, preset)
            try Task.checkCancellation()
            guard let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
                throw Failure.unreadable
            }
            if size <= maxBytes {
                let bytes = try Data(contentsOf: output)
                if bytes.count <= maxBytes { return bytes }
            }
        }
        throw Failure.tooLarge
    }

    private static func exportMP4(_ input: URL, _ output: URL, _ preset: String) async throws {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: input), presetName: preset),
              session.supportedFileTypes.contains(.mp4)
        else { throw Failure.exportUnavailable }
        try await session.export(to: output, as: .mp4)
    }
}
