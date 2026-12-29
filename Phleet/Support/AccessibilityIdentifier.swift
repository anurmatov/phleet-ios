import Foundation

/// Every element the interface exposes to assistive technology and to UI tests.
///
/// The identifier is the stable hook UI tests query; the label is what a person hears. The
/// mapping between them is a fixed convention — `labelKey` is `"a11y." + rawValue` — so there
/// is nothing for a caller to invent and nothing for a view and a test to disagree about.
///
/// A few elements carry content that only exists at runtime — a transcript entry names its
/// speaker, its state and its text. Those use the case here for the *hook* and compose their
/// spoken label from the content, which is the only way one entry can read as one coherent
/// sentence. The catalog entry still has to exist, and `AccessibilityStringTests` still fails
/// the build without it.
enum AccessibilityIdentifier: String, CaseIterable {
    case rootTitle = "root.title"
    case rootPurpose = "root.purpose"

    case setupScan = "setup.scan"
    case setupScanned = "setup.scanned"
    case setupConnect = "setup.connect"
    case setupMessage = "setup.message"
    case setupNotice = "setup.notice"

    case chatAgent = "chat.agent"
    case chatNoAgents = "chat.noAgents"
    case chatNotAvailable = "chat.notAvailable"

    case conversationTranscript = "conversation.transcript"
    case conversationEntry = "conversation.entry"
    case conversationMessageBody = "conversation.messageBody"
    case conversationMessageUnavailable = "conversation.messageUnavailable"
    case conversationMessageEmpty = "conversation.messageEmpty"
    case conversationAgentReply = "conversation.agentReply"
    case conversationReplyBody = "conversation.replyBody"
    case conversationSystemLine = "conversation.systemLine"
    case conversationReplayGap = "conversation.replayGap"
    case conversationProgress = "conversation.progress"
    case conversationComposer = "conversation.composer"
    case conversationComposerLimit = "conversation.composerLimit"
    case conversationMediaUnsupported = "conversation.mediaUnsupported"
    case conversationSend = "conversation.send"
    case conversationBanner = "conversation.banner"
    case conversationResume = "conversation.resume"
    case conversationRetry = "conversation.retry"
    case conversationOutcomeUnknown = "conversation.outcomeUnknown"
    case conversationSendAgain = "conversation.sendAgain"


    case scannerCamera = "scanner.camera"
    case scannerUnavailable = "scanner.unavailable"
    case scannerCancel = "scanner.cancel"

    case activityOpen = "activity.open"
    case fleetStatus = "fleet.status"
    case fleetNoGates = "fleet.noGates"
    case fleetGate = "fleet.gate"
    case fleetQuota = "fleet.quota"
    case fleetNoAgents = "fleet.noAgents"
    case fleetAgent = "fleet.agent"
    case fleetUpdated = "fleet.updated"
    case fleetConnection = "fleet.connection"

    case humanInputQuestion = "humanInput.question"
    case humanInputAnswer = "humanInput.answer"
    case humanInputChoice = "humanInput.choice"
    case humanInputReload = "humanInput.reload"

    case gateSummary = "gate.summary"
    case gateComment = "gate.comment"
    case gateDecision = "gate.decision"
    case gateConfirm = "gate.confirm"
    case gateCancel = "gate.cancel"
    case gateNotice = "gate.notice"
    case gateFailure = "gate.failure"

    case agentDetailHealth = "agentDetail.health"
    case agentDetailTask = "agentDetail.task"
    case agentDetailFact = "agentDetail.fact"
    case agentDetailGone = "agentDetail.gone"

    case agentAction = "agentAction.action"
    case agentActionConfirm = "agentAction.confirm"
    case agentActionCancel = "agentAction.cancel"
    case agentActionNewSession = "agentAction.newSession"
    case agentActionNotice = "agentAction.notice"
    case agentActionState = "agentAction.state"

    case agentLogOpen = "agentLog.open"
    case agentLogFilter = "agentLog.filter"
    case agentLogLine = "agentLog.line"
    case agentLogState = "agentLog.state"
    case agentLogReload = "agentLog.reload"

    case runsRun = "runs.run"
    case runsStart = "runs.start"

    case runStatus = "run.status"
    case runGate = "run.gate"
    case runCancel = "run.cancel"
    case runCancelConfirm = "run.cancelConfirm"
    case runCancelKeep = "run.cancelKeep"
    case runCancelState = "run.cancelState"
    case runEvent = "run.event"

    case startType = "start.type"
    case startRunTitle = "start.runTitle"
    case startField = "start.field"
    case startSubmit = "start.submit"
    case startState = "start.state"
    case startDone = "start.done"
    case startClose = "start.close"

    case widgetRefresh = "connection.widgetRefresh"
    case connectionAddress = "connection.address"
    case pushState = "push.state"
    case pushTurnOn = "push.turnOn"
    case pushTurnOff = "push.turnOff"

    case connectionSignOut = "connection.signOut"
    case connectionSignOutConfirm = "connection.signOutConfirm"
    case connectionSignOutCancel = "connection.signOutCancel"
    case connectionSignOutProgress = "connection.signOutProgress"
    case connectionDone = "connection.done"

