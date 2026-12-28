import Foundation
import Observation

/// Sending something from another app to an agent: who to, what, and what happened.
///
/// The share sheet's whole behaviour, with nothing of the sheet in it, so it is tested in the
/// app's own test suite. It runs in the extension's process, where there is no thread on screen
/// and no stream to listen to: it sends, says that it sent, and the reply arrives in the app.
@MainActor
@Observable
final class ShareModel {

    enum Agents: Equatable, Sendable {
        case loading
        /// Read. May be empty: no agent has chat turned on.
        case loaded([ChatAgent])
        case failed(QuickActions.Failure)
    }

    enum Sending: Equatable, Sendable {
        case idle
        case sending
        /// Accepted by the server. The sheet closes.
        case sent(agentName: String)
        case failed(QuickActions.Failure)
    }

    /// A shared video as it goes up, and a small picture of it for the sheet.
    struct Video: Equatable, Sendable {
        let data: Data
        let preview: Data?
    }

    /// The most a message may carry, images and videos together. The server refuses a fifth.
    nonisolated static let maxImages = 4

    private static let lastAgentKey = "share.lastAgentName"

    private let preferences: UserDefaults?
    private let actions: QuickActions
    private let prepareImage: (Data) -> Data?
    private let prepareVideo: (URL) async throws -> Data
    private let suggestedAgentName: String?
    private let suggestions: MessageSuggestions?
    private var loadedSignIn: DeviceCredential?
    private var chosenAgentName: String?
    private var isLoadingActivity = false
    private(set) var avatars: AvatarStore?

    private(set) var agents: Agents = .loading
    private(set) var sending: Sending = .idle

    /// Explicit choice, then the system suggestion, then the remembered recipient or first row.
    var selectedAgentName: String? {
        get { selectedAgent?.agentName }
        set { chosenAgentName = newValue }
    }

    /// What will be sent: the shared text and address to begin with, then whatever is typed.
    var text: String

    /// The shared images, ready to go up. GIFs stay in their original format.
    private(set) var images: [Data] = []

    /// The shared videos, made into MP4s small enough for the server.
    private(set) var videos: [Video] = []

    /// While what was shared is still being read. A video takes a while, and a message sent before
    /// it is ready would go without it.
    var isPreparing = false

    /// What was shared and could not be read, or was more than a message carries.
    private(set) var skippedCount = 0
    private(set) var skippedOversizedGIF = false
    private(set) var skippedOversizedVideo = false

    init(
        actions: QuickActions,
        text: String = "",
        preferences: UserDefaults? = nil,
        suggestedAgentName: String? = nil,
        suggestions: MessageSuggestions? = nil,
        prepareImage: @escaping (Data) -> Data? = { ImagePreparation.jpeg(from: $0) },
        prepareVideo: @escaping (URL) async throws -> Data = { try await VideoPreparation.prepare($0) }
    ) {
        self.actions = actions
        self.text = text
        self.preferences = preferences
        self.suggestedAgentName = suggestedAgentName
        self.suggestions = suggestions
        self.prepareImage = prepareImage
        self.prepareVideo = prepareVideo
    }

    var listedAgents: [ChatAgent] {
        if case .loaded(let agents) = agents { return agents }
        return []
    }

    func listedAgents(matching query: String) -> [ChatAgent] {
        listedAgents.filter { ListSearch.matches(fields: [$0.displayName, $0.agentName], query: query) }
    }

    var selectedAgent: ChatAgent? {
        let remembered = preferences?.string(forKey: Self.lastAgentKey)
        for name in [chosenAgentName, suggestedAgentName, remembered].compactMap({ $0 }) {
            if let agent = listedAgents.first(where: { $0.agentName == name }) { return agent }
        }
        return isLoadingActivity ? nil : listedAgents.first
    }

    /// Something to send, someone to send it to, and no send already under way.
    var canSend: Bool {
        guard selectedAgent != nil, sending != .sending, !isPreparing else { return false }
        if case .sent = sending { return false }
        let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasWords || !images.isEmpty || !videos.isEmpty
    }

    var isFull: Bool { images.count + videos.count >= Self.maxImages }

