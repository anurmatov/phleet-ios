import SwiftUI

struct LinkPreviewViewport {
    static let space = "transcript-viewport"

    let cache: LinkPreviewCache
    let origin: URL
    let height: CGFloat
}

private struct LinkPreviewViewportKey: EnvironmentKey {
    static let defaultValue: LinkPreviewViewport? = nil
}

extension EnvironmentValues {
    var linkPreviewViewport: LinkPreviewViewport? {
        get { self[LinkPreviewViewportKey.self] }
        set { self[LinkPreviewViewportKey.self] = newValue }
    }
}

/// Observe the message, not the card: there is no placeholder to lay out before metadata arrives.
struct LinkPreviewMessage: ViewModifier {
    private struct Request: Equatable {
        let url: URL
        let session: ObjectIdentifier
    }

    private let text: String
    private let onOwnBubble: Bool
    @Environment(\.linkPreviewViewport) private var viewport
    @State private var visible = false
    @State private var result: (Request, LinkPreview?)?

    /// `onOwnBubble`: on the reader's own colour the card is an outline in the text's colour, as a
    /// tinted ground or a fainter shade of the text would be hard to read there.
    init(text: String, onOwnBubble: Bool = false) {
        self.text = text
        self.onOwnBubble = onOwnBubble
    }

    func body(content: Content) -> some View {
        if let viewport, let url = PreviewLink.first(in: text, origin: viewport.origin) {
            let request = Request(url: url, session: ObjectIdentifier(viewport.cache))
            let cached = viewport.cache.cached(url)
            let height = viewport.height
            VStack(alignment: .leading, spacing: 0) {
                content.onGeometryChange(for: Bool.self) { geometry in
                    let frame = geometry.frame(in: .named(LinkPreviewViewport.space))
                    return frame.maxY > 0 && frame.minY < height
                } action: { visible = $0 }
                if let preview = cached?.preview ?? (result?.0 == request ? result?.1 : nil) {
                    card(preview, url: url).padding(.top, 6)
                }
            }
            .task(id: visible ? request : nil) {
                guard visible, cached == nil, result?.0 != request else { return }
                let preview = await viewport.cache.load(url)
                guard !Task.isCancelled else { return }
                result = (request, preview)
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private func card(_ preview: LinkPreview, url: URL) -> some View {
        let image = preview.imageUrl.flatMap { PreviewLink.isWebURL($0) && $0.scheme == "https" ? $0 : nil }
        let site = preview.siteName ?? url.host ?? ""
        if preview.title != nil || preview.description != nil || preview.siteName != nil || image != nil {
            Link(destination: url) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: site).font(.caption).lineLimit(1)
                            .foregroundStyle(onOwnBubble ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                        if let title = preview.title {
                            Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        if let description = preview.description {
                            Text(verbatim: description).font(.caption).lineLimit(2)
                        }
                    }
                    if let image {
                        AsyncImage(url: image) { phase in
                            if let thumbnail = phase.image {
                                thumbnail.resizable().scaledToFill().frame(width: 48, height: 48)
                                    .clipShape(.rect(cornerRadius: 6))
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
                .padding(8)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8)
                    if onOwnBubble { shape.strokeBorder(.primary) } else { shape.fill(.quaternary) }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: [site, preview.title, preview.description].compactMap { $0 }
                .joined(separator: ", ")))
            .accessibilityIdentifier("conversation.linkPreview")
        }
    }
}
