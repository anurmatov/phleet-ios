import SwiftUI
import UIKit

/// Whose message it is, which decides its side of the thread and its bubble.
enum MessageSender {
    case me
    case person
    case agent

    /// Everything a person says in a direct thread is the reader's own. So is a message in a room
    /// with no actor: this phone has just sent it.
    init(_ actor: ConversationActor?, isRoom: Bool, principalID: String?) {
        guard isRoom, let actor else {
            self = .me
            return
        }
        if actor.kind == "agent" {
            self = .agent
        } else {
            self = actor.id == principalID ? .me : .person
        }
    }

    var side: HorizontalAlignment { self == .me ? .trailing : .leading }
    var edge: Alignment { self == .me ? .trailing : .leading }

    /// How much of the row its messages may take.
    var widthShare: CGFloat { self == .agent ? 0.94 : 0.86 }
}

/// Offers its one child a share of the width, so a long message stops short of the other side and
/// a short one stays as wide as its words.
struct ShareOfWidth: Layout {
    let share: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(from: proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(from: proposal))
    }

    private func offer(from proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { $0 * share }, height: proposal.height)
    }
}

extension UIColor {
    /// The reader's own bubble, and what is written on it: the web chat's accent in both themes.
    static let ownBubble = adaptive(light: 0x0C8F62, dark: 0x3ECF8E)
    static let ownBubbleText = adaptive(light: 0xFFFFFF, dark: 0x06281A)

    private static func adaptive(light: Int, dark: Int) -> UIColor {
        UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

/// The ground a message is written on, with its tight corner on its writer's side.
struct MessageBubble: ViewModifier {
    let sender: MessageSender
    var failed = false

    /// The one ground that needs its own text colour.
    private var isFilled: Bool { sender == .me && !failed }

    func body(content: Content) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 14,
            bottomLeadingRadius: sender == .me ? 14 : 4,
            bottomTrailingRadius: sender == .me ? 4 : 14,
            topTrailingRadius: 14
        )
        content
            .foregroundStyle(isFilled ? AnyShapeStyle(Color(uiColor: .ownBubbleText)) : AnyShapeStyle(HierarchicalShapeStyle.primary))
            .tint(isFilled ? Color(uiColor: .ownBubbleText) : nil)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(ground, in: shape)
            .overlay { shape.strokeBorder(border, lineWidth: 1) }
    }

    private var ground: Color {
        switch sender {
        case .me: return failed ? Color.red.opacity(0.14) : Color(uiColor: .ownBubble)
        case .person: return Color(uiColor: .secondarySystemBackground)
        case .agent: return Color(uiColor: .secondarySystemGroupedBackground)
        }
    }

    private var border: Color {
        switch sender {
        case .me: return failed ? Color.red.opacity(0.42) : .clear
        case .person: return .clear
        case .agent: return Color(uiColor: .separator).opacity(0.45)
        }
    }
}

/// Who wrote a message that is not the reader's own. An agent is marked as one beside its name;
/// spoken, the name says so itself, as it does everywhere else.
struct MessageSenderHeader: View {
    let actor: ConversationActor
    let roomPrincipal: String?
    let avatar: AvatarView?

    var body: some View {
        HStack(spacing: 6) {
            avatar
            Text(verbatim: actor.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel(actor.senderLabel(for: roomPrincipal))
            if actor.kind == "agent" {
                Text("agent")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                    .accessibilityHidden(true)
            }
        }
    }
}

/// What is under a message, in one row. At accessibility sizes, where a row cannot fit, its parts
/// go one under the other.
struct MessageFooterRow<Content: View>: View {
    let side: HorizontalAlignment
    @ViewBuilder let content: () -> Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: side, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout { content() }
            .foregroundStyle(.secondary)
    }
}

/// Under a message someone else wrote: when, and what can be done with it.
struct IncomingMessageFooter: View {
    let at: Date?
    let eventID: String
    let text: String
    var attachmentCount = 0
    var listen: SpeechPlaybackButton?
    var onReply: (() -> Void)?
    var addReaction: AddReactionButton?
    var onDelete: ((String) -> Void)?

    var body: some View {
        MessageFooterRow(side: .leading) {
            if let at {
                Text(at, style: .time)
                    .font(.caption2)
                    .monospacedDigit()
            }
            if let onReply { ReplyButton(action: onReply) }
            addReaction
            MessageActions(eventID: eventID, text: text, attachmentCount: attachmentCount,
                           listen: listen, onDelete: onDelete)
            if let listen, listen.isActive { listen }
        }
    }
}

struct MessageActions: View {
    let eventID: String?
    let text: String
    var attachmentCount = 0
    var listen: SpeechPlaybackButton?
    var onDelete: ((String) -> Void)?

    @Environment(ConversationModel.self) private var model: ConversationModel?
    @Environment(MessageForwarding.self) private var forwarding: MessageForwarding?

