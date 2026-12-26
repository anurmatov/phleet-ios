import ImageIO
import SwiftUI
import UIKit

struct GIFPlayback {
    var reduceMotion: Bool
    var userChoice: Bool?
    var isPlaying: Bool { userChoice ?? !reduceMotion }

    mutating func toggle() { userChoice = !isPlaying }

    mutating func updateReduceMotion(_ enabled: Bool) {
        reduceMotion = enabled
        userChoice = nil
    }
}

struct GIFFrames {
    private let source: CGImageSource
    var count: Int { CGImageSourceGetCount(source) }

    static func isGIF(_ data: Data) -> Bool {
        data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)
    }

    init?(_ data: Data) {
        guard Self.isGIF(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        self.source = source
    }

    func frame(_ index: Int, maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    func delay(_ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let seconds = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        return seconds.isFinite && seconds >= 0.02 ? min(seconds, 60) : 0.1
    }
}

struct GIFView: View {
    let data: Data
    let maxSide: CGFloat
    var open: (() -> Void)? = nil
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = GIFPlayback(reduceMotion: GIFView.initialReduceMotion)

    private static var initialReduceMotion: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return UIAccessibility.isReduceMotionEnabled ||
            (arguments.contains(LaunchArguments.scriptedBackend) && arguments.contains(LaunchArguments.scriptedReduceMotion))
    }
    @State private var image: UIImage?
    @State private var index = 0

    var body: some View {
        VStack(spacing: 4) {
            if let image {
                if let open {
                    Button(action: open) { picture(image) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open animated GIF")
                        .accessibilityIdentifier("attachment.gif.image")
                } else {
                    picture(image)
                        .accessibilityLabel("Animated GIF")
                        .accessibilityIdentifier("attachment.gif.image")
                }
            }
            Button(playback.isPlaying ? "Pause GIF" : "Play GIF") { playback.toggle() }
                .font(.caption)
                .accessibilityIdentifier("attachment.gif.playback")
        }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled { index = 0 }
            playback.updateReduceMotion(enabled)
        }
        .task(id: playback.isPlaying) {
            guard let frames = GIFFrames(data) else { return }
            let pixels = max(1, Int(maxSide * scale))
            image = frames.frame(index, maxPixels: pixels)
            guard playback.isPlaying, frames.count > 1 else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(frames.delay(index))) }
                catch { return }
                index = (index + 1) % frames.count
                image = frames.frame(index, maxPixels: pixels)
            }
        }
    }

    private func picture(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable().scaledToFit()
            .frame(maxWidth: maxSide, maxHeight: maxSide)
    }
}
