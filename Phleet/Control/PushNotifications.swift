import Foundation
import Observation

/// Whether the person lets this app show notifications.
enum PushPermission: Equatable, Sendable {
    case granted
    case denied
}

/// The operating system's side of notifications, behind a seam.
///
/// Three things only the system can do: ask the person, ask Apple for this install's device
/// token, and stop receiving. The token does not come back from the call that asks for it; it
/// arrives later through `onDeviceToken`, or not at all through `onRegistrationFailed`.
@MainActor
protocol PushSystem: AnyObject {
    var onDeviceToken: ((String) -> Void)? { get set }
    var onRegistrationFailed: (() -> Void)? { get set }
    /// A notification was tapped.
    var onOpened: ((PushDestination) -> Void)? { get set }

    /// Asks the person, the first time. Afterwards answers with what they chose.
    func requestPermission() async -> PushPermission
    func registerForRemoteNotifications()
    func unregisterForRemoteNotifications()

    /// Shows how many things are waiting on the app's icon. Zero clears it. The system ignores
    /// this until the person has allowed notifications, so it never has to be asked for.
    func setBadgeCount(_ count: Int)
}

/// Where a tapped notification should land.
///
/// A notification names what it is about — a run, an agent, a thread — and nothing more. Each
/// case with a target is a request to *look for* that thing: the screen opens only when a fresh
/// read still finds it, and the tab is where the person lands otherwise.
enum PushDestination: Equatable, Sendable {
    /// An agent that went down, or anything this build cannot place: the Fleet tab shows what
    /// needs attention first.
    case fleet
    /// A run waiting at a gate.
    case gate(GateNotificationTarget)
    /// An agent, by name: its detail screen.
    case agent(name: String)
    /// A failed run: the Runs tab lists it under what stopped without finishing.
    case runs
    /// One run, by its exact identity.
    case run(RunNotificationTarget)
    /// An agent replied in chat while no client was attached: the Chat tab lists who.
    case chat
    /// One agent's thread.
    case thread(agentName: String)
    case room(conversationId: String)

    /// Only identity fields are consumed. Questions, answers and message text never come from a
    /// push. A notification with its identity incomplete opens the tab its kind belongs to.
    static func destination(in userInfo: [AnyHashable: Any]) -> PushDestination {
        guard let payload = userInfo["phleet"] as? [String: Any] else { return .fleet }
        let kind = payload["kind"] as? String

        switch kind {
        case "gate"?:
            if let run = RunNotificationTarget(payload: payload),
               let signal = text(payload, "signal") {
                return .gate(
                    GateNotificationTarget(
                        namespace: run.namespace,
                        workflowId: run.workflowId,
                        runId: run.runId,
                        signal: signal
                    )
                )
            }
        case "run"?:
            if let run = RunNotificationTarget(payload: payload) {
                return .run(run)
            }
        case "agent"?:
            if let name = text(payload, "agentName") {
                return .agent(name: name)
            }
        case "room"?:
            if let id = text(payload, "conversationId")
                ?? (payload["target"] as? [String: Any]).flatMap({ text($0, "conversationId") }) {
                return .room(conversationId: id)
            }
        case "chat"?:
            if let name = text(payload, "agentName") {
                return .thread(agentName: name)
            }
        default:
            break
        }
        return destination(forKind: kind)
    }

    /// Reads the `kind` the orchestrator put in the notification. Anything else — a kind this
    /// build does not know, or no kind at all — opens the fleet: it is where a person looks
    /// first, and a notification must never open nothing.
    static func destination(forKind kind: String?) -> PushDestination {
        switch kind {
        case "run"?: return .runs
        case "chat"?, "room"?: return .chat
        default: return .fleet
        }
    }

    /// The `kind` in a notification's payload, if it carries one in the expected place.
    static func kind(in userInfo: [AnyHashable: Any]) -> String? {
        (userInfo["phleet"] as? [String: Any])?["kind"] as? String
    }

