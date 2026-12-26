import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Reads what another app handed over: text, a web address, images.
///
/// Whatever arrives is someone else's data and is treated as such. An address is kept only when
/// it opens a web page; image preparation belongs to `ShareModel`; anything
/// else is left where it was.
enum SharedItems {

    @MainActor
    static func load(from context: NSExtensionContext?, into model: ShareModel) async {
        let items = context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        await load(providers: items.flatMap { $0.attachments ?? [] }, into: model)
    }

    @MainActor
    static func load(providers: [NSItemProvider], into model: ShareModel) async {
        var texts: [String] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if model.images.count == ShareModel.maxImages {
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
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let image = await fileImageData(from: provider, read: model.images.count < ShareModel.maxImages) {
                    model.add(image: image)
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

        for identifier in identifiers {
            let item: Data? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: identifier, options: nil) { @Sendable item, _ in
                    continuation.resume(returning: imageBytes(from: item, allowImageObject: !isGIF))
                }
            }
            if let item, accepts(item) { return item }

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
        }
        return nil
    }

    @MainActor
    static func fileImageData(from provider: NSItemProvider, read: Bool = true) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap {
                    URL(dataRepresentation: $0, relativeTo: nil)
                }
                continuation.resume(returning: url.flatMap { readFile($0, imageOnly: true, read: read) })
            }
        }
    }

    private static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static func imageBytes(from item: NSSecureCoding?, allowImageObject: Bool) -> Data? {
        if allowImageObject, let image = item as? UIImage { return image.pngData() }
        if let url = item as? URL { return readFile(url) }
        return item as? Data
    }

    private static func readFile(_ url: URL, imageOnly: Bool = false, read: Bool = true) -> Data? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let properties = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        if imageOnly {
            let type = properties?.contentType ?? UTType(filenameExtension: url.pathExtension)
            guard type?.conforms(to: .image) == true else { return nil }
        }
        // A recognized image that is unreadable or over the count limit is still counted.
        guard read, properties?.isRegularFile == true else { return Data() }
        return (try? Data(contentsOf: url)) ?? Data()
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
