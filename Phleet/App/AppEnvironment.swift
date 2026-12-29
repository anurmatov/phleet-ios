import Foundation
import Observation

/// The composition root.
///
/// It holds the one credential this phone signs in with and builds everything that uses it: the
/// Fleet and Runs models over the orchestrator's routes, notifications, and Chat over the chat
/// service's. All of them reach the server through one address, with one access token, minted
/// from that credential when it is needed. It is still the **only** reader of
/// `ServerProfileResolution.overrideAllowedForCurrentBuild`, which is what keeps the single
/// compile-time branch out of the resolution logic itself.
@MainActor
@Observable
final class AppEnvironment {

    /// Why the phone is signed out, when there is more to say than "not set up yet".
    enum SignedOutNotice: Equatable, Sendable {
        /// The orchestrator refused this phone's credential: it was revoked from the dashboard.
        case revoked
        /// The stored sign-in could not be read, or could not be removed. Nothing on this path
        /// deletes it: a read that failed because the phone is locked must not destroy it.
        case credentialUnavailable
        /// Signed out on this phone, but the server could not be told. The phone stays on the
        /// dashboard's device list until it is revoked there.
        case serverNotTold
    }

    /// The server this launch resolved to, or `nil` when signed out.
    private(set) var serverProfile: FleetServerProfile?

    /// The sign-in, or `nil` when this phone is not signed in.
    private(set) var credential: DeviceCredential?

    private(set) var signedOutNotice: SignedOutNotice?

    /// Signing out is under way: the server is being told before the credential goes.
    private(set) var isSigningOut = false

    var isOwner: Bool { credential?.sessionRole == .owner }
    private(set) var resolvingRole = false
    var isSignedIn: Bool { credential != nil }

    // MARK: - What the sign-in builds

    /// Agents, runs in progress, gates. Only built for owners.
    private(set) var controlPlane: ControlPlaneModel?

    /// Closed runs, run history, cancelling and starting. Built and torn down with `controlPlane`.
    private(set) var runs: RunsModel?

    /// Profile, previews and notifications are available to both roles.
    private(set) var avatars: AvatarStore?
    private(set) var linkPreviews: LinkPreviewCache?
    private(set) var pushNotifications: PushNotificationsModel?

    /// Who can be chatted with, and a thread with each.
    private(set) var chat: ChatModel?

    /// The fleet's schedules. Built and torn down with `controlPlane`.
    private(set) var schedules: SchedulesModel?

    /// Looking things up in the fleet's memory. Built and torn down with `controlPlane`.
    private(set) var memory: MemoryModel?

    /// The optional second look before a decision or a disruptive action. A setting of this
    /// phone's, so it outlives a sign-in.
    let ownerConfirmation: OwnerConfirmation

    /// Where a tapped notification asked to land. The root view takes it and clears it.
    var requestedDestination: PushDestination?

    /// What the person has typed to each agent and not yet sent, by agent name.
    ///
    /// Held here, above everything sign-out tears down, so signing out cannot silently discard a
    /// message someone typed — and one per agent, so a message typed to one agent is never sitting
    /// in another agent's composer.
    private var drafts: [String: ChatDraft] = [:]

    // MARK: - Dependencies

    let credentialStore: CredentialStore
    let legacyCredentialStore: LegacyCredentialStore
    let controlAPI: ControlAPIClient
    let controlStream: ControlLiveStream
    let controlLogStream: AgentLogStream
    let pushSystem: PushSystem
    let dictation: DictationSettings
    let preferences: PreferenceStore
    /// Nudges the widget when what it shows is known to have changed.
    let glance: GlanceRefresher
    let widgetPreferences: WidgetPreferences

    /// Set only under the scripted backend, where it stands in for the camera. `nil` in a real
    /// launch, where the scan button opens the scanner.
    let scriptedSetupCode: String?