    fileprivate static func text(_ payload: [String: Any], _ key: String) -> String? {
        guard let value = payload[key] as? String, !value.isEmpty else { return nil }
        return value
    }
}

/// One run, as a notification names it.
struct RunNotificationTarget: Equatable, Sendable {
    let namespace: String
    let workflowId: String
    let runId: String

    init(namespace: String, workflowId: String, runId: String) {
        self.namespace = namespace
        self.workflowId = workflowId
        self.runId = runId
    }

    /// All three, or nothing: a run named in part is not a run that can be opened.
    init?(payload: [String: Any]) {
        guard let namespace = PushDestination.text(payload, "namespace"),
              let workflowId = PushDestination.text(payload, "workflowId"),
              let runId = PushDestination.text(payload, "runId")
        else { return nil }
        self.init(namespace: namespace, workflowId: workflowId, runId: runId)
    }

    func matches(_ run: WorkflowRun) -> Bool {
        run.namespace == namespace && run.workflowId == workflowId && run.runId == runId
    }
}

/// No latest-run fallback: a stale tap may open the Fleet list, never a replacement request.
struct GateNotificationTarget: Equatable, Sendable {
    let namespace: String
    let workflowId: String
    let runId: String
    let signal: String

    /// The same run, waiting for the same signal. A run that has moved on to another gate, or a
    /// newer run under the same workflow identifier, is not what the notification was about.
    func matches(_ gate: PendingGate) -> Bool {
        gate.run.namespace == namespace && gate.run.workflowId == workflowId &&
        gate.run.runId == runId && gate.signal.name == signal
    }
}

/// Notifications for one orchestrator connection: on, off, and why not.
///
/// Turning them on is three steps that each can stop it — the person's permission, a device
/// token from Apple, and the orchestrator accepting that token — and every stop has its own
/// state, because each is fixed in a different place.
@MainActor
@Observable
final class PushNotificationsModel {

    enum State: Equatable, Sendable {
        case off
        /// Waiting for the person to answer the system's question.
        case asking
        /// Permission given; waiting for Apple's token, or for the orchestrator to take it.
        case registering
        case on
        /// The person said no. Changed in Settings, not here.
        case denied
        /// The orchestrator has notifications switched off.
        case disabledOnServer
        /// The orchestrator predates notifications.
        case unsupportedServer
        /// Apple gave no device token (no network, or a build without the push entitlement).
        case tokenUnavailable
        /// The orchestrator could not be told. Still wanted, and tried again on the next launch.
        case failed(ControlPlaneModel.ActionFailure)

        /// Whether asking again could change anything. Not after a refusal the person made at
        /// the system prompt: that is changed in Settings.
        var offersTurnOn: Bool {
            switch self {
            case .off, .disabledOnServer, .unsupportedServer, .tokenUnavailable, .failed:
                return true
            case .asking, .registering, .on, .denied:
                return false
            }
        }
    }

    private let api: ControlAPIClient
    private let system: PushSystem
    private let connection: ControlConnection
    private let persist: (String?) -> Void
    private let newDeviceId: () -> String

    private(set) var state: State = .off

    /// Non-nil while notifications are wanted. Mirrors what is stored with the connection.
    private(set) var deviceId: String?

    /// Moves on with every change of mind and every token from Apple. A registration that
    /// finishes after it has moved on was made for a wish that no longer stands, so it changes
    /// nothing: it cannot turn notifications back on, report a stale failure, or clear a newer
    /// wish.
    private var generation = 0

    /// The registration with the orchestrator now, or the last one waiting for it. They go one at
    /// a time, so the orchestrator stores tokens in the order Apple issued them: an older token
    /// answered late can never replace a newer one.
    private var registration: Task<Void, Never>?

    init(
        api: ControlAPIClient,
        system: PushSystem,
        connection: ControlConnection,
        deviceId: String?,
        persist: @escaping (String?) -> Void,
        newDeviceId: @escaping () -> String = ClientIdentifier.random
    ) {
        self.api = api
        self.system = system
        self.connection = connection
        self.deviceId = deviceId
        self.persist = persist
        self.newDeviceId = newDeviceId
    }

