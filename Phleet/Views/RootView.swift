import SwiftUI

/// Owners start on Fleet with Runs and Chat alongside it. Members enter Chat directly.
struct RootView: View {

    /// Named `Pane` rather than `Tab`: newer SDKs ship a `Tab` type of their own.
    enum Pane: Hashable {
        case fleet
        case runs
        case chat
    }

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.scenePhase) private var scenePhase

    @State private var showsSettings = false
    @State private var selection: Pane = .fleet
    @State private var fleetPath = NavigationPath()
    @State private var runsPath = NavigationPath()
    @State private var chatPath = NavigationPath()
    @State private var notificationVisit = UUID()

    var body: some View {
        Group {
            if appEnvironment.isSignedIn {
                if appEnvironment.resolvingRole {
                    ProgressView()
                } else {
                    signedIn
                }
            } else {
                NavigationStack {
                    SetupView()
                }
            }
        }
        // Every screen under here asks through this when it is about to send something that
        // cannot be undone. With the switch off it answers yes without asking anyone.
        .environment(\.confirmOwner, confirmOwner)
        .environment(\.avatarStore, appEnvironment.avatars)
        // The paths outlive the tabs, so a screen opened under one sign-in must not reappear
        // under the next.
        .onChange(of: appEnvironment.chat.map { ObjectIdentifier($0) }) { _, _ in
            showsSettings = false
            selection = .fleet
            fleetPath = NavigationPath()
            runsPath = NavigationPath()
            chatPath = NavigationPath()
        }
        .onChange(of: appEnvironment.isOwner) { _, owner in
            if !owner {
                fleetPath = NavigationPath()
                runsPath = NavigationPath()
            }
            showsSettings = false
        }
        .task(id: scenePhase == .active ? appEnvironment.avatars.map(ObjectIdentifier.init) : nil) {
            if scenePhase == .active { await appEnvironment.refreshSession() }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            if newPhase == .active, appEnvironment.isOwner {
                appEnvironment.glance.refresh()
            }
        }
    }

    private var signedIn: some View {
        Group {
            if appEnvironment.isOwner {
                tabs
            } else {
                NavigationStack(path: $chatPath) { chat }
                    .sheet(isPresented: $showsSettings) {
                        if let credential = appEnvironment.credential {
                            ControlConnectionView(credential: credential, push: appEnvironment.pushNotifications)
                                .environment(appEnvironment)
                        }
                    }
            }
        }
        .onAppear {
            // A notification tapped while the app was not running is reported before this view
            // exists, so the request is already waiting.
            open(appEnvironment.requestedDestination)
        }
        .onChange(of: appEnvironment.requestedDestination) { _, destination in
            open(destination)
        }
    }

    private var confirmOwner: ConfirmOwnerAction {
        let confirmation = appEnvironment.ownerConfirmation
        return ConfirmOwnerAction { reason in
            await confirmation.confirm(reason: reason)
        }
    }

    /// How many runs are waiting for a person. On the Fleet tab and on the app's icon, so the
    /// answer to "is anything waiting for me" does not need the app opened to that tab — or, on
    /// the icon, opened at all since it was last in use.
    private var waitingCount: Int {
        appEnvironment.controlPlane?.gates.count ?? 0
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { selection }, set: { pane in
            if pane != selection { notificationVisit = UUID() }
            selection = pane
        })) {
            NavigationStack(path: $fleetPath) {
                fleet
            }
            .tabItem {
                Label {
                    Text("tab.fleet")
                } icon: {
                    Image(systemName: "square.grid.2x2")
                }
            }
            .badge(waitingCount)
            .tag(Pane.fleet)

            NavigationStack(path: $runsPath) {
                runs
            }
            .tabItem {
                Label {
                    Text("tab.runs")
                } icon: {
                    Image(systemName: "list.bullet.rectangle")
                }
            }
            .tag(Pane.runs)

            NavigationStack(path: $chatPath) {
                chat
            }
            .tabItem {
                Label {
                    Text("tab.chat")
                } icon: {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
            }
            .tag(Pane.chat)
        }
        .onChange(of: waitingCount, initial: true) { _, count in
            appEnvironment.pushSystem.setBadgeCount(count)
            // The widget reads on the system's schedule; this is the moment the app knows better.
            appEnvironment.glance.refresh()
        }
        .task(id: appEnvironment.chat.map { ObjectIdentifier($0) }) {
            // Who can be chatted with, read once up front: an agent's screen offers its thread
            // only when it is on this list, and the Chat tab opens with it already there.
            await appEnvironment.chat?.load()
        }
    }

    /// Takes a request to its tab — and, when it names something, to that thing if a fresh read
    /// still finds it. The request is cleared so it is honoured once.
    ///
    /// A request comes from a tapped notification, or from a link between tabs: an agent's screen
    /// opening its thread. Either way the name is only a hint. What
    /// opens is what the server lists now; a run that has moved on, an agent that is gone or a
    /// thread whose chat was turned off leaves the person on the list instead.
    private func open(_ destination: PushDestination?) {
        guard let destination else { return }
        guard appEnvironment.allows(destination) else {
            appEnvironment.requestedDestination = nil
            return
        }
        let visit = UUID()
        notificationVisit = visit
        switch destination {
        case .fleet:
            selection = .fleet
            fleetPath = NavigationPath()
        case .runs:
            selection = .runs
            runsPath = NavigationPath()
        case .chat:
            selection = .chat
            chatPath = NavigationPath()

        case .gate(let target):
            selection = .fleet
            fleetPath = NavigationPath()
            if let model = appEnvironment.controlPlane {
                Task {
                    let gate = await model.gateForNotification(target)
                    guard notificationVisit == visit, selection == .fleet, fleetPath.isEmpty,
                          appEnvironment.controlPlane === model,
                          let gate, model.isWaiting(gate) else { return }
                    fleetPath = NavigationPath([gate])
                }
            }

        case .agent(let name):
            selection = .fleet
            fleetPath = NavigationPath()
            if let model = appEnvironment.controlPlane {
                if model.agent(named: name) != nil {
                    fleetPath = NavigationPath([AgentRoute(agentName: name)])
                } else {
                    Task {
                        await model.refresh()
                        guard notificationVisit == visit, selection == .fleet, fleetPath.isEmpty,
                              appEnvironment.controlPlane === model,
                              model.agent(named: name) != nil else { return }
                        fleetPath = NavigationPath([AgentRoute(agentName: name)])
                    }
                }
            }

        case .run(let target):
            selection = .runs
            runsPath = NavigationPath()
            if let model = appEnvironment.controlPlane, let closed = appEnvironment.runs {
                Task {
                    // In progress first; a run that failed is among the closed ones.
                    var run = await model.runningRunForNotification(target)
                    if run == nil {
                        await closed.refreshClosed()
                        run = closed.closed.first { target.matches($0) }
                    }
                    guard notificationVisit == visit, selection == .runs, runsPath.isEmpty,
                          appEnvironment.controlPlane === model, let run else { return }
                    runsPath = NavigationPath([run])
                }
            }

        case .room(let conversationId):
            selection = .chat
            chatPath = NavigationPath()
            if let model = appEnvironment.chat {
                Task {
                    await model.readThreads()
                    guard notificationVisit == visit, selection == .chat, chatPath.isEmpty,
                          appEnvironment.chat === model,
                          model.rooms.contains(where: { $0.id == conversationId }) else { return }
                    chatPath = NavigationPath([RoomRoute(id: conversationId)])
                }
            }

        case .thread(let agentName):
            selection = .chat
            chatPath = NavigationPath()
            if let chat = appEnvironment.chat {
                if let agent = chat.agent(named: agentName) {
                    chatPath = NavigationPath([agent])
                } else {
                    Task {
                        await chat.load()
                        guard notificationVisit == visit, selection == .chat, chatPath.isEmpty,
                              appEnvironment.chat === chat,
                              let agent = chat.agent(named: agentName) else { return }
                        chatPath = NavigationPath([agent])
                    }
                }
            }
        }
        appEnvironment.requestedDestination = nil
    }

    // MARK: - Fleet

    @ViewBuilder
    private var fleet: some View {
        if let model = appEnvironment.controlPlane, let credential = appEnvironment.credential {
            FleetView(
                model: model,
                credential: credential,
                push: appEnvironment.pushNotifications,
                memory: appEnvironment.memory
            ) { agentName in
                fleetPath = NavigationPath()
                open(.thread(agentName: agentName))
            }
        } else {
            ProgressView()
        }
    }

    // MARK: - Runs

    @ViewBuilder
    private var runs: some View {
        if let fleet = appEnvironment.controlPlane, let runs = appEnvironment.runs {
            RunsView(fleet: fleet, runs: runs, schedules: appEnvironment.schedules)
        } else {
            ProgressView()
        }
    }

    // MARK: - Chat

    @ViewBuilder
    private var chat: some View {
        if let chat = appEnvironment.chat {
            ChatView(model: chat, fleet: appEnvironment.controlPlane, path: $chatPath,
                     openSettings: appEnvironment.isOwner ? nil : { showsSettings = true })
        } else {
            ProgressView()
        }
    }
}