    /// Reads who can be chatted with.
    func loadAgents() async {
        guard !isLoadingActivity else { return }
        isLoadingActivity = true
        defer { isLoadingActivity = false }
        agents = .loading
        do {
            let activity = try await actions.shareRecipients { listed, credential in
                avatars?.evict()
                avatars = actions.shareAvatars(for: credential)
                loadedSignIn = credential
                agents = .loaded(listed)
            }
            guard let activity, let loadedSignIn, actions.isCurrent(loadedSignIn) else { return }
            var dates: [String: Date] = [:]
            for thread in activity where !thread.isRoom && thread.externalRef == ChatThread.externalRef {
                guard let date = thread.lastActivityAt else { continue }
                dates[thread.agent] = max(dates[thread.agent] ?? .distantPast, date)
            }
            agents = .loaded(listedAgents.sorted { left, right in
                switch (dates[left.agentName], dates[right.agentName]) {
                case (let first?, let second?) where first != second: return first > second
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    let alphabet = left.displayName.localizedCaseInsensitiveCompare(right.displayName)
                    return alphabet == .orderedSame ? left.agentName < right.agentName : alphabet == .orderedAscending
                }
            })
        } catch let failure as QuickActions.Failure {
            agents = .failed(failure)
        } catch {
            agents = .failed(.unreachable)
        }
    }

    /// Adds what was shared, as text: one piece to a paragraph, in the order given.
    func add(texts: [String]) {
        let pieces = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !pieces.isEmpty else { return }
        let existing = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ([existing] + pieces).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Adds one shared image, converted to what the server takes. One that cannot be read, or
    /// that is one too many, is counted and said rather than dropped silently.
    func add(image data: Data) {
        let gif = ImagePreparation.isGIF(data)
        if gif, data.count > ImagePreparation.maxBytes {
            skippedOversizedGIF = true
            return
        }
        guard !isFull, let prepared = gif ? data : prepareImage(data) else {
            skippedCount += 1
            return
        }
        images.append(prepared)
    }

    /// Adds one shared video from a file, which is only read here. `nil` stands for one that could
    /// not be read: it is counted and said, like an image.
    func add(video file: URL?) async {
        guard !isFull, let file else {
            skippedCount += 1
            return
        }
        do {
            let data = try await prepareVideo(file)
            let preview = await VideoPreparation.preview(of: file)
            videos.append(Video(data: data, preview: preview))
        } catch VideoPreparation.Failure.tooLarge {
            skippedOversizedVideo = true
        } catch {
            skippedCount += 1
        }
    }

    /// Sends once. A send that did not complete is not tried again under new identifiers: the
    /// person decides, with the failure in front of them.
    func send() async {
        guard canSend, let agent = selectedAgent, let loadedSignIn else { return }
        chosenAgentName = agent.agentName
        sending = .sending
        do {
            try await actions.send(
                text, images: images, videos: videos.map(\.data),
                toAgentNamed: agent.agentName, expectedSignIn: loadedSignIn
            )
            if actions.isCurrent(loadedSignIn) {
                preferences?.set(agent.agentName, forKey: Self.lastAgentKey)
                let avatar = avatars?.data(for: AvatarLocator(id: agent.id, kind: "agent", version: agent.avatarVersion))
                let donation = suggestions?.donate(to: agent, avatar: avatar) { [actions] in
                    actions.isCurrent(loadedSignIn)
                }
                await donation?.value
            }
            sending = .sent(agentName: agent.displayName)
        } catch let failure as QuickActions.Failure {
            sending = .failed(failure)
        } catch {
            sending = .failed(.unreachable)
        }
    }
}

extension QuickActions {
    @MainActor
    fileprivate func shareAvatars(for credential: DeviceCredential) -> AvatarStore? {
        guard let origin = credential.originURL, let connection = credential.connection else { return nil }
        // AvatarStore's token holder may discard a revoked credential. In the extension that
        // must discard only this snapshot, leaving the app's shared Keychain untouched.
        let tokens = AccessTokenHolder(credentialStore: InMemoryCredentialStore(credential: credential)) { stored in
            guard isCurrent(stored) else { throw Failure.signedOut }
            return try await controlAPI.mintToken(connection, deviceId: stored.deviceId, deviceSecret: stored.deviceSecret)
        }
        let session = ControlTransport.makeSession()
        return AvatarStore(origin: origin, tokens: tokens, serviceToken: credential.serviceToken) { request in
            guard isCurrent(credential) else { throw Failure.signedOut }
            let response = try await session.data(for: request)
            guard isCurrent(credential) else { throw Failure.signedOut }
            return response
        }
    }
}

extension QuickActions.Failure {

    /// The catalog key that says this failure in words. One wording for a shortcut, the widget
    /// and the share sheet alike.
    var messageKey: String {
        switch self {
        case .signedOut: return "shortcut.failure.signedOut"
        case .unreachable: return "shortcut.failure.unreachable"
        case .agentUnavailable: return "shortcut.failure.agentUnavailable"
        case .tooLong: return "shortcut.failure.tooLong"
        case .imagesUnsupported: return "shortcut.failure.imagesUnsupported"
        case .gifTooLarge: return "conversation.attachment.failure.fileTooLarge"
        case .refused: return "shortcut.failure.refused"
        }
    }

    var localizedMessage: String {
        String(localized: String.LocalizationValue(messageKey), bundle: .main)
    }
}
