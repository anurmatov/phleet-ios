import XCTest
@testable import Phleet

/// One sign-in in the composition root: what a launch restores, what setup adopts, and the three
/// ways it ends — revoked from the dashboard, signed out here, and a credential that cannot be
/// read.
@MainActor
final class SignInEnvironmentTests: XCTestCase {

    private final class UnreadableStore: CredentialStore {
        private(set) var deleteCount = 0
        func load() throws -> DeviceCredential? {
            throw CredentialStoreError.unavailable(status: -25308)
        }
        func save(_ credential: DeviceCredential) throws {}
        func delete() throws { deleteCount += 1 }
    }

    private func makeEnvironment(
        store: CredentialStore = InMemoryCredentialStore(),
        legacy: LegacyCredentialStore = InMemoryLegacyCredentialStore(),
        control: FakeControlAPI = FakeControlAPI(),
        push: FakePushSystem? = nil,
        chat: FakeFleetAPI = FakeFleetAPI()
    ) -> AppEnvironment {
        AppEnvironment(
            credentialStore: store,
            legacyCredentialStore: legacy,
            api: chat,
            stream: FakeConversationStream(),
            controlAPI: control,
            controlStream: FakeControlLiveStream(),
            controlLogStream: FakeAgentLogStream(),
            pushSystem: push ?? FakePushSystem(),
            launchArguments: [],
            launchEnvironment: [:]
        )
    }

    private func outcome(
        _ credential: DeviceCredential,
        store: InMemoryCredentialStore
    ) -> SetupOutcome {
        try? store.save(credential)
        return SetupOutcome(
            credential: credential,
            tokens: AccessTokenHolder(credentialStore: store, clock: TestClock()) { _ in
                MintTokenResponse(accessToken: "access-token-1", expiresInSeconds: 900)
            }
        )
    }

    // MARK: - Session role

