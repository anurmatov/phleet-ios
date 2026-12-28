import AVFoundation
import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers

enum LibraryVideo: Transferable {
    case ready(Data)
    case tooLarge

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation<LibraryVideo>(importedContentType: .movie) { received in
            // Photos owns the received file. Never use its URL beyond this callback.
            let copy = try VideoPreparation.temporaryCopy(of: received.file)
            defer { VideoPreparation.remove(copy) }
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

    /// A copy in a folder of its own, for a file whose owner takes it back. End with `remove`.
    nonisolated static func temporaryCopy(of file: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let copy = directory.appendingPathComponent(file.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: file, to: copy)
        } catch {
            remove(copy)
            throw error
        }
        return copy
    }

    nonisolated static func remove(_ temporaryCopy: URL) {
        try? FileManager.default.removeItem(at: temporaryCopy.deletingLastPathComponent())
    }

    static func prepare(_ input: URL) async throws -> Data {
        try await prepare(input, maxBytes: ImagePreparation.maxBytes, export: exportMP4)
    }

    /// A small picture of how the video starts, or `nil` when this phone cannot draw one.
    static func preview(of file: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 156, height: 156)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: frame).jpegData(compressionQuality: 0.7)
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
