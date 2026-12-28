import ImageIO
import SwiftUI
import UIKit

/// The share sheet: check who it goes to, look over what will be sent, send it.
///
/// One screen and one send. There is no thread here and no reply: the message goes into the
/// agent's thread, the same one the app shows, and the answer arrives there.
struct ShareView: View {

    let model: ShareModel
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                recipientSection
                messageSection
                outcomeSection
            }
            .navigationTitle(Text("share.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        cancel()
                    } label: {
                        Text("share.cancel")
                    }
                    .accessibilityIdentifier(AccessibilityIdentifier.shareCancel.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.shareCancel.localizedLabel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await model.send() }
                    } label: {
                        Text("share.send")
                    }
                    .disabled(!model.canSend)
                    .accessibilityIdentifier(AccessibilityIdentifier.shareSend.identifier)
                    .accessibilityLabel(AccessibilityIdentifier.shareSend.localizedLabel)
                }
            }
        }
        .onChange(of: model.sending) { _, sending in
            guard case .sent = sending else { return }
            // Long enough to read that it went, then out of the way.
            Task {
                try? await Task.sleep(nanoseconds: 900_000_000)
                done()
            }
        }
    }

    // MARK: - Who to

    @ViewBuilder
    private var recipientSection: some View {
        Section {
            switch model.agents {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity)

            case .failed(let failure):
                Label {
                    Text(verbatim: failure.localizedMessage).font(.footnote)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.shareState.identifier)

                Button {
                    Task { await model.loadAgents() }
                } label: {
                    Text("share.retry")
                }

            case .loaded:
                if model.listedAgents.isEmpty {
                    Text("share.noAgents")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AccessibilityIdentifier.shareState.identifier)
                } else {
                    recipientRow
                }
            }
        }
    }

    /// One row however many agents there are, so the message stays on screen under it.
    private var recipientRow: some View {
        NavigationLink {
            ShareRecipientPicker(model: model)
        } label: {
            HStack {
                Text("share.agents.title")
                    .foregroundStyle(.secondary)
                if let agent = model.selectedAgent {
                    ShareAgentLabel(agent: agent, avatars: model.avatars)
                } else {
                    Text("share.agents.choose")
                }
            }
        }
        .accessibilityIdentifier(AccessibilityIdentifier.shareRecipient.identifier)
        .accessibilityLabel(AccessibilityIdentifier.shareRecipient.localizedLabel)
        .accessibilityValue(model.selectedAgent?.displayName ?? String(localized: "share.agents.choose"))
    }

    // MARK: - What

    private var messageSection: some View {
        Section {
            TextField(
                "share.message.prompt",
                text: Binding(get: { model.text }, set: { model.text = $0 }),
                axis: .vertical
            )
            .lineLimit(3...10)
            .accessibilityIdentifier(AccessibilityIdentifier.shareMessage.identifier)
            .accessibilityLabel(AccessibilityIdentifier.shareMessage.localizedLabel)

            if !model.images.isEmpty || !model.videos.isEmpty {
                HStack(spacing: 8) {
                    ForEach(model.images.indices, id: \.self) { index in
                        if let thumbnail = thumbnail(from: model.images[index]) {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    ForEach(model.videos.indices, id: \.self) { index in
                        videoChip(model.videos[index])
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: attachmentSummary))
                .accessibilityIdentifier(AccessibilityIdentifier.shareImages.identifier)
            }

            if model.isPreparing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("share.preparing")
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("share.message.title")
        } footer: {
            if model.skippedCount > 0 {
                Text("share.images.skipped")
            }
            if model.skippedOversizedGIF {
                Text(verbatim: QuickActions.Failure.gifTooLarge.localizedMessage)
            }
            if model.skippedOversizedVideo {
                Text("share.video.tooLarge")
            }
        }
    }

    private func videoChip(_ video: ShareModel.Video) -> some View {
        ZStack {
            if let preview = video.preview, let picture = UIImage(data: preview) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary
            }
            Image(systemName: "play.circle.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .shadow(radius: 2)
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var attachmentSummary: String {
        var parts: [String] = []
        if !model.images.isEmpty {
            parts.append(String(model.images.count) + " " + String(localized: "share.images"))
        }
        if !model.videos.isEmpty {
            parts.append(String(model.videos.count) + " " + String(localized: "share.videos"))
        }
        return parts.joined(separator: ", ")
    }

    private func thumbnail(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 156,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: - What happened

    @ViewBuilder
    private var outcomeSection: some View {
        switch model.sending {
        case .idle:
            EmptyView()

        case .sending:
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("share.sending")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.shareState.identifier)
            }

        case .sent(let agentName):
            Section {
                Label {
                    Text(verbatim: String(localized: "shortcut.ask.sent") + " " + agentName + ".")
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.shareState.identifier)
            } footer: {
                Text("share.sent.help")
            }

        case .failed(let failure):
            Section {
                Label {
                    Text(verbatim: failure.localizedMessage).font(.footnote)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.shareState.identifier)
            }
        }
    }
}

private struct ShareAgentLabel: View {
    let agent: ChatAgent
    let avatars: AvatarStore?

    var body: some View {
        HStack {
            AvatarView(name: agent.displayName, locator: AvatarLocator(
                id: agent.id, kind: "agent", version: agent.avatarVersion
            ))
            .environment(\.avatarStore, avatars)
            .accessibilityHidden(true)
            Text(verbatim: agent.displayName)
                .foregroundStyle(.primary)
        }
    }
}

/// Every agent that takes chat, with a search. Choosing one goes back to the message.
struct ShareRecipientPicker: View {

    let model: ShareModel

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let agents = model.listedAgents(matching: query)
        List(agents) { agent in
            row(agent)
        }
        .overlay {
            if agents.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("share.agents.search")
        )
        .navigationTitle(Text("share.agents.choose"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ agent: ChatAgent) -> some View {
        let isSelected = model.selectedAgentName == agent.agentName
        return Button {
            model.selectedAgentName = agent.agentName
            dismiss()
        } label: {
            HStack {
                ShareAgentLabel(agent: agent, avatars: model.avatars)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        // Plain, because a list tints a button's text, and its `.primary` with it.
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityIdentifier.shareAgent.identifier)
        .accessibilityLabel(agent.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