    var isWanted: Bool { deviceId != nil }

    /// Whether the control should offer "turn off" rather than "turn on".
    var offersTurnOff: Bool {
        switch state {
        case .on, .registering, .failed, .tokenUnavailable: return isWanted
        case .off, .asking, .denied, .disabledOnServer, .unsupportedServer: return false
        }
    }

    /// Called when the connection is adopted. If notifications were on, asks Apple for the
    /// token again: it can change between launches, and the orchestrator must hear the new one.
    func resume() {
        guard isWanted else { return }
        state = .registering
        system.registerForRemoteNotifications()
    }

    func turnOn() async {
        state = .asking
        guard await system.requestPermission() == .granted else {
            state = .denied
            return
        }

        // A new wish always gets a new identifier, so taking back a registration made for an
        // older one can never remove this one.
        let id = deviceId ?? newDeviceId()
        deviceId = id
        // Stored before the token arrives: the wish to be notified is the person's, and it
        // survives a launch in which Apple or the orchestrator could not be reached.
        persist(id)
        state = .registering
        system.registerForRemoteNotifications()
    }

    /// Apple issued a token. Tells the orchestrator, if notifications are wanted, once every
    /// earlier registration has been answered.
    func handleDeviceToken(_ token: String) async {
        guard deviceId != nil else { return }
        generation += 1
        let sent = generation
        let previous = registration
        let current = Task {
            await previous?.value
            await self.register(token, generation: sent)
        }
        registration = current
        await current.value
    }

    /// Sends one token. One overtaken while it waited — by a newer token or a change of mind — is
    /// not sent at all.
    private func register(_ token: String, generation sent: Int) async {
        guard sent == generation, let deviceId else { return }
        do {
            try await api.registerPushDevice(connection, deviceId: deviceId, token: token)
            guard sent == generation else {
                await withdrawLateRegistration(of: deviceId)
                return
            }
            state = .on
        } catch {
            guard sent == generation else { return }
            switch error as? ControlAPIError {
            case .refused(let status, let message)? where status == 503 && message == "push_disabled":
                // Not a failure to retry: the orchestrator will not send. Saying "on" here
                // would be a promise nobody keeps.
                giveUp(.disabledOnServer)
            case .refused(let status, _)? where status == 404 || status == 405:
                giveUp(.unsupportedServer)
            default:
                state = .failed(ControlPlaneModel.ActionFailure.from(error))
            }
        }
    }

    func handleRegistrationFailed() {
        guard isWanted else { return }
        state = .tokenUnavailable
    }

    /// Turns notifications off. The phone stops receiving at once, whether or not the
    /// orchestrator could be told to forget it. The wish goes before anything is awaited, so a
    /// registration finishing meanwhile finds it already gone.
    func turnOff() async {
        let unwanted = deviceId
        generation += 1
        deviceId = nil
        persist(nil)
        state = .off
        system.unregisterForRemoteNotifications()
        if let unwanted {
            try? await api.unregisterPushDevice(connection, deviceId: unwanted)
        }
    }

    /// The connection is being removed. Best effort: without the connection there is no way to
    /// try again, and the phone has already stopped receiving.
    func forget() async {
        guard let deviceId else { return }
        generation += 1
        self.deviceId = nil
        state = .off
        system.unregisterForRemoteNotifications()
        try? await api.unregisterPushDevice(connection, deviceId: deviceId)
    }

    /// The orchestrator accepted a registration after the wish behind it had changed. Its
    /// "forget this device" may have arrived first, so it is told again — unless the device is
    /// still the one wanted, in which case the newer registration decides.
    private func withdrawLateRegistration(of lateId: String) async {
        guard lateId != deviceId else { return }
        try? await api.unregisterPushDevice(connection, deviceId: lateId)
    }

    private func giveUp(_ reason: State) {
        system.unregisterForRemoteNotifications()
        deviceId = nil
        persist(nil)
        state = reason
    }
}