    func testAuthenticatedSessionRoleDefaultsOnlyLegacyResponsesToOwner() throws {
        func role(_ json: String) throws -> SessionRole {
            try JSONDecoder().decode(AvatarSession.self, from: Data(json.utf8)).sessionRole
        }
        XCTAssertEqual(try role(#"{"signedIn":true,"role":"owner"}"#), .owner)
        XCTAssertEqual(try role(#"{"role":"member"}"#), .member)
        XCTAssertEqual(try role(#"{"role":"viewer"}"#), .member)
        XCTAssertEqual(try role(#"{"signedIn":false}"#), .member)
        XCTAssertEqual(try role(#"{"role":null}"#), .owner)
        XCTAssertEqual(try role(#"{"userId":"legacy"}"#), .owner)
    }

    func testFreshRoleUpdatesOperatorAccessAndSurvivesRelaunch() throws {
        var fresh = DeviceCredential.fixture
        fresh.sessionRole = nil
        let store = InMemoryCredentialStore(credential: fresh)
        let environment = makeEnvironment(store: store)
        XCTAssertTrue(environment.resolvingRole)
        XCTAssertNil(environment.controlPlane)
        let chat = try XCTUnwrap(environment.chat)
        let report = try XCTUnwrap(environment.avatars?.onSessionRole)
        report(.owner)
        XCTAssertFalse(environment.resolvingRole)
        XCTAssertNotNil(environment.controlPlane)
        XCTAssertNotNil(environment.runs)
        XCTAssertNotNil(environment.schedules)
        XCTAssertNotNil(environment.memory)
        report(.member)
        XCTAssertTrue(environment.chat === chat)
        XCTAssertFalse(chat.isOwner)
        XCTAssertNil(environment.controlPlane)
        XCTAssertNil(environment.runs)
        XCTAssertNil(environment.schedules)
        XCTAssertNil(environment.memory)
        XCTAssertNil(environment.makeActivityClient())
        let cached = try XCTUnwrap(store.load())
        XCTAssertEqual(cached.withPushDeviceId("push-1").sessionRole, .member)
        XCTAssertTrue(cached.isSameSignIn(as: fresh))
        let restored = makeEnvironment(store: store)
        XCTAssertFalse(restored.resolvingRole)
        XCTAssertNotNil(restored.chat)
        XCTAssertNotNil(restored.pushNotifications)
        XCTAssertNil(restored.controlPlane)
        XCTAssertNil(restored.runs)
        XCTAssertNil(restored.schedules)
        XCTAssertNil(restored.memory)
    }

    func testRoleDoesNotCrossAccountSwitchOrSignOut() async throws {
        let store = InMemoryCredentialStore(credential: .fixture)
        let environment = makeEnvironment(store: store)
        let oldReport = try XCTUnwrap(environment.avatars?.onSessionRole)
        let next = DeviceCredential(origin: "https://second.example.invalid", deviceId: "device-2",
                                    deviceSecret: "secret-2", clientInstanceId: "instance-2")
        environment.finishSetup(outcome(next, store: store))
        oldReport(.owner)
        XCTAssertNil(environment.credential?.sessionRole)
        XCTAssertNil(environment.controlPlane)
        let report = try XCTUnwrap(environment.avatars?.onSessionRole)
        report(.member)
        await environment.signOut()
        report(.owner)
        XCTAssertFalse(environment.isOwner)
        XCTAssertNil(environment.credential)
        XCTAssertNil(try store.load())
    }

    func testDeviceDictationChoiceIsAvailableToBothRoles() {
        let store = InMemoryCredentialStore(credential: .fixture)
        let app = AppEnvironment(
            credentialStore: store, preferences: InMemoryPreferenceStore(),
            launchArguments: [LaunchArguments.scriptedBackend], launchEnvironment: [:]
        )
        XCTAssertTrue(app.isOwner)
        XCTAssertTrue(app.dictation.local)
        app.dictation.local = false
        app.avatars?.onSessionRole?(.member)
        XCTAssertFalse(app.isOwner)
        XCTAssertFalse(app.dictation.local)
        app.dictation.local = true
        app.dictation.language = "uk"
        app.avatars?.onSessionRole?(.owner)
        XCTAssertEqual(app.dictation.language, "uk")
    }

    func testMemberReceivesOnlyChatDestinations() {
        var member = DeviceCredential.fixture
        member.sessionRole = .member
        let push = FakePushSystem()
        let environment = makeEnvironment(store: InMemoryCredentialStore(credential: member), push: push)
        let operators: [PushDestination] = [
            .fleet, .runs, .agent(name: "builder"),
            .run(.init(namespace: "test", workflowId: "build", runId: "1")),
            .gate(.init(namespace: "test", workflowId: "build", runId: "1", signal: "approve"))
        ]
        for destination in operators {
            push.onOpened?(destination)
            XCTAssertNil(environment.requestedDestination)
        }
        for destination in [PushDestination.chat, .thread(agentName: "builder"), .room(conversationId: "room")] {
            push.onOpened?(destination)
            XCTAssertEqual(environment.requestedDestination, destination)
        }
        environment.avatars?.onSessionRole?(.owner)
        for destination in operators {
            push.onOpened?(destination)
            XCTAssertEqual(environment.requestedDestination, destination)
        }
    }

    // MARK: - Launching

    func testAFreshInstallIsSignedOutWithNothingToSay() {
        let environment = makeEnvironment()

        XCTAssertFalse(environment.isSignedIn)
        XCTAssertNil(environment.controlPlane)
        XCTAssertNil(environment.runs)
        XCTAssertNil(environment.chat)
        XCTAssertNil(environment.pushNotifications)
        XCTAssertNil(environment.signedOutNotice)
    }

    func testAStoredSignInRestoresFleetRunsAndChatTogether() {
        let environment = makeEnvironment(store: InMemoryCredentialStore(credential: .fixture))

        XCTAssertTrue(environment.isSignedIn)
        XCTAssertEqual(environment.credential, .fixture)
        XCTAssertNotNil(environment.controlPlane)
        XCTAssertNotNil(environment.runs)
        XCTAssertNotNil(environment.chat)
        XCTAssertNotNil(environment.pushNotifications)
        XCTAssertEqual(environment.serverProfile?.displayName, "fleet.example.invalid")
    }

    func testAnUnreadableSignInIsReportedAndNeverDeleted() {
        // A read that fails while the phone is locked must not destroy a working sign-in.
        let store = UnreadableStore()
        let environment = makeEnvironment(store: store)

        XCTAssertEqual(environment.signedOutNotice, .credentialUnavailable)
        XCTAssertFalse(environment.isSignedIn)
        XCTAssertEqual(store.deleteCount, 0)
    }

    func testWhatAnEarlierBuildLeftBehindIsTakenOnceAtLaunch() {
        let legacy = InMemoryLegacyCredentialStore()
        _ = makeEnvironment(legacy: legacy)
        XCTAssertEqual(legacy.takeCount, 1)
    }

    // MARK: - Signing in

    func testFinishingSetupSignsEverythingIn() {
        let store = InMemoryCredentialStore()
        let environment = makeEnvironment(store: store)

        environment.finishSetup(outcome(.fixture, store: store))

        XCTAssertTrue(environment.isSignedIn)
        XCTAssertNotNil(environment.controlPlane)
        XCTAssertNotNil(environment.chat)
        XCTAssertNil(environment.signedOutNotice)
    }

    func testTheFleetIsReadSignedInWithTheOneToken() async throws {
        let control = FakeControlAPI()
        let environment = makeEnvironment(
            store: InMemoryCredentialStore(credential: .fixture),
            control: control
        )

        try await XCTUnwrap(environment.chat).load()

        XCTAssertEqual(control.count(of: .chatAgents), 1)
        XCTAssertEqual(control.connections.last?.accessToken, "access-token-1")
        XCTAssertEqual(
            control.connections.last?.serviceToken,
            DeviceCredential.fixture.serviceToken,
            "the proxy's service token, from the same credential"
        )
    }

    func testNotificationsThatWereOnUnderAnEarlierBuildCarryOverToTheSameServer() throws {
        let store = InMemoryCredentialStore()
        let environment = makeEnvironment(
            store: store,
            legacy: InMemoryLegacyCredentialStore(
                // The same address, written with a trailing slash and an upper-case host.
                wish: LegacyNotificationWish(
                    origin: "https://FLEET.example.invalid/",
                    pushDeviceId: "push-0001"
                )
            )
        )

        environment.finishSetup(outcome(.fixture, store: store))

        XCTAssertEqual(environment.credential?.pushDeviceId, "push-0001")
        XCTAssertEqual(try store.load()?.pushDeviceId, "push-0001")
        XCTAssertEqual(environment.pushNotifications?.deviceId, "push-0001")
    }

    func testNotificationsUnderAnEarlierBuildDoNotFollowThePhoneToAnotherServer() {
        let store = InMemoryCredentialStore()
        let environment = makeEnvironment(
            store: store,
            legacy: InMemoryLegacyCredentialStore(
                wish: LegacyNotificationWish(
                    origin: "https://another.example.invalid",
                    pushDeviceId: "push-0001"
                )
            )
        )

        environment.finishSetup(outcome(.fixture, store: store))

        XCTAssertNil(environment.credential?.pushDeviceId)
    }

    // MARK: - Revoked from the dashboard

    func testARevokedPhoneIsSignedOutAndToldWhy() async throws {
        let control = FakeControlAPI()
        control.mintResults = [.failure(ControlAPIError.unauthorized)]
        let push = FakePushSystem()
        let store = InMemoryCredentialStore(
            credential: DeviceCredential.fixture.withPushDeviceId("push-0001")
        )
        let environment = makeEnvironment(store: store, control: control, push: push)
        let unregisteredAtLaunch = push.unregisterCalls

        try await XCTUnwrap(environment.chat).load()

        XCTAssertFalse(environment.isSignedIn)
        XCTAssertEqual(environment.signedOutNotice, .revoked)
        XCTAssertNil(environment.controlPlane)
        XCTAssertNil(environment.chat)
        XCTAssertNil(try store.load(), "deleted by the one place allowed to on this path")
        XCTAssertEqual(
            push.unregisterCalls,
            unregisteredAtLaunch + 1,
            "the phone stops receiving; the orchestrator cannot be told any more"
        )
    }

    // MARK: - Restored history stays in its scope

    func testRestoredHistoryStaysWithItsAgentAndItsSignIn() async throws {
        let chat = FakeFleetAPI()
        chat.catchUpResults = [
            .success(CatchUpResponse(
                events: [
                    TestEvent.text("durable-1", seq: 1, text: "for the builder"),
                    TestEvent.final("durable-1", seq: 2, merged: ["durable-1"])
                ],
                nextAfterSeq: 2,
                hasMore: false,
                protocolVersion: ProtocolVersion.current
            )),
            .success(CatchUpResponse(
                events: [],
                nextAfterSeq: 0,
                hasMore: false,
                protocolVersion: ProtocolVersion.current
            ))
        ]
        let store = InMemoryCredentialStore(credential: .fixture)
        let environment = makeEnvironment(store: store, chat: chat)
        let builder = ChatAgent(agentName: "builder", displayName: "Builder")
        let reviewer = ChatAgent(agentName: "reviewer", displayName: "Reviewer")

        let builderThread = try XCTUnwrap(environment.chat).conversation(for: builder)
        _ = await builderThread.runOnce()
        XCTAssertEqual(builderThread.machine.orderedRecords.map(\.text), ["for the builder"])

        // Another agent is another conversation, opened under its own name and read on its own.
        let reviewerThread = try XCTUnwrap(environment.chat).conversation(for: reviewer)
        XCTAssertTrue(reviewerThread.machine.orderedRecords.isEmpty)
        _ = await reviewerThread.runOnce()
        XCTAssertTrue(reviewerThread.machine.orderedRecords.isEmpty, "no rows borrowed")
        XCTAssertTrue(chat.calls.contains(.openConversation(
            externalRef: "main",
            agent: "reviewer",
            clientInstanceId: DeviceCredential.fixture.clientInstanceId
        )))

        // A replaced sign-in starts from what its own reads return, never from the old rows.
        let second = DeviceCredential(
            origin: "https://second.example.invalid",
            deviceId: "second-device",
            deviceSecret: "second-secret",
            clientInstanceId: "second-instance"
        )
        environment.finishSetup(outcome(second, store: store))
        let replaced = try XCTUnwrap(environment.chat).conversation(for: builder)
        XCTAssertFalse(replaced === builderThread)
        XCTAssertTrue(replaced.machine.orderedRecords.isEmpty, "nothing carried across a sign-in")

        XCTAssertTrue(chat.submissions.isEmpty, "reading history sent nothing")
    }

    // MARK: - Signing out

    func testSigningOutRevokesThisPhoneAndDeletesItsSignIn() async throws {
        let control = FakeControlAPI()
        let store = InMemoryCredentialStore(credential: .fixture)
        let environment = makeEnvironment(store: store, control: control)

        await environment.signOut()

        XCTAssertEqual(control.count(of: .revokeDevice(deviceId: "device-1")), 1)
        // Revoking itself is the one device route a phone's own token may use.
        XCTAssertEqual(control.connections.last?.accessToken, "access-token-1")
        XCTAssertFalse(environment.isSignedIn)
        XCTAssertNil(try store.load())
        XCTAssertNil(environment.controlPlane)
        XCTAssertNil(environment.runs)
        XCTAssertNil(environment.chat)
        XCTAssertNil(environment.signedOutNotice)
        XCTAssertFalse(environment.isSigningOut)
    }

    func testSignOutEvictsLinkPreviews() async throws {
        let environment = makeEnvironment(store: InMemoryCredentialStore(credential: .fixture))
        let cache = try XCTUnwrap(environment.linkPreviews)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/story"))
        let stored = await cache.load(url)
        XCTAssertNotNil(stored)

        await environment.signOut()

        XCTAssertNil(environment.linkPreviews)
        let afterSignOut = await cache.load(url)
        XCTAssertNil(afterSignOut)
    }

    func testAServerThatCannotBeToldStillSignsThisPhoneOutAndSaysSo() async throws {
        let control = FakeControlAPI()
        control.revokeResult = .failure(ControlAPIError.transport("offline"))
        let store = InMemoryCredentialStore(credential: .fixture)
        let environment = makeEnvironment(store: store, control: control)

        await environment.signOut()

        XCTAssertFalse(environment.isSignedIn)
        XCTAssertNil(try store.load(), "the person asked to be signed out of this phone")
        XCTAssertEqual(
            environment.signedOutNotice,
            .serverNotTold,
            "the phone stays on the dashboard's device list until it is revoked there"
        )
    }

    func testADeviceTheServerNoLongerHasCountsAsTold() async {
        let control = FakeControlAPI()
        control.revokeResult = .failure(ControlAPIError.refused(status: 404, message: "device_not_found"))
        let environment = makeEnvironment(
            store: InMemoryCredentialStore(credential: .fixture),
            control: control
        )

        await environment.signOut()

        XCTAssertNil(environment.signedOutNotice)
    }

    func testSigningOutKeepsWhatWasTypedAndEachAgentKeepsItsOwnDraft() async {
        let environment = makeEnvironment(store: InMemoryCredentialStore(credential: .fixture))
        environment.setDraft("for the builder", for: "builder")
        environment.setDraft("for the reviewer", for: "reviewer")

        await environment.signOut()

        XCTAssertEqual(environment.draft(for: "builder"), "for the builder")
        XCTAssertEqual(environment.draft(for: "reviewer"), "for the reviewer")
        XCTAssertEqual(environment.draft(for: "planner"), "", "never another agent's draft")
    }

    func testDictationHintFollowsOnlyTheCurrentDraft() {
        let environment = makeEnvironment(store: InMemoryCredentialStore(credential: .fixture))
        environment.setDraft("typed", for: "agent1")
        environment.appendDictation("spoken", for: "agent1")
        XCTAssertEqual(environment.draft(for: "agent1"), "typed spoken")
        let outgoing = environment.takeDraft(for: "agent1")
        XCTAssertTrue(outgoing.transcribed)
        XCTAssertFalse(environment.takeDraft(for: "agent1").transcribed)

        environment.restoreDraft(outgoing, for: "agent1")
        XCTAssertTrue(environment.takeDraft(for: "agent1").transcribed)
        environment.appendDictation("spoken", for: "agent1")
        environment.setDraft("", for: "agent1")
        environment.setDraft("typed again", for: "agent1")
        XCTAssertFalse(environment.takeDraft(for: "agent1").transcribed)
    }

    // MARK: - The scripted backend

    func testTheScriptedBackendNeverTouchesTheKeychain() {
        let environment = AppEnvironment(
            launchArguments: [LaunchArguments.scriptedBackend],
            launchEnvironment: [:]
        )
        XCTAssertTrue(environment.credentialStore is InMemoryCredentialStore)
        XCTAssertTrue(environment.legacyCredentialStore is InMemoryLegacyCredentialStore)
        XCTAssertTrue(environment.controlAPI is ScriptedControlBackend)
        XCTAssertFalse(environment.isSignedIn)
    }

    func testOnlyTheScriptedBackendStandsInForTheCamera() {
        XCTAssertNil(makeEnvironment().scriptedSetupCode, "a real launch opens the scanner")

        let scripted = AppEnvironment(
            launchArguments: [LaunchArguments.scriptedBackend],
            launchEnvironment: [:]
        )
        XCTAssertEqual(scripted.scriptedSetupCode, LaunchDouble.scriptedSetupCode)

        let older = AppEnvironment(
            launchArguments: [LaunchArguments.scriptedBackend, LaunchArguments.olderSetupCode],
            launchEnvironment: [:]
        )
        XCTAssertEqual(older.scriptedSetupCode, LaunchDouble.olderSetupCode)

        let unreadable = AppEnvironment(
            launchArguments: [LaunchArguments.scriptedBackend, LaunchArguments.unreadableSetupCode],
            launchEnvironment: [:]
        )
        XCTAssertEqual(unreadable.scriptedSetupCode, "not a setup code")
    }
}
