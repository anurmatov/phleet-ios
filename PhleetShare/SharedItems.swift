import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Reads what another app handed over: text, a web address, images, videos.
///
/// Whatever arrives is someone else's data and is treated as such. An address is kept only when
/// it opens a web page; preparing an image or a video belongs to `ShareModel`; anything
/// else is left where it was.
///
/// The extension is ended by the system at about 120 MB, without a word. So nothing here holds a
/// large file in memory or decodes a picture whole when there is another way.
enum SharedItems {

    @MainActor
    static func load(from context: NSExtensionContext?, into model: ShareModel) async {
        let items = context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        await load(providers: items.flatMap { $0.attachments ?? [] }, into: model)
    }

    @MainActor
    static func load(providers: [NSItemProvider], into model: ShareModel) async {
        model.isPreparing = true
        defer { model.isPreparing = false }
        var texts: [String] = []
        for provider in providers {
            // A Live Photo has an image and a movie. It goes as the image, once.
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if model.isFull {
                    model.add(image: Data())
                } else {
                    var image = await imageData(from: provider)
                    if image == nil, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        image = await fileImageData(from: provider)
                        if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier),
                           let data = image, !ImagePreparation.isGIF(data) {
                            image = nil
                        }
                    }
                    model.add(image: image ?? Data())
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                await addVideo(from: provider, to: model)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let image = await fileImageData(from: provider, read: !model.isFull) {
                    model.add(image: image)
                } else {
                    await addVideo(from: provider, to: model)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await url(from: provider), isWebAddress(url) {
                    texts.append(url.absoluteString)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await text(from: provider) {
                    texts.append(text)
                }
            }
        }
        model.add(texts: texts)
    }

    /// `http` or `https` and nothing else. A file address names something on this phone that
    /// the agent cannot read, and would tell it only a path.
    static func isWebAddress(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    @MainActor
    static func imageData(from provider: NSItemProvider) async -> Data? {
        let image = UTType.image.identifier
        let concrete = provider.registeredTypeIdentifiers.first {
            $0 != image && UTType($0)?.conforms(to: .image) == true
        }
        // Asking for public.image first can return a single UIImage for an animated GIF.
        let isGIF = provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier)
        let identifiers = isGIF ? [UTType.gif.identifier] : [image] + (concrete.map { [$0] } ?? [])
        func accepts(_ data: Data) -> Bool {
            if ImagePreparation.isGIF(data) { return true } // Let the model report the size limit without decoding.
            return !isGIF && isImage(data)
        }

        // The file first, because its bytes stay on disk. The item last: it can be a decoded image.
        for identifier in identifiers {
            let file: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { @Sendable url, _ in
                    // The provider can remove its temporary copy as soon as this callback returns.
                    continuation.resume(returning: url.flatMap { readFile($0) })
                }
            }
            if let file, accepts(file) { return file }

            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { @Sendable data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, accepts(data) { return data }

            let item: Data? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: identifier, options: nil) { @Sendable item, _ in
                    continuation.resume(returning: imageBytes(from: item, allowImageObject: !isGIF))
                }
            }
            if let item, accepts(item) { return item }
        }
        return nil
    }

    @MainActor
    private static func addVideo(from provider: NSItemProvider, to model: ShareModel) async {
        guard !model.isFull, let copy = await movieCopy(from: provider) else {
            await model.add(video: nil)
            return
        }
        await model.add(video: copy)
        VideoPreparation.remove(copy)
    }

    /// The shared movie in a file of our own, whether it came as a movie or as a file's address.
    /// `nil` when it is neither, or cannot be read.
    @MainActor
    private static func movieCopy(from provider: NSItemProvider) async -> URL? {
        let movie: URL? = await withCheckedContinuation { continuation in
            guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
                continuation.resume(returning: nil)
                return
            }
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { @Sendable url, _ in
                // The provider can remove its temporary copy as soon as this callback returns.
                continuation.resume(returning: url.flatMap { try? VideoPreparation.temporaryCopy(of: $0) })
            }
        }
        if let movie { return movie }

        return await withCheckedContinuation { continuation in
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
                continuation.resume(returning: nil)
                return
            }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, _ in
                continuation.resume(returning: fileURL(from: item).flatMap { copyMovie(at: $0) })
            }
        }
    }

    private static func copyMovie(at url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard contentType(of: url)?.conforms(to: .movie) == true else { return nil }
        return try? VideoPreparation.temporaryCopy(of: url)
    }

    @MainActor
    static func fileImageData(from provider: NSItemProvider, read: Bool = true) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, _ in
                continuation.resume(
                    returning: fileURL(from: item).flatMap { readFile($0, imageOnly: true, read: read) }
                )
            }
        }
    }

    private static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static func imageBytes(from item: NSSecureCoding?, allowImageObject: Bool) -> Data? {
        if allowImageObject, let image = item as? UIImage {
            return ImagePreparation.scaledDown(image, maxSide: ImagePreparation.maxSide).pngData()
        }
        if let url = item as? URL { return readFile(url) }
        return item as? Data
    }

    private static func fileURL(from item: NSSecureCoding?) -> URL? {
        (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
    }

    private static func contentType(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
    }

    private static func readFile(_ url: URL, imageOnly: Bool = false, read: Bool = true) -> Data? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        if imageOnly, contentType(of: url)?.conforms(to: .image) != true { return nil }
        // A recognized image that is unreadable or over the count limit is still counted.
        guard read, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            return Data()
        }
        // Mapped, so the bytes are read from the file as they are needed and take no memory of ours.
        // They stay readable after the provider removes its copy.
        return (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
    }

    @MainActor
    private static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    @MainActor
    private static func text(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { @Sendable text, _ in
                continuation.resume(returning: text)
            }
        }
    }
}