    /// Chat doubles, when a test or the scripted backend supplies them. Otherwise the real ones
    /// are built at sign-in, for the address and service token the credential names.
    private let scriptedActivity: Bool
    private let messageSuggestions: MessageSuggestions?
    private let injectedChatAPI: FleetAPIClient?
    private let injectedChatStream: ConversationStream?

    private var sessionGeneration = UUID()
    private var activeTokens: AccessTokenHolder?
    private var signedInAPI: SignedInControlAPI?
    private var signedInLogStream: AgentLogStream?

    /// What an earlier build's Fleet connection said about notifications, kept for this launch
    /// so the first sign-in to the same address carries it over. See `LegacyCredentialStore`.
    private var legacyWish: LegacyNotificationWish?

    init(
        credentialStore: CredentialStore? = nil,
        legacyCredentialStore: LegacyCredentialStore? = nil,
        api: FleetAPIClient? = nil,
        stream: ConversationStream? = nil,
        controlAPI: ControlAPIClient? = nil,
        controlStream: ControlLiveStream? = nil,
        controlLogStream: AgentLogStream? = nil,
        pushSystem: PushSystem? = nil,
        preferences: PreferenceStore? = nil,
        ownerCheck: OwnerCheck? = nil,
        glance: GlanceRefresher? = nil,
        messageSuggestions: MessageSuggestions? = nil,
        launchArguments: [String] = ProcessInfo.processInfo.arguments,
        launchEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        // A launch-argument-driven double, never a build-gated one: the single `#if DEBUG` in
        // this codebase stays where it is, and `make lint` fails on a second.
        let double = LaunchDouble.make(from: launchArguments)

        self.credentialStore = credentialStore ?? double?.credentialStore
            ?? SharedCredentialStore.keychain()
        self.legacyCredentialStore = legacyCredentialStore ?? double?.legacyCredentialStore
            ?? KeychainLegacyCredentialStore()
        self.scriptedActivity = double != nil && launchArguments.contains(LaunchArguments.scriptedActivity)
        self.messageSuggestions = messageSuggestions ?? (api == nil && double == nil ? MessageSuggestions.live() : nil)
        self.injectedChatAPI = api ?? double?.api
        self.injectedChatStream = stream ?? double?.stream

        self.scriptedSetupCode = double?.scannedSetupCode
        self.pushSystem = pushSystem ?? double?.pushSystem ?? SystemPushSystem.shared
        // The scripted backend has no fleet a widget could read, so it nudges nothing.
        self.glance = glance ?? (double == nil ? WidgetGlanceRefresher() : NoGlanceRefresher())
        let preferenceStore = preferences ?? double?.preferences ?? UserDefaultsPreferenceStore()
        self.preferences = preferenceStore
        self.dictation = DictationSettings(preferences: preferenceStore, scripted: double != nil)
        self.widgetPreferences = double == nil && preferences == nil ? .shared : .init(defaults: nil)
        self.ownerConfirmation = OwnerConfirmation(
            check: ownerCheck ?? double?.ownerCheck ?? SystemOwnerCheck(),
            preferences: preferenceStore
        )
        if let controlAPI = controlAPI ?? double?.controlAPI,
           let controlStream = controlStream ?? double?.controlStream,
           let controlLogStream = controlLogStream ?? double?.controlLogStream {
            self.controlAPI = controlAPI
            self.controlStream = controlStream
            self.controlLogStream = controlLogStream
        } else {
            // One session for the three, so a request and the sockets share the same rules: no
            // redirects followed, no cookies kept, nothing cached.
            let session = ControlTransport.makeSession()
            self.controlAPI = controlAPI ?? URLSessionControlAPIClient(session: session)
            self.controlStream = controlStream ?? URLSessionControlLiveStream(session: session)
            self.controlLogStream = controlLogStream ?? URLSessionAgentLogStream(session: session)
        }

        self.serverProfile = ServerProfileResolution.resolve(
            store: CredentialBackedServerProfileStore(credentialStore: self.credentialStore),
            launchEnvironment: launchEnvironment,
            overrideAllowed: ServerProfileResolution.overrideAllowedForCurrentBuild
        )

        // Set before anything is restored: restoring a sign-in with notifications on asks Apple
        // for the token again, and the answer has to have somewhere to go.
        self.pushSystem.onDeviceToken = { [weak self] token in
            Task { await self?.pushNotifications?.handleDeviceToken(token) }
        }
        self.pushSystem.onRegistrationFailed = { [weak self] in
            self?.pushNotifications?.handleRegistrationFailed()
        }
        self.pushSystem.onOpened = { [weak self] destination in
            guard let self, self.resolvingRole || !self.isSignedIn || self.allows(destination) else { return }
            self.requestedDestination = destination
        }

        restore()
    }

