import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The one place to say something. The only part of the thread's screen that reads the draft.
struct ConversationComposerView: View {

    @Environment(AppEnvironment.self) private var appEnvironment

    let model: ConversationModel
    let speech: SessionSpeech
    let roomPrincipal: String?
    /// Raised by each send, so the thread can show the new message.
    @Binding var scrollRequest: Int
    @FocusState.Binding var composerFocused: Bool

    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showsPhotoLibrary = false
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    @State private var showsExpandedDraft = false
    @State private var draftIsTall = false
    @State private var pickerTask: Task<Void, Never>?
    @ScaledMetric(relativeTo: .body) private var tallDraftHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .body) private var draftImageSide: CGFloat = 56

    var body: some View {
        let draft = self.draft
        VStack(alignment: .leading, spacing: 8) {
            stopNotice

            replyingRow

            if let failure = model.sendFailure {
                Text(failureKey(failure))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !model.isWithinInboundLimit(draft.wrappedValue) {
                Text("conversation.composer.limit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationComposerLimit.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationComposerLimit.localizedLabel
                    )
            }

            draftImagesRow

            if let failure = model.attachmentFailure {
                Text(attachmentFailureKey(failure))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationAttachmentNotice.identifier
                    )
            }

            if let failure = model.speechAudio.failure {
                Text(String(localized: failure.message))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let preview = model.speechAudio.preview {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(preview.committed.isEmpty && preview.partial.isEmpty ? "Listening…" : preview.committed)
                            .accessibilityIdentifier(AccessibilityIdentifier.dictationCommitted.identifier)
                        Text(preview.partial).foregroundStyle(.secondary)
                            .accessibilityIdentifier(AccessibilityIdentifier.dictationPartial.identifier)
                    }
                    .lineLimit(4)
                    HStack {
                        Button("Cancel") { model.speechAudio.cancel() }
                            .accessibilityIdentifier(AccessibilityIdentifier.dictationCancel.identifier)
                            .accessibilityLabel(AccessibilityIdentifier.dictationCancel.localizedLabel)
                        Spacer()
                        if model.speechAudio.state == .recording {
                            Button("Done") { model.speechAudio.finishLocal() }
                                .accessibilityIdentifier(AccessibilityIdentifier.dictationDone.identifier)
                                .accessibilityLabel(AccessibilityIdentifier.dictationDone.localizedLabel)
                        } else { ProgressView() }
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            } else if model.speechAudio.state == .recording {
                Label("conversation.speech.recording", systemImage: "waveform")
                    .font(.caption)
            }

            if model.room == nil { stopButton }
            if let room = model.room,
               let mention = RoomMention(draft.wrappedValue, agents: room.agents ?? []),
               !mention.matches.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(mention.matches, id: \.self) { agent in
                            Button("@" + agent) { draft.wrappedValue = mention.replacing(with: agent) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            composerControls(draft: draft)

            if model.attachmentsUnsupported {
                // Said plainly rather than implied by a button that went away: this server has
                // images switched off, and someone looking for the picker should find out why
                // instead of concluding the app is broken.
                Text("conversation.media.unsupported")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationMediaUnsupported.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationMediaUnsupported.localizedLabel
                    )
            }
        }
        .padding()
        .background(.thinMaterial)
        .onChange(of: pickedItems) { _, items in
            addPicked(items)
        }
        .onDisappear { pickerTask?.cancel() }
        .sheet(isPresented: $showsExpandedDraft) { expandedDraft(draft: draft) }
    }

    /// This agent's draft. Held on the environment, one per agent, so a message typed to one
    /// agent is never offered for sending to another — and so signing out does not discard it.
    private var draft: Binding<String> {
        let environment = appEnvironment
        let agentName = model.agent.agentName
        return Binding(
            get: { environment.draft(for: agentName) },
            set: { environment.setDraft($0, for: agentName) }
        )
    }

    /// Stop, while a turn of this thread is running. One tap: stopping costs the answer that was
    /// on its way and nothing else, and the moment it is wanted is the moment a second tap is
    /// one too many. It sits beside Send, where the thumb already is, and Send stays: a message
    /// written while the agent works joins the turn or waits behind it.
    @ViewBuilder
    private var stopButton: some View {
        if model.canStop || model.isStopping {
            Button(role: .destructive) {
                Task { await model.stop() }
            } label: {
                Label {
                    Text(model.isStopping ? "conversation.stop.stopping" : "conversation.stop")
                } icon: {
                    Image(systemName: "stop.circle")
                }
                .labelStyle(.iconOnly)
                .imageScale(.large)
            }
            .buttonStyle(.bordered)
            .disabled(model.isStopping)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationStop.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationStop.localizedLabel)
        }
    }

    /// What the message being written answers, with a way to take that back.
    @ViewBuilder
    private var replyingRow: some View {
        if let replyingTo = model.replyingTo {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left")
                    .imageScale(.small)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                QuotedMessageView(quoted: replyingTo, agentName: model.agent.displayName, roomPrincipal: roomPrincipal)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.cancelReply()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .imageScale(.large)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationReplyCancel.identifier)
                .accessibilityLabel(AccessibilityIdentifier.conversationReplyCancel.localizedLabel)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationReplyingTo.identifier)
        }
    }

    @ViewBuilder
    private var stopNotice: some View {
        if let failure = model.stopFailure {
            Text(stopFailureKey(failure))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationStopNotice.identifier)
        }
    }

    /// The images picked for this message, each with a way to take it back out.
    @ViewBuilder
    private var draftImagesRow: some View {
        if !model.draftImages.isEmpty || model.isPreparingAttachments {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.draftImages) { image in
                        draftImage(image)
                    }
                    if model.isPreparingAttachments || model.isUploading {
                        ProgressView()
                    }
                }
            }
        }
    }

    private func draftImage(_ image: ConversationModel.OutgoingImage) -> some View {
        ZStack(alignment: .topTrailing) {
            if image.isFile {
                // A file is named, never drawn.
                VStack(spacing: 4) {
                    Image(systemName: UTType(filenameExtension: (image.fileName as NSString).pathExtension)?
                        .conforms(to: .movie) == true ? "video" : "doc")
                    Text(verbatim: image.fileName)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                .padding(6)
                .frame(width: draftImageSide * 1.6, height: draftImageSide)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachment.identifier)
                .accessibilityLabel(
                    AccessibilityIdentifier.conversationAttachment.localizedLabel + ". " + image.fileName
                )
            } else if let picture = UIImage(data: image.jpeg) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: draftImageSide, height: draftImageSide)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier(
                        AccessibilityIdentifier.conversationAttachment.identifier
                    )
                    .accessibilityLabel(
                        AccessibilityIdentifier.conversationAttachment.localizedLabel
                    )
            }

            Button {
                model.removeImage(id: image.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .disabled(model.isUploading)
            .accessibilityIdentifier(
                AccessibilityIdentifier.conversationAttachmentRemove.identifier
            )
            .accessibilityLabel(
                AccessibilityIdentifier.conversationAttachmentRemove.localizedLabel
            )
        }
    }

    private func composerControls(draft: Binding<String>) -> some View {
        let heightThreshold = tallDraftHeight
        return HStack(alignment: .bottom, spacing: 6) {
            imagePicker
            VStack(alignment: .trailing, spacing: 2) {
                if draftIsTall || draft.wrappedValue.contains(where: \.isNewline) {
                    Button {
                        composerFocused = false
                        showsExpandedDraft = true
                    } label: {
                        Label("conversation.composer.expand", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                composerField(draft: draft)
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.size.height >= heightThreshold
                    } action: { isTall in
                        draftIsTall = isTall
                    }
            }
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            trailingAction(draft: draft)
        }
        .padding(4)
        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 20))
        .animation(.easeInOut(duration: 0.15), value: draftIsTall)
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
    }

    private func expandedDraft(draft: Binding<String>) -> some View {
        NavigationStack {
            TextEditor(text: draft)
                .padding(.horizontal)
                .accessibilityLabel(AccessibilityIdentifier.conversationComposer.localizedLabel)
                .navigationTitle(Text("conversation.composer.expandedTitle"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("conversation.composer.expandedDone") { showsExpandedDraft = false }
                    }
                }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func trailingAction(draft: Binding<String>) -> some View {
        let action = ComposerAction.select(text: draft.wrappedValue, hasAttachments: !model.draftImages.isEmpty,
                                            stt: speech.stt, state: model.speechAudio.state)
        if appEnvironment.dictation.local {
            if model.speechAudio.preview == nil {
                Button {
                    let environment = appEnvironment
                    let name = model.agent.agentName
                    model.speechAudio.startLocal(environment.dictation) { words in
                        environment.appendDictation(words, for: name)
                    }
                } label: {
                    Image(systemName: "mic").frame(width: 36, height: 36)
                }
                .accessibilityIdentifier(AccessibilityIdentifier.dictationMic.identifier)
                .accessibilityLabel(AccessibilityIdentifier.dictationMic.localizedLabel)
                if action == .send { sendButton(draft: draft) }
            }
        } else if action == .send {
            sendButton(draft: draft)
        } else {
            let title: LocalizedStringKey = action == .mic ? "conversation.speech.dictate"
                : action == .stopRecording ? "conversation.speech.stopDictation" : "conversation.speech.cancelDictation"
            Button {
                let environment = appEnvironment
                let name = model.agent.agentName
                model.speechAudio.toggleDictation { words in
                    environment.appendDictation(words, for: name)
                }
            } label: {
                if action == .cancelDictation {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: action == .mic ? "mic" : "stop.circle.fill")
                        .foregroundStyle(action == .mic ? Color.accentColor : .red)
                        .frame(width: 36, height: 36)
                }
            }
            .accessibilityLabel(Text(title))
            .buttonStyle(.borderless)
        }
    }

    /// The system's photo picker. It runs outside this app and hands over only what was picked,
    /// so nothing here asks for access to the photo library.
    @ViewBuilder
    private var imagePicker: some View {
        if !model.attachmentsUnsupported {
            // One button, three places a thing to send can come from. Each is the system's own
            // screen and hands over only what was picked, so nothing here asks for access to
            // the photo library or to files.
            Menu {
                Button {
                    showsPhotoLibrary = true
                } label: {
                    Label("conversation.attach.photos", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachPhotos.identifier)

                if CameraPicker.isAvailable {
                    Button {
                        showsCamera = true
                    } label: {
                        Label("conversation.attach.camera", systemImage: "camera")
                    }
                    .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachCamera.identifier)
                }

                Button {
                    showsFileImporter = true
                } label: {
                    Label("conversation.attach.file", systemImage: "doc")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationAttachFile.identifier)
            } label: {
                Image(systemName: "paperclip")
                    .imageScale(.large)
                    .frame(minWidth: 36, minHeight: 36)
            }
            .disabled(!model.canAddImage)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationAttach.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationAttach.localizedLabel)
            .photosPicker(
                isPresented: $showsPhotoLibrary,
                selection: $pickedItems,
                maxSelectionCount: max(
                    1,
                    ConversationModel.maxImagesPerMessage - model.draftImages.count
                ),
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { photo in
                    showsCamera = false
                    if let photo {
                        model.addImage(photo)
                    }
                }
                .ignoresSafeArea()
            }
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                addFiles(result)
            }
        }
    }

    /// Takes what the file picker returned. A picture goes the way a picked photo does, so the
    /// agent is shown it; anything else goes as the file it is.
    private func addFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, model.beginAttachmentPreparation() else { return }
        defer { model.finishAttachmentPreparation() }
        for url in urls {
            // A picked file is outside this app's own storage: access is asked for, used for
            // the one read, and given back.
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            guard let data = try? Data(contentsOf: url) else {
                model.addFile(Data(), named: url.lastPathComponent)
                continue
            }
            if GIFFrames.isGIF(data) || (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                && UIImage(data: data) != nil) {
                model.addImage(data)
            } else {
                model.addFile(data, named: url.lastPathComponent)
            }
        }
    }

    /// Takes the picker selection in order. Videos are imported from a file, not a Data transfer.
    private func addPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickedItems = []
        guard model.beginAttachmentPreparation() else { return }
        pickerTask = Task {
            defer { model.finishAttachmentPreparation() }
            for item in items {
                guard !Task.isCancelled else { return }
                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    let video = try? await item.loadTransferable(type: LibraryVideo.self)
                    guard !Task.isCancelled else { return }
                    switch video {
                    case .ready(let data)?: model.addFile(data, named: "video.mp4")
                    case .tooLarge?: model.reportAttachmentTooLarge()
                    case nil: model.addFile(Data(), named: "video.mp4")
                    }
                } else {
                    let data = (try? await item.loadTransferable(type: Data.self)) ?? Data()
                    guard !Task.isCancelled else { return }
                    model.addImage(data)
                }
            }
        }
    }

    private func composerField(draft: Binding<String>) -> some View {
        TextField("conversation.composer.prompt", text: draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...8)
            .focused($composerFocused)
            .accessibilityIdentifier(AccessibilityIdentifier.conversationComposer.identifier)
            .accessibilityLabel(AccessibilityIdentifier.conversationComposer.localizedLabel)
    }

    private func sendButton(draft: Binding<String>) -> some View {
        Button {
            guard canSend(draft.wrappedValue) else { return }
            // Captured before anything else touches the field, and restored only if it was
            // already focused. A burst of messages should not cost a tap on the field between
            // each one — but sending from a dismissed keyboard must not re-open it, which is
            // what an unconditional set would do to someone who had just tapped outside.
            let wasFocused = composerFocused
            let agentName = model.agent.agentName
            scrollRequest += 1
            let outgoing = appEnvironment.takeDraft(for: agentName)
            if wasFocused {
                composerFocused = true
            }
            Task {
                let sent = await model.send(outgoing.text, transcribed: outgoing.transcribed)
                // If nothing was sent, keep the draft unless another was typed meanwhile.
                if sent == nil {
                    appEnvironment.restoreDraft(outgoing, for: agentName)
                }
            }
        } label: {
            Image(systemName: "arrow.up")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(canSend(draft.wrappedValue) ? Color.accentColor : Color.secondary, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend(draft.wrappedValue))
        .accessibilityIdentifier(AccessibilityIdentifier.conversationSend.identifier)
        .accessibilityLabel(AccessibilityIdentifier.conversationSend.localizedLabel)
        .accessibilityHint(Text("conversation.send.hint"))
    }

    /// Words, or at least one image, within the size limit, and no preparation or upload already under way.
    private func canSend(_ text: String) -> Bool {
        let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasWords || !model.draftImages.isEmpty else { return false }
        return model.isWithinInboundLimit(text) && !model.isPreparingAttachments && !model.isUploading
    }

    private func stopFailureKey(_ failure: ConversationModel.StopFailure) -> LocalizedStringKey {
        switch failure {
        case .agentUnavailable: return "conversation.send.failure.agentUnavailable"
        case .notSent: return "conversation.stop.failure.notSent"
        }
    }

    private func attachmentFailureKey(
        _ failure: ConversationModel.AttachmentFailure
    ) -> LocalizedStringKey {
        switch failure {
        case .unreadable: return "conversation.attachment.failure.unreadable"
        case .tooMany: return "conversation.attachment.failure.tooMany"
        case .unsupportedServer: return "conversation.attachment.failure.unsupported"
        case .refused: return "conversation.attachment.failure.refused"
        case .notSent: return "conversation.attachment.failure.notSent"
        case .fileTooLarge: return "conversation.attachment.failure.fileTooLarge"
        case .filesUnsupported: return "conversation.attachment.failure.filesUnsupported"
        }
    }

    private func failureKey(_ failure: ConversationModel.SendFailure) -> LocalizedStringKey {
        switch failure {
        case .tooLarge: return "conversation.send.failure.tooLarge"
        case .idempotencyConflict: return "conversation.send.failure.idempotencyConflict"
        case .agentUnavailable: return "conversation.send.failure.agentUnavailable"
        case .replyTargetGone: return "conversation.send.failure.replyTargetGone"
        case .notKnownToHaveHappened: return "conversation.send.failure.notKnown"
        }
    }
}