    case runWebLink = "run.webLink"
    case runSecondWebLink = "run.secondWebLink"
    case runAutonomous = "run.autonomous"
    case runAutonomousConfirm = "run.autonomousConfirm"
    case runAutonomousKeep = "run.autonomousKeep"
    case runAutonomousState = "run.autonomousState"
    case runTerminate = "run.terminate"
    case runTerminateConfirm = "run.terminateConfirm"
    case runTerminateKeep = "run.terminateKeep"
    case runTerminateState = "run.terminateState"
    case runRestart = "run.restart"
    case runRestartConfirm = "run.restartConfirm"
    case runRestartKeep = "run.restartKeep"
    case runRestartState = "run.restartState"
    case runsWindow = "runs.window"

    case gateActivityUnavailable = "gate.activityUnavailable"

    case schedulesOpen = "schedules.open"
    case schedulesEmpty = "schedules.empty"
    case schedulesOneTime = "schedules.oneTime"
    case schedulesSchedule = "schedules.schedule"
    case scheduleGone = "schedule.gone"
    case scheduleState = "schedule.state"
    case scheduleAction = "schedule.action"
    case scheduleActionConfirm = "schedule.actionConfirm"
    case scheduleActionCancel = "schedule.actionCancel"
    case scheduleActionState = "schedule.actionState"

    case memoryOpen = "memory.open"
    case memoryPrompt = "memory.prompt"
    case memoryEmpty = "memory.empty"
    case memoryResult = "memory.result"
    case memoryDocumentBody = "memory.documentBody"
    case memoryDocumentFailed = "memory.documentFailed"

    case agentDetailChat = "agentDetail.chat"
    case setupPaste = "setup.paste"
    case aboutOpen = "about.open"
    case aboutClose = "about.close"
    case aboutWebsite = "about.website"
    case aboutPhoneSetup = "about.phoneSetup"
    case aboutSource = "about.source"
    case aboutPrivacy = "about.privacy"
    case connectionConfirmOwner = "connection.confirmOwner"

    case chatAgentState = "chat.agentState"
    case chatAgentLastMessage = "chat.agentLastMessage"
    case conversationStop = "conversation.stop"
    case conversationStopNotice = "conversation.stopNotice"
    case conversationAgentInfo = "conversation.agentInfo"
    case conversationAttach = "conversation.attach"
    case conversationAttachment = "conversation.attachment"
    case conversationAttachmentRemove = "conversation.attachmentRemove"
    case conversationAttachmentNotice = "conversation.attachmentNotice"
    case conversationSentImage = "conversation.sentImage"
    case conversationAttachmentLoad = "conversation.attachmentLoad"
    case conversationAttachmentOpen = "conversation.attachmentOpen"
    case conversationAttachmentPause = "conversation.attachmentPause"
    case conversationAttachmentPlayback = "conversation.attachmentPlayback"
    case conversationAttachmentPosition = "conversation.attachmentPosition"
    case conversationAttachmentRetry = "conversation.attachmentRetry"
    case conversationAttachmentShare = "conversation.attachmentShare"
    case conversationAttachmentUnavailable = "conversation.attachmentUnavailable"
    case conversationInterim = "conversation.interim"
    case conversationTrail = "conversation.trail"
    case dictationEngine = "dictation.engine"
    case dictationLanguage = "dictation.language"
    case dictationPack = "dictation.pack"
    case dictationMic = "dictation.mic"
    case dictationCancel = "dictation.cancel"
    case dictationDone = "dictation.done"
    case dictationCommitted = "dictation.committed"
    case dictationPartial = "dictation.partial"
    case conversationCopyLink = "conversation.copyLink"
    case conversationReply = "conversation.reply"
    case conversationQuote = "conversation.quote"
    case conversationReplyingTo = "conversation.replyingTo"
    case conversationReplyCancel = "conversation.replyCancel"
    case conversationAttachPhotos = "conversation.attachPhotos"
    case conversationAttachCamera = "conversation.attachCamera"
    case conversationAttachFile = "conversation.attachFile"
    case conversationDay = "conversation.day"

    case shareCancel = "share.cancel"
    case shareSend = "share.send"
    case shareRecipient = "share.recipient"
    case shareAgent = "share.agent"
    case shareMessage = "share.message"
    case shareImages = "share.images"
    case shareState = "share.state"

    case eventValuePreview = "eventValue.preview"
    case eventValueLoad = "eventValue.load"
    case eventValueStop = "eventValue.stop"
    case eventValueState = "eventValue.state"
    case eventValueOpen = "eventValue.open"
    case eventValueCopy = "eventValue.copy"
    case eventReaderMode = "eventReader.mode"
    case eventReaderNotice = "eventReader.notice"
    case eventReaderText = "eventReader.text"
    case eventReaderCopy = "eventReader.copy"
    case eventReaderFind = "eventReader.find"
    case eventReaderNode = "eventReader.node"

    /// The UI-test hook. Applied with `.accessibilityIdentifier(_:)`.
    var identifier: String { rawValue }

    /// The catalog key holding this element's spoken label.
    var labelKey: String { "a11y." + rawValue }

    /// The spoken label, resolved from the app bundle's string catalog.
    ///
    /// The single resolution path shared by views and tests. Views must apply this value, not
    /// `Text(labelKey)` — `Text(_: String)` is the verbatim initializer and would speak the raw
    /// key. Because the test asserts on this same property, the two cannot drift apart.
    var localizedLabel: String {
        String(localized: String.LocalizationValue(labelKey), bundle: .main)
    }
}