    // MARK: - Signing in

    private func restore() {
        // First, whatever an earlier build left behind: its operator token must not outlive it.
        legacyWish = legacyCredentialStore.takeNotificationWish()

        let stored: DeviceCredential?
        do {
            stored = try credentialStore.load()
        } catch {
            signedOutNotice = .credentialUnavailable
            return
        }
        if let stored {
            adopt(stored, tokens: makeTokenHolder(credentialStore))
        }
    }

    func makeSetupModel(deviceName: String?) -> SetupModel {
        SetupModel(
            api: controlAPI,
            credentialStore: credentialStore,
            deviceName: deviceName,
            makeTokenHolder: { [weak self] store in
                guard let self else {
                    // Unreachable in practice — the environment outlives every screen — but a
                    // holder that cannot mint is a truthful answer, and better than a crash.
                    return AccessTokenHolder(credentialStore: store) { _ in
                        throw ControlAPIError.transport("no environment")
                    }
                }
                return self.makeTokenHolder(store)
            }
        )
    }

    /// Adopts a sign-in that setup has already stored.
    func finishSetup(_ outcome: SetupOutcome) {
        // A cancelled setup may finish its mint after another setup has already been adopted.
        // Never let that old completion replace the newer sign-in or revive retired tokens.
        guard let stored = try? credentialStore.load(),
              stored.isSameSignIn(as: outcome.credential),
              let connection = outcome.credential.connection,
              (try? outcome.tokens.validateSession(for: connection)) != nil else {
            if activeTokens !== outcome.tokens { outcome.tokens.invalidateSession() }
            if credential == nil { signedOutNotice = .credentialUnavailable }
            return
        }
        var credential = outcome.credential
        if credential.pushDeviceId == nil,
           let wish = legacyWish,
           Self.sameOrigin(wish.origin, credential.origin) {
            // Notifications were on for this server under the earlier build, and the
            // orchestrator knows this phone by that identifier. Keeping it means turning them
            // back on replaces that row instead of adding a second one beside it.
            credential = credential.withPushDeviceId(wish.pushDeviceId)
            try? credentialStore.save(credential)
        }
        legacyWish = nil
        signedOutNotice = nil
        adopt(credential, tokens: outcome.tokens)
    }

