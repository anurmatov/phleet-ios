import AVFoundation
import AVKit
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One row for attachments on either side of the transcript. Images load a thumbnail on sight;
/// larger media and documents download only when opened. Playback and preview use local bytes, so
/// neither the session bearer nor the authenticated URL is handed off to a system viewer.
struct SentAttachmentView: View {
    let attachment: AttachmentDescriptor
    let images: AttachmentImages?

    @State private var attempt = 0
    @State private var picture: (pixels: Int, image: UIImage)?
    @State private var gif: Data?
    @State private var showsGIF = false
    @State private var file: AttachmentPreviewFile?
    @State private var preview: URL?
    @State private var openOriginal = false
    @State private var video: AVPlayer?
    @State private var audio: AVAudioPlayer?
    @State private var preparationFailed = false
    @ScaledMetric(relativeTo: .body) private var maxSide: CGFloat = 220
    @Environment(\.displayScale) private var displayScale

    private var state: AttachmentImages.State? { images?.state(for: attachment.id) }

    private var pixels: Int { Int((maxSide * max(displayScale, 1)).rounded(.up)) }

    private var thumbnail: UIImage? {
        guard attachment.isImage, state != .gone else { return nil }
        if let picture, picture.pixels == pixels { return picture.image }
        return images?.thumbnail(for: attachment.id, pixels: pixels)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let gif {
                if !showsGIF {
                    GIFView(data: gif, maxSide: maxSide) { showsGIF = true }
                        .frame(minHeight: maxSide)
                }
            } else if let picture = thumbnail {
                Button(action: openImage) {
                    Image(uiImage: picture)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: maxSide, maxHeight: maxSide)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .frame(height: maxSide)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationSentImage.identifier)
                .accessibilityLabel(AccessibilityIdentifier.conversationSentImage.localizedLabel)
            } else if attachment.isImage, images != nil, state != .gone, state != .failed, !preparationFailed {
                ProgressView()
                    .accessibilityLabel("conversation.attachment.loading")
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentLoad.identifier)
                    .frame(maxWidth: maxSide)
                    .frame(height: maxSide)
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                            .font(.footnote)
                        if !metadata.isEmpty {
                            Text(verbatim: metadata)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: symbol)
                }
                .accessibilityElement(children: .combine)
            }

            if let video {
                InlineAttachmentVideo(player: video)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .onDisappear { video.pause() }
            }
            if let audio {
                InlineAttachmentAudio(player: audio)
            } else if file != nil, attachment.presentation == .audio {
                Text("conversation.attachment.playbackFailed")
                    .font(.footnote)
            }

            if state == .gone {
                Text("conversation.attachment.unavailable")
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentUnavailable.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.conversationAttachmentUnavailable.localizedLabel)
            } else if state == .loading, !attachment.isImage {
                ProgressView("conversation.attachment.loading")
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentLoad.identifier)
            } else if state == .failed || preparationFailed {
                Text("conversation.attachment.loadFailed")
                    .font(.footnote)
                if images != nil {
                    Button("conversation.attachment.retry") {
                        preparationFailed = false
                        attempt += 1
                    }
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentRetry.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.conversationAttachmentRetry.localizedLabel)
                }
            } else if images != nil, !attachment.isImage {
                if attachment.presentation == .file || file == nil {
                    Button {
                        if let file { preview = file.url }
                        else { attempt += 1 }
                    } label: {
                        Text(openLabel)
                    }
                    .font(.footnote)
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentOpen.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.conversationAttachmentOpen.localizedLabel)
                }
            }
            if let file {
                ShareLink(item: file.url) {
                    Label("conversation.attachment.share", systemImage: "square.and.arrow.up")
                        .font(.footnote)
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentShare.identifier)
                .accessibilityLabel(AccessibilityIdentifier.conversationAttachmentShare.localizedLabel)
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .quickLookPreview($preview)
        .fullScreenCover(isPresented: $showsGIF) {
            if let gif {
                NavigationStack {
                    GeometryReader { geometry in
                        GIFView(data: gif, maxSide: max(geometry.size.width, geometry.size.height))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .toolbar { Button("Done") { showsGIF = false } }
                }
            }
        }
        .task(id: [attempt, pixels]) {
            guard attachment.isImage || (attempt > 0 && file == nil), let images else { return }
            if !openOriginal, let cached = thumbnail {
                if picture?.pixels != pixels { picture = (pixels, cached) }
                return
            }
            await images.load(attachment.id)
            if !Task.isCancelled { prepare() }
        }
        .onChange(of: state) { _, status in
            if case .loaded? = status { prepare() }
        }
    }

    private var symbol: String {
        switch attachment.presentation {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .file: "doc"
        }
    }

    private var openLabel: LocalizedStringKey {
        attachment.presentation == .file ? "conversation.attachment.preview" : "conversation.attachment.loadPlayer"
    }

    private var name: String {
        if let fileName = attachment.fileName, !fileName.isEmpty { return fileName }
        return defaultName
    }

    private var defaultName: String {
        switch attachment.presentation {
        case .image: String(localized: "conversation.attachment.image")
        case .video: String(localized: "conversation.attachment.video")
        case .audio: String(localized: "conversation.attachment.audio")
        case .file: String(localized: "conversation.attachment.file")
        }
    }

    private var metadata: String {
        var parts: [String] = []
        if let type = attachment.contentType, !type.isEmpty { parts.append(type) }
        if let size = attachment.byteSize, size >= 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private func prepare() {
        guard let data = images?.data(for: attachment.id) else { return }
        if attachment.contentType == "image/gif" {
            guard GIFFrames(data) != nil else { preparationFailed = true; return }
            gif = data
            return
        }
        if attachment.isImage {
            if thumbnail == nil {
                if let full = UIImage(data: data) {
                    let size = Self.fitting(full.size, within: CGFloat(pixels))
                    let image = full.preparingThumbnail(of: size) ?? full
                    images?.storeThumbnail(image, for: attachment.id, pixels: pixels)
                    picture = (pixels, image)
                } else {
                    preparationFailed = true
                }
            }
            if openOriginal {
                openOriginal = false
                openImage()
            }
            return
        }
        guard attempt > 0, file == nil else { return }
        do {
            let local = try AttachmentPreviewFile(data: data, attachment: attachment)
            file = local
            switch attachment.presentation {
            case .file:
                preview = local.url
            case .video:
                video = AVPlayer(url: local.url)
            case .audio:
                audio = try? AVAudioPlayer(contentsOf: local.url)
            case .image:
                break
            }
        } catch {
            preparationFailed = true
        }
    }

    private func openImage() {
        if let file {
            preview = file.url
        } else if let data = images?.data(for: attachment.id) {
            do {
                let local = try AttachmentPreviewFile(data: data, attachment: attachment)
                file = local
                preview = local.url
            } catch {
                preparationFailed = true
            }
        } else {
            // A thumbnail can outlive its cached original.
            openOriginal = true
            attempt += 1
        }
    }

    static func fitting(_ size: CGSize, within side: CGFloat) -> CGSize {
        let longSide = max(size.width, size.height)
        guard longSide > side, longSide > 0 else { return size }
        let ratio = side / longSide
        return CGSize(width: size.width * ratio, height: size.height * ratio)
    }
}

/// The row owns the file for as long as its player, Quick Look or share sheet can need it.
final class AttachmentPreviewFile {
    let url: URL
    private let directory: URL

    init(data: Data, attachment: AttachmentDescriptor) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        // The server's filename is metadata, never a path. Keep a useful extension for system
        // viewers, even when the sender omitted the name.
        let leaf = (attachment.fileName ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
        var name = String(decoding: (leaf ?? "").utf8.prefix(160), as: UTF8.self)
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." { name = "Attachment" }
        if (name as NSString).pathExtension.isEmpty,
           let type = attachment.contentType,
           let ext = UTType(mimeType: type)?.preferredFilenameExtension {
            name += "." + ext
        }
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct InlineAttachmentVideo: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.player = player
    }
}

private struct InlineAttachmentAudio: View {
    let player: AVAudioPlayer
    @State private var failed = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let current = player.currentTime
            let playing = player.isPlaying
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if player.isPlaying { player.pause() }
                    else { failed = !player.play() }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentPlayback.identifier)
                .accessibilityLabel(playing
                                    ? AccessibilityIdentifier.conversationAttachmentPause.localizedLabel
                                    : AccessibilityIdentifier.conversationAttachmentPlayback.localizedLabel)

                Slider(value: Binding(get: { current }, set: { player.currentTime = $0 }),
                       in: 0...max(player.duration, 0.01))
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachmentPosition.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.conversationAttachmentPosition.localizedLabel)
                    .accessibilityValue(Text(verbatim: time(current)))
                Text(verbatim: "\(time(current)) / \(time(player.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if failed {
                    Text("conversation.attachment.playbackFailed")
                        .font(.footnote)
                }
            }
        }
        .onDisappear { player.pause() }
    }

    private func time(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite && seconds >= 0 && seconds < Double(Int32.max) ? Int(seconds) : 0
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