    var body: some View {
        Menu {
            if let listen, !listen.isActive { listen }
            if let forwarding, let model, let id = model.conversationId, let eventID, !eventID.isEmpty,
               !text.isEmpty || attachmentCount > 0 {
                Button {
                    Task { @MainActor in
                        await Task.yield()
                        guard !model.machine.deletedEventIDs.contains(eventID) else { return }
                        forwarding.source = .init(id: eventID, conversationID: id, preview: QuotedMessage.excerpt(text),
                                                  attachmentCount: attachmentCount)
                    }
                } label: {
                    Label("Forward", systemImage: "arrowshape.turn.up.right")
                }
                .accessibilityIdentifier("conversation.forwardMessage")
            }
            if !text.isEmpty {
                Button {
                    UIPasteboard.general.string = text
                } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("conversation.copyText")
            }
            if let model, let eventID,
               let url = ChatMessageLink(target: model.messageTarget, eventID: eventID).url(origin: model.origin) {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    AccessibilityNotification.Announcement(String(localized: "Link copied")).post()
                } label: {
                    Label("Copy link", systemImage: "link")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.conversationCopyLink.identifier)
                .accessibilityLabel(AccessibilityIdentifier.conversationCopyLink.localizedLabel)
            }
            if let onDelete, let eventID {
                Divider()
                Button(role: .destructive) { onDelete(eventID) } label: {
                    Label("Delete", systemImage: "trash")
                }
                .accessibilityIdentifier("conversation.deleteMessage")
                .accessibilityLabel("Delete message")
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("conversation.messageActions")
        .accessibilityLabel("Message actions")
    }
}

/// A small button, so it does not take the long press a message's text needs for selection.
struct ReplyButton: View {
    let action: () -> Void

    var body: some View {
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
}

/// An agent's words outside its activity: the answer to a turn, one recovered from an earlier turn,
/// or a message it sent first.
struct AgentReplyView: View {
    let reply: AgentReply
    var quoted: QuotedMessage?
    var onOpenQuote: ((String) -> Void)?
    /// What the agent is called where its message does not say, as in a direct thread.
    var agentName = ""
    var roomPrincipal: String?
    var images: AttachmentImages?
    var speech: ConversationSpeech?
    var avatar: AvatarView?
    var reactions: MessageReactionsView?
    var addReaction: AddReactionButton?
    var onReply: ((QuotedMessage) -> Void)?
    var onDelete: ((String) -> Void)?

    var body: some View {
        ShareOfWidth(share: MessageSender.agent.widthShare) {
            VStack(alignment: .leading, spacing: 4) {
                MessageSenderHeader(actor: actor, roomPrincipal: roomPrincipal, avatar: avatar)
                // Labelled when it is recovered from an earlier turn: it arrives with no visible
                // question attached and reads as a duplicate otherwise. A message the agent sent
                // first has no label.
                if reply.isRecovered {
                    Text("conversation.recovered")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let quoted {
                    QuotedMessageView(
                        quoted: quoted, agentName: agentName, roomPrincipal: roomPrincipal, onOpenQuote: onOpenQuote
                    )
                }
                if !reply.text.isEmpty {
                    words
                } else if reply.attachments.isEmpty {
                    // `completion: "idle"` legitimately carries empty text. An empty bubble would
                    // read as a rendering fault.
                    Text("conversation.reply.empty")
                        .font(.body.italic())
                        .foregroundStyle(.secondary)
                        .modifier(MessageBubble(sender: .agent))
                }
                ForEach(reply.attachments) { attachment in
                    SentAttachmentView(attachment: attachment, images: images)
                }
                if reply.completion != .completed || reply.isPartial || reply.truncated {
                    Text(qualifierKey)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                reactions
                IncomingMessageFooter(
                    at: reply.at, eventID: reply.id, text: reply.text, attachmentCount: reply.attachments.count,
                    listen: SpeechPlaybackButton(reply: reply, speech: speech),
                    onReply: replyAction,
                    addReaction: addReaction,
                    onDelete: onDelete
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifier.conversationAgentReply.identifier)
    }

    private var actor: ConversationActor {
        reply.actor ?? ConversationActor(
            kind: "agent",
            id: "",
            name: agentName.isEmpty ? String(localized: "conversation.speaker.agent") : agentName
        )
    }

    /// Rendered as Markdown (`ReplyMarkdown`): text, lists, code and tables, never HTML. The
    /// person's own messages stay plain text, exactly as typed.
    ///
    /// What is spoken and what the copy action takes is the rendered text, without the Markdown
    /// punctuation — the same characters a long press and Select All would copy.
    private var words: some View {
        MarkdownBlocksView(
            text: reply.text,
            identifier: .conversationReplyBody,
            spokenPrefix: reply.isRecovered
                ? String(localized: "conversation.recovered")
                : reply.actor?.senderLabel(for: roomPrincipal) ?? String(localized: "conversation.speaker.agent"),
            copyActionKey: "conversation.copy.reply",
            fillsWidth: false
        )
        .modifier(LinkPreviewMessage(text: reply.text))
        .modifier(MessageBubble(sender: .agent))
    }

    private var replyAction: (() -> Void)? {
        guard let onReply, !reply.text.isEmpty || !reply.attachments.isEmpty else { return nil }
        return {
            onReply(QuotedMessage(
                eventId: reply.id,
                author: .agent,
                text: QuotedMessage.excerpt(reply.text),
                actor: reply.actor
            ))
        }
    }

    private var qualifierKey: LocalizedStringKey {
        if reply.truncated { return "conversation.reply.truncated" }
        if reply.isPartial { return "conversation.reply.partial" }
        if reply.completion == .idle { return "conversation.reply.idle" }
        return "conversation.reply.incomplete"
    }
}