    private func adopt(_ credential: DeviceCredential, tokens: AccessTokenHolder) {
        guard let connection = credential.connection, let origin = credential.originURL else {
            signedOutNotice = .credentialUnavailable
            return
        }
        stopOperatorModels()
        if let previous = self.credential, !previous.isSameSignIn(as: credential) {
            requestedDestination = nil
            messageSuggestions?.clear()
        }

        if activeTokens !== tokens { activeTokens?.invalidateSession() }
        let generation = UUID()
        sessionGeneration = generation
        activeTokens = tokens
        avatars?.evict()
        let avatarSession = ControlTransport.makeSession()
        let scriptedAvatars = scriptedSetupCode != nil
        avatars = AvatarStore(origin: origin, tokens: tokens, serviceToken: credential.serviceToken) { request in
            if scriptedAvatars { return try ScriptedAvatarTransport.send(request) }
            return try await avatarSession.data(for: request)
        }
        isSigningOut = false
        tokens.onDeviceRevoked = { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.handleDeviceRevoked()
        }
        self.credential = credential
        resolvingRole = credential.sessionRole == nil
        avatars?.onSessionRole = { [weak self] role in
            guard let self, self.sessionGeneration == generation else { return }
            self.applyRole(role)
        }
        serverProfile = try? FleetServerProfile(
            displayName: ServerDisplayName.derive(fromOrigin: credential.origin),
            urlString: credential.origin
        )

        let api = SignedInControlAPI(base: controlAPI, tokens: tokens)
        signedInAPI = api

        let chatAPI: FleetAPIClient
        let chatStream: ConversationStream
        if let injectedChatAPI, let injectedChatStream {
            chatAPI = injectedChatAPI
            chatStream = injectedChatStream
        } else {
            // The chat service is behind the same address and the same proxy, on a session with
            // the same rules and a longer wait between a socket's frames.
            let session = ControlTransport.makeSession(
                requestTimeout: ControlTransport.chatRequestTimeoutSeconds
            )
            chatAPI = injectedChatAPI
                ?? URLSessionFleetAPIClient(session: session, serviceToken: credential.serviceToken)
            chatStream = injectedChatStream
                ?? URLSessionConversationStream(
                    session: session,
                    serviceToken: credential.serviceToken
                )
        }
        linkPreviews?.evict()
        linkPreviews = LinkPreviewCache { url in
            guard let token = try? await tokens.accessToken(), !Task.isCancelled else { return nil }
            return await chatAPI.linkPreview(origin: origin, accessToken: token, url: url)
        }
        let clientInstanceId = credential.clientInstanceId
        widgetPreferences.saveSeenPositions(
            preferences.integers(forKey: PreferenceKey.seenThreadPositions), for: clientInstanceId
        )
        chat = ChatModel(
            api: api,
            connection: connection,
            chatAPI: chatAPI,
            tokens: tokens,
            preferences: preferences,
            onSeenPositionsChanged: { [weak self] positions in
                guard let self, self.sessionGeneration == generation else { return }
                self.widgetPreferences.saveSeenPositions(positions, for: clientInstanceId)
                if self.isOwner { self.glance.refreshFleet() }
            },
            makeRoom: { room, limits in
                ConversationModel(
                    api: chatAPI, stream: chatStream, tokens: tokens, origin: origin,
                    agent: ChatAgent(agentName: room.seenKey, displayName: room.title ?? ""),
                    clientInstanceId: clientInstanceId, limits: limits, room: room
                )
            }
        ) { [weak self] agent, limits in
            ConversationModel(
                api: chatAPI,
                stream: chatStream,
                tokens: tokens,
                origin: origin,
                agent: agent,
                clientInstanceId: clientInstanceId,
                limits: limits,
                onMessageSent: { [weak self] recipient in
                    guard let self, self.sessionGeneration == generation else { return }
                    let version = recipient.avatarVersion ?? self.controlPlane?.agent(named: recipient.agentName)?.avatarVersion
                    let avatar = self.avatars?.data(for: AvatarLocator(id: recipient.id, kind: "agent", version: version))
                    self.messageSuggestions?.donate(to: recipient, avatar: avatar) { [weak self] in
                        guard let self, self.sessionGeneration == generation else { return false }
                        return (try? self.credentialStore.load())?.isSameSignIn(as: credential) == true
                    }
                }
            )
        }

        let push = PushNotificationsModel(
            api: api,
            system: pushSystem,
            connection: connection,
            deviceId: credential.pushDeviceId,
            persist: { [weak self] deviceId in
                guard let self, self.sessionGeneration == generation else { return }
                self.persistPushDeviceId(deviceId)
            }
        )
        pushNotifications = push
        push.resume()
        configureOperatorAccess()
    }

