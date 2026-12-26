import SwiftUI
import UIKit

struct TranscriptEventAnchor: Hashable {
    let eventID: String
}

struct TranscriptEventTarget: ViewModifier {
    let eventID: String?
    let highlighted: String?

    func body(content: Content) -> some View {
        if let eventID {
            content
                .background {
                    if highlighted == eventID {
                        RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18))
                    }
                }
                .id(TranscriptEventAnchor(eventID: eventID))
        } else {
            content
        }
    }
}

/// One submission and its answer: an accessibility **container** holding addressable parts.
///
/// It was one merged element until #9. `.accessibilityElement(children: .ignore)` collapses the
/// subtree into a single opaque element, and a body that is not its own element cannot be
/// long-pressed — not by a person using VoiceOver, and not by a UI test, which is why #7's
/// `.textSelection(.enabled)` shipped with nothing able to observe that it did nothing. The
/// container is now `.contain`, so each body keeps its own element and its own selection.
///
/// What that costs: VoiceOver reads the entry as speaker-and-text, then state, rather than one
/// sentence. What it buys is the ability to reach a single body — which is the whole point of
/// selection, and the same thing a sighted person gets from a long press.
///
/// There is deliberately **no** `.contextMenu` on the bodies: it claims the long press that
/// selection needs. Copy-the-whole-block stays reachable two ways — Select All in the system
/// menu the selection itself raises, and a named accessibility action for VoiceOver.
///
/// The `outcome_unknown` panel is a sibling rather than a child: it carries an action.
struct TranscriptEntryView: View {

    let record: SubmissionRecord
    let activity: TurnActivity?
    /// Where this thread's attachments are read from. Without it, rows only show metadata.
    var images: AttachmentImages?
    let sendAgain: () -> Void

    /// The earlier message this one answers, when it answers one.
    var quoted: QuotedMessage?
    /// What the agent is called, for naming whose message a reply answers.
    var agentName: String = ""
    var onOpenQuote: ((String) -> Void)?
    /// Starts a reply to one of this row's messages. `nil` where replying is not offered.
    var onReply: ((QuotedMessage) -> Void)?
    var speech: ConversationSpeech?
    var highlightedEventID: String?
    var quoteScrollEventID: String?
    var isRoom = false
    var roomPrincipal: String?
    var stopRoomTurn: (() -> Void)?
    var stoppingRoomTurn = false
    var reactionRow: ((String) -> MessageReactionsView)?
    var senderAvatar: ((ConversationActor?, Bool) -> AvatarView)?

    @State private var activityExpanded: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content