    func refreshSession() async {
        guard let avatars else { return }
        _ = try? await avatars.profile()
        // A failed first read still leaves Chat and sign-out available.
        if self.avatars === avatars, !Task.isCancelled { resolvingRole = false }
    }

    private func applyRole(_ role: SessionRole) {
        guard var current = credential, current.sessionRole != role else { return }
        current.sessionRole = role
        credential = current
        if (try? credentialStore.load())?.isSameSignIn(as: current) == true {
            try? credentialStore.save(current)
        }
        resolvingRole = false
        configureOperatorAccess()
    }

    func allows(_ destination: PushDestination) -> Bool {
        switch destination {
        case .chat, .thread, .room: return true
        case .fleet, .runs, .gate, .run, .agent: return isOwner
        }
    }

    private func configureOperatorAccess() {
        chat?.isOwner = isOwner
        guard isOwner, let api = signedInAPI, let tokens = activeTokens,
              let connection = credential?.connection else {
            stopOperatorModels()
            return
        }
        controlPlane = ControlPlaneModel(
            api: api,
            stream: SignedInControlLiveStream(base: controlStream, tokens: tokens),
            connection: connection
        )
        runs = RunsModel(api: api, connection: connection)
        schedules = SchedulesModel(api: api, connection: connection)
        memory = MemoryModel(api: api, connection: connection)
        signedInLogStream = SignedInAgentLogStream(base: controlLogStream, tokens: tokens)

        glance.refresh()
    }

    private func stopOperatorModels() {
        if controlPlane != nil { pushSystem.setBadgeCount(0) }
        controlPlane?.stop()
        controlPlane = nil
        runs = nil
        schedules = nil
        memory = nil
        signedInLogStream = nil
    }

    private func makeTokenHolder(_ store: CredentialStore) -> AccessTokenHolder {
        let api = controlAPI
        return AccessTokenHolder(credentialStore: store) { credential in
            guard let connection = credential.connection else {
                throw ControlAPIError.transport("malformed stored origin")
            }
            return try await api.mintToken(
                connection,
                deviceId: credential.deviceId,
                deviceSecret: credential.deviceSecret
            )
        }
    }

    // MARK: - Signing out

    /// The orchestrator refused this phone's credential, and the token holder has **already**
    /// attempted to delete only its own credential: that is the one place allowed to on this path.
    ///
    /// Notifications are stopped on the phone. The orchestrator cannot be told any more, but
    /// Apple tells it the token is gone the next time it sends, and it drops the row then.
    private func handleDeviceRevoked() {
        if pushNotifications?.isWanted == true {
            pushSystem.unregisterForRemoteNotifications()
        }
        tearDown()
        signedOutNotice = .revoked
        // The credential is already gone: the widget's next read finds none and says so.
        glance.refresh()
    }

    /// Signs this phone out of the server and deletes its credential.
    ///
    /// The server is told first, while there is still a credential to tell it with: forget this
    /// phone for notifications, then revoke it. The credential is deleted whatever the answers
    /// were — the person asked to be signed out of this phone — and a server that could not be
    /// told is said so, because the phone then stays on the dashboard's device list until it is
    /// revoked there.
    func signOut() async {
        guard !isSigningOut, let credential, let api = signedInAPI else { return }
        let generation = sessionGeneration
        isSigningOut = true
        defer { if sessionGeneration == generation { isSigningOut = false } }

        if let push = pushNotifications {
            await push.forget()
        }

        guard sessionGeneration == generation else { return }
        var serverTold = false
        if let connection = credential.connection {
            do {
                try await api.revokeDevice(connection, deviceId: credential.deviceId)
                serverTold = true
            } catch ControlAPIError.unauthorized {
                // The orchestrator already refuses this phone: there is nothing left to revoke.
                serverTold = true
            } catch ControlAPIError.refused(let status, _) where status == 404 {
                serverTold = true
            } catch {
                serverTold = false
            }
        }

        guard sessionGeneration == generation else { return }
        let cleanup = tearDown()
        do {
            if let stored = try credentialStore.load(), stored.isSameSignIn(as: credential) {
                try credentialStore.delete()
            }
            signedOutNotice = serverTold ? nil : .serverNotTold
        } catch {
            signedOutNotice = .credentialUnavailable
        }
        // After the credential is gone, not before: a widget redrawn while it was still there
        // would go on showing a fleet this phone has just signed out of.
        glance.refresh()
        await cleanup?.value
    }

    @discardableResult
    private func tearDown() -> Task<Void, Never>? {
        sessionGeneration = UUID()
        activeTokens?.invalidateSession()
        activeTokens = nil
        avatars?.evict()
        avatars = nil
        linkPreviews?.evict()
        linkPreviews = nil
        isSigningOut = false
        stopOperatorModels()
        resolvingRole = false
        requestedDestination = nil
        chat = nil
        // Nothing is waiting for someone who is signed out, and how far a thread was read
        // belongs to the sign-in that read it.
        pushSystem.setBadgeCount(0)
        preferences.remove(forKey: PreferenceKey.seenThreadPositions)
        if let clientInstanceId = credential?.clientInstanceId {
            widgetPreferences.saveSeenPositions([:], for: clientInstanceId)
        }
        pushNotifications = nil
        signedInAPI = nil
        credential = nil
        serverProfile = nil
        return messageSuggestions?.clear()
    }

    // MARK: - Drafts

    struct ChatDraft {
        var text = ""
        var transcribed = false
    }

    func draft(for agentName: String) -> String {
        drafts[agentName]?.text ?? ""
    }

    func setDraft(_ text: String, for agentName: String) {
        drafts[agentName] = text.isEmpty ? nil
            : ChatDraft(text: text, transcribed: drafts[agentName]?.transcribed ?? false)
    }

    func appendDictation(_ words: String, for agentName: String) {
        let current = draft(for: agentName)
        let separator = current.isEmpty || current.last?.isWhitespace == true ? "" : " "
        drafts[agentName] = ChatDraft(text: current + separator + words, transcribed: true)
    }

    func takeDraft(for agentName: String) -> ChatDraft {
        drafts.removeValue(forKey: agentName) ?? ChatDraft()
    }

    func restoreDraft(_ draft: ChatDraft, for agentName: String) {
        if drafts[agentName] == nil, !draft.text.isEmpty { drafts[agentName] = draft }
    }

    // MARK: - Notifications

    /// Records, with the credential, whether notifications are wanted.
    ///
    /// The models are not rebuilt: this changes nothing about how the server is reached. A failed
    /// write is not surfaced. The worst outcome is that the wish is forgotten on the next launch
    /// and has to be stated again, which the notifications control then shows.
    private func persistPushDeviceId(_ deviceId: String?) {
        guard let current = credential else { return }
        let updated = current.withPushDeviceId(deviceId)
        credential = updated
        try? credentialStore.save(updated)
    }

    // MARK: - Logs

    func makeActivityClient() -> ActivityReading? {
        guard isOwner, let connection = credential?.connection, let tokens = activeTokens else { return nil }
        if scriptedActivity { return ScriptedActivityReader() }
        return ActivityClient(tokens: tokens, connection: connection, session: ControlTransport.makeSession(),
                              onSessionRole: avatars?.onSessionRole)
    }

    func makeAgentLogModel(agentName: String) -> AgentLogModel? {
        guard let connection = credential?.connection, let stream = signedInLogStream else {
            return nil
        }
        return AgentLogModel(stream: stream, connection: connection, agentName: agentName)
    }

    /// Two spellings of the same address: a trailing slash and the case of the scheme and host
    /// are not differences.
    static func sameOrigin(_ first: String, _ second: String) -> Bool {
        normalizedOrigin(first) == normalizedOrigin(second)
    }

    private static func normalizedOrigin(_ origin: String) -> String {
        var trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        return components.string ?? trimmed
    }
}