            if case .outcomeUnknown(let reason) = record.state {
                OutcomeUnknownView(reason: reason, sendAgain: sendAgain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationEntry.identifier)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quoted {
                if let onOpenQuote, !quoted.text.isEmpty {
                    Button { onOpenQuote(quoted.eventId) } label: {
                        QuotedMessageView(quoted: quoted, agentName: agentName, roomPrincipal: roomPrincipal)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    QuotedMessageView(quoted: quoted, agentName: agentName, roomPrincipal: roomPrincipal)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            if !isRoom || record.actor?.kind != "agent" {
                VStack(alignment: .leading, spacing: 6) {
                    if record.textEventId != nil {
                        HStack {
                            senderAvatar?(record.actor, false)
                            if isRoom, let actor = record.actor {
                                Text(verbatim: actor.senderLabel(for: roomPrincipal))
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    humanBody
                    if let id = record.textEventId { reactionRow?(id) }
                }
                .modifier(TranscriptEventTarget(eventID: record.textEventId, highlighted: highlightedEventID))
            }

            if !isRoom || record.actor == nil || record.textEventId != nil
                || (!record.state.ownsProgressIndicator && record.reply == nil) {
                stateRow
            }

            if record.state.ownsProgressIndicator || !record.activitySteps.isEmpty {
                activityCard
                    .onChange(of: quoteScrollEventID, initial: true) { _, target in
                        if let target, record.interim.contains(where: { $0.id == target }) {
                            activityExpanded = true
                        }
                    }
                    .onChange(of: record.state.isTerminal) { _, ended in
                        if ended { activityExpanded = nil }
                    }
                if let stopRoomTurn, record.state.ownsProgressIndicator {
                    Button(role: .destructive, action: stopRoomTurn) {
                        Label("Stop turn", systemImage: "stop.circle")
                    }
                    .font(.caption)
                    .disabled(stoppingRoomTurn)
                }
            }

            if let reply = record.reply {
                replyView(reply)
                    .modifier(TranscriptEventTarget(eventID: reply.id, highlighted: highlightedEventID))
            }
        }
    }

    /// The person's own words, or a plain statement of why they are not here.
    ///
    /// A reply with no question above it reads as the agent talking to itself, so a missing
    /// message is said rather than left blank — without guessing at it, without claiming it was
    /// deleted, and without offering to send anything. A message sent with no text is a
    /// different fact from one whose text is unavailable, and is said differently.
    @ViewBuilder
    private var humanBody: some View {
        if !record.attachments.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(record.attachments) { attachment in
                    SentAttachmentView(attachment: attachment, images: images)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }

        if let text = record.text, text.isEmpty, !record.attachments.isEmpty {
            // Images sent with no words: the images are the message, and "Empty message" under
            // them would be wrong.
            EmptyView()
        } else if let text = record.text, !text.isEmpty {
            selectableBody(
                text,
                speaker: "conversation.speaker.you",
                identifier: .conversationMessageBody,
                copyActionKey: "conversation.copy.message"
            )
            .modifier(LinkPreviewMessage(text: text))
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else if record.text == nil {
            statedBody(
                "conversation.message.unavailable",
                identifier: .conversationMessageUnavailable
            )
        } else {
            statedBody("conversation.message.empty", identifier: .conversationMessageEmpty)
        }
    }

    /// This app's own copy in the body's place: not selectable and not copyable, because it is
    /// not something anyone wrote.
    private func statedBody(
        _ key: String.LocalizationValue,
        identifier: AccessibilityIdentifier
    ) -> some View {
        let said = String(localized: key)
        return Text(verbatim: said)
            .font(.body.italic())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier(identifier.identifier)
            .accessibilityLabel(String(localized: "conversation.speaker.you") + ". " + said)
    }

    /// State and the answered-together marker as one spoken element: neither is worth stopping
    /// on separately, and both are chrome rather than content.
    private var stateRow: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                if let onReply, let eventId = record.textEventId {
                    replyButton {
                        onReply(
                            QuotedMessage(
                                eventId: eventId,
                                author: .you,
                                text: QuotedMessage.excerpt(record.text ?? ""), actor: record.actor
                            )
                        )
                    }
                }
                if !isRoom || record.textEventId == nil {
                    Image(systemName: stateSymbol)
                        .imageScale(.small)
                    Text(stateKey)
                        .font(.caption)
                }
                if let sentAt = record.sentAt {
                    Text(sentAt, style: .time)
                        .font(.caption)
                        .monospacedDigit()
                }
            }

            if record.isAnsweredTogether {
                Text("conversation.state.answeredTogether")
                    .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stateSpokenLabel)
    }

    /// A selectable message body.
    ///
    /// The identifier is what makes a long press reachable — to a UI test, and to anyone
    /// navigating by element. The copy action is the VoiceOver equivalent of Select All followed
    /// by Copy, which is the path a long press opens for everyone else.
    private func selectableBody(
        _ text: String,
        speaker: String.LocalizationValue,
        identifier: AccessibilityIdentifier,
        copyActionKey: LocalizedStringKey
    ) -> some View {
        Text(verbatim: text)
            .font(.body)
            .textSelection(.enabled)
            .accessibilityIdentifier(identifier.identifier)
            .accessibilityLabel((record.actor?.senderLabel(for: roomPrincipal) ?? String(localized: speaker)) + ". " + text)
            .accessibilityAction(named: Text(copyActionKey)) { putOnPasteboard(text) }
    }

    /// An agent's reply, rendered as Markdown (`ReplyMarkdown`): text, lists, code and tables,
    /// never HTML. The person's own messages stay plain text, exactly as typed.
    ///
    /// What is spoken and what the copy action takes is the rendered text, without the Markdown
    /// punctuation — the same characters a long press and Select All would copy.
    private func replyBody(_ text: String, actor: ConversationActor?) -> some View {
        MarkdownBlocksView(
            text: text,
            identifier: .conversationReplyBody,
            spokenPrefix: actor?.senderLabel(for: roomPrincipal) ?? String(localized: "conversation.speaker.agent"),
            copyActionKey: "conversation.copy.reply"
        )
    }

    private func replyView(_ reply: AgentReply) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                senderAvatar?(reply.actor, true)
                if let actor = reply.actor {
                    Text(verbatim: actor.senderLabel(for: roomPrincipal)).font(.caption.weight(.semibold))
                }
            }
            if reply.isRecovered {
                Text("conversation.recovered")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if reply.text.isEmpty && reply.attachments.isEmpty {
                // `completion: "idle"` legitimately carries empty text. An empty bubble would
                // read as a rendering fault.
                Text("conversation.reply.empty")
                    .font(.body.italic())
                    .foregroundStyle(.secondary)
            } else if !reply.text.isEmpty {
                replyBody(reply.text, actor: reply.actor)
                    .modifier(LinkPreviewMessage(text: reply.text))
            }
            ForEach(reply.attachments) { attachment in
                SentAttachmentView(attachment: attachment, images: images)
            }
            if reply.completion != .completed || reply.isPartial || reply.truncated {
                Text(qualifierKey(for: reply))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            SpeechPlaybackButton(reply: reply, speech: speech)
            messageFooter(at: reply.at, eventId: reply.id, text: reply.text)
            reactionRow?(reply.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationAgentReply.identifier)
    }

    private var activityCard: some View {
        ActivityDisclosure(expanded: Binding(
            get: { record.activityIsExpanded(manual: activityExpanded, target: quoteScrollEventID ?? highlightedEventID) },
            set: { activityExpanded = $0 }
        )) {
            HStack(spacing: 6) {
                if isRoom, let actor = record.actor {
                    Text(verbatim: actor.senderLabel(for: roomPrincipal)).fontWeight(.semibold)
                }
                if record.state.ownsProgressIndicator {
                    Image(systemName: "hourglass").accessibilityHidden(true)
                    Text(activity?.activity == .tool ? "conversation.progress.tool" : "conversation.progress.working")
                }
                if record.activityStepCount == 1 {
                    Text("activity.oneStep")
                } else if record.activityStepCount > 1 {
                    Text("activity.steps \(record.activityStepCount)")
                }
                if let start = record.activityStartedAt {
                    if record.state.ownsProgressIndicator {
                        Text(start, style: .timer).monospacedDigit().accessibilityHidden(true)
                    } else if let end = record.activityEndedAt, end >= start {
                        Text(verbatim: ActivityElapsed.text(from: start, to: end))
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(record.state.ownsProgressIndicator
                ? AccessibilityIdentifier.conversationProgress.identifier
                : AccessibilityIdentifier.conversationTrail.identifier)
        } detail: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(record.activitySteps) { step in
                    switch step {
                    case .tool(_, let name, let count):
                        Label(count == 1 ? name : "\(name) ×\(count)", systemImage: "wrench")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    case .message(let said):
                        interimView(said)
                            .modifier(TranscriptEventTarget(eventID: said.id, highlighted: highlightedEventID))
                    }
                }
            }
        }
    }

    /// Something the agent wrote mid-turn, before going on to a tool. Set apart from an answer by
    /// a rule down its leading edge and a quieter colour: it is part of the thread, not the reply.
    private func interimView(_ said: InterimMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkdownBlocksView(
                text: said.text,
                identifier: .conversationInterim,
                spokenPrefix: String(localized: "conversation.speaker.agent"),
                copyActionKey: "conversation.copy.reply"
            )
            .foregroundStyle(.secondary)
            .modifier(LinkPreviewMessage(text: said.text))
            if said.truncated {
                Text("conversation.interim.truncated")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            messageFooter(at: said.at, eventId: said.id, text: said.text)
            reactionRow?(said.id)
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    /// Under something the agent wrote: when, and a way to answer it.
    @ViewBuilder
    private func messageFooter(at: Date?, eventId: String, text: String) -> some View {
        if at != nil || (onReply != nil && !text.isEmpty) {
            HStack(spacing: 10) {
                if let at {
                    Text(at, style: .time)
                        .font(.caption2)
                        .monospacedDigit()
                }
                if let onReply, !text.isEmpty {
                    replyButton {
                        onReply(
                            QuotedMessage(
                                eventId: eventId,
                                author: .agent,
                                text: QuotedMessage.excerpt(text), actor: record.actor
                            )
                        )
                    }
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    /// A small button, so it does not take the long press a message's text needs for selection.
    private func replyButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrowshape.turn.up.left")
                .imageScale(.small)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationReply.identifier)
        .accessibilityLabel(AccessibilityIdentifier.conversationReply.localizedLabel)
    }

    // MARK: - Pasteboard

    private func putOnPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    // MARK: - Copy

    private func qualifierKey(for reply: AgentReply) -> LocalizedStringKey {
        if reply.truncated { return "conversation.reply.truncated" }
        if reply.isPartial { return "conversation.reply.partial" }
        if reply.completion == .idle { return "conversation.reply.idle" }
        return "conversation.reply.incomplete"
    }

    private var stateKey: LocalizedStringKey {
        switch record.state {
        case .sending: return "conversation.state.sending"
        case .waiting: return "conversation.state.waiting"
        case .working: return "conversation.state.working"
        case .attached: return "conversation.state.attached"
        case .notRun: return "conversation.state.notRun"
        case .completed: return "conversation.state.completed"
        case .failed: return "conversation.state.failed"
        case .canceled(let payload):
            return payload.reason.wasInitiatedHere
                ? "conversation.state.canceled"
                : "conversation.state.canceledElsewhere"
        case .outcomeUnknown: return "conversation.state.outcomeUnknown"
        }
    }

    /// Success, failure and `outcome_unknown` are distinguishable without hue: the three-way
    /// distinction is the safety-critical one.
    private var stateSymbol: String {
        switch record.state {
        case .sending: return "arrow.up.circle"
        case .waiting: return "clock"
        case .working: return "ellipsis.circle"
        case .attached: return "arrow.turn.up.right"
        case .notRun: return "tray.slash"
        case .completed: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle"
        case .canceled: return "xmark.circle"
        case .outcomeUnknown: return "questionmark.circle"
        }
    }

    /// The chrome element's spoken text. The bodies carry their own speaker and content now, so
    /// this is state and the answered-together marker and nothing else.
    private var stateSpokenLabel: String {
        var parts = [String(localized: stateLabelResource)]

        if record.isAnsweredTogether {
            parts.append(String(localized: "conversation.state.answeredTogether"))
        }
        return parts.joined(separator: ". ")
    }

    private var stateLabelResource: String.LocalizationValue {
        switch record.state {
        case .sending: return "conversation.state.sending"
        case .waiting: return "conversation.state.waiting"
        case .working: return "conversation.state.working"
        case .attached: return "conversation.state.attached"
        case .notRun: return "conversation.state.notRun"
        case .completed: return "conversation.state.completed"
        case .failed: return "conversation.state.failed"
        case .canceled(let payload):
            return payload.reason.wasInitiatedHere
                ? "conversation.state.canceled"
                : "conversation.state.canceledElsewhere"
        case .outcomeUnknown: return "conversation.state.outcomeUnknown"
        }
    }
}

/// What a message answers, above it: who wrote the earlier message and how it starts.
///
/// A message that is no longer among those this phone holds is still said to be a reply, with
/// nothing quoted: the thread keeps messages for a while, not for ever.
struct QuotedMessageView: View {

    let quoted: QuotedMessage
    var agentName: String = ""
    var roomPrincipal: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: author)
                .font(.caption2.weight(.semibold))
            if quoted.text.isEmpty {
                Text("conversation.quote.gone")
                    .font(.caption.italic())
            } else {
                Text(verbatim: quoted.text)
                    .font(.caption)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .padding(.leading, 8)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.tertiary)
                .frame(width: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationQuote.identifier)
        .accessibilityLabel(
            AccessibilityIdentifier.conversationQuote.localizedLabel + ". " + author
                + (quoted.text.isEmpty ? "" : ". " + quoted.text)
        )
    }

    private var author: String {
        if let actor = quoted.actor { return actor.senderLabel(for: roomPrincipal) }
        switch quoted.author {
        case .you: return String(localized: "conversation.speaker.you")
        case .agent: return agentName.isEmpty ? String(localized: "conversation.speaker.agent") : agentName
        }
    }
}


/// A completed reply can be read aloud; interim output never goes to synthesis.
struct SpeechPlaybackButton: View {
    let reply: AgentReply
    let speech: ConversationSpeech?

    var body: some View {
        if let speech, reply.completion == .completed, !reply.text.isEmpty {
            let playing = speech.isListening(to: reply.id)
            let title: LocalizedStringKey = playing ? "conversation.speech.stopPlayback" : "conversation.speech.listen"
            Button {
                speech.togglePlayback(id: reply.id, text: reply.text)
            } label: {
                Label(title, systemImage: playing ? "stop.circle" : "speaker.wave.2")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
    }
}
