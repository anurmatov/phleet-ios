import XCTest
@testable import Phleet

/// Decoding is the boundary's only enforcement point, so the cases that matter are the ones a
/// future minor will produce: a kind this build has never seen, an enum raw value it has never
/// seen, and the one envelope whose `seq` is genuinely null.
final class EventDecodingTests: XCTestCase {

    func testEveryAllowlistedKindDecodesWithItsPayload() throws {
        let events = try ProtocolFixture.events("all-kinds")
        let byKind = Dictionary(grouping: events, by: \.kind)

        for kind in EventKind.rendered {
            XCTAssertNotNil(byKind[kind], "no fixture event for \(kind.rawValue)")
        }

        for event in events {
            switch event.kind {
            case .submissionText:
                guard case .submissionText(let payload) = event.payload else {
                    return XCTFail("submission.text decoded to \(event.payload)")
                }
                // Whole and untouched: edge whitespace, a line break and Markdown characters.
                XCTAssertEqual(
                    payload.text,
                    "  What the person typed.\n**Literal** and unrendered 🧭  "
                )
                XCTAssertEqual(event.identity.submissionId, "s1")

            case .submissionAccepted:
                guard case .submissionAccepted(let payload) = event.payload else {
                    return XCTFail("submission.accepted decoded to \(event.payload)")
                }
                XCTAssertEqual(payload.disposition, .ran)

            case .turnProgress:
                guard case .turnProgress(let payload) = event.payload else {
                    return XCTFail("turn.progress decoded to \(event.payload)")
                }
                XCTAssertEqual(payload.activity, .tool)
                XCTAssertEqual(payload.toolName, "search")

            case .turnRecoveredAnswer:
                guard case .turnRecoveredAnswer(let payload) = event.payload else {
                    return XCTFail("turn.recovered_answer decoded to \(event.payload)")
                }
                // Carried by notices and recovered answers too, not only by `turn.final`.
                XCTAssertEqual(payload.truncated, true)

            case .controlAck:
                guard case .controlAck(let payload) = event.payload else {
                    return XCTFail("control.ack decoded to \(event.payload)")
                }
                XCTAssertEqual(payload.target, "turn")
                XCTAssertEqual(payload.accepted, true)
                XCTAssertEqual(payload.hadRunningTask, true)

            case .turnFinal:
                guard case .turnFinal(let payload) = event.payload else {
                    return XCTFail("turn.final decoded to \(event.payload)")
                }
                // `completion: "idle"` legitimately carries empty text.
                XCTAssertEqual(payload.completion, .idle)
                XCTAssertEqual(payload.text, "")
                XCTAssertEqual(payload.mergedSubmissionIds, ["s3"])

            case .turnCanceled:
                guard case .turnCanceled(let payload) = event.payload else {
                    return XCTFail("turn.canceled decoded to \(event.payload)")
                }
                XCTAssertEqual(payload.reason, .operatorAction)

            case .turnOutcomeUnknown:
                guard case .turnOutcomeUnknown(let payload) = event.payload else {
                    return XCTFail("turn.outcome_unknown decoded to \(event.payload)")
                }
                XCTAssertEqual(payload.reason, .turnReaped)

            default:
                break
            }
        }
    }

    func testFinalAndRecoveredAttachmentsDecodeTolerantly() throws {
        for kind in ["turn.final", "turn.recovered_answer"] {
            func attachments(_ suffix: String) throws -> [AttachmentDescriptor] {
                let json = """
                {"protocol":"\(ProtocolVersion.current)","eventId":"reply","seq":41,"kind":"\(kind)",
                 "identity":{"conversationId":"c-1","submissionId":"s-1"},
                 "payload":{"text":"reply","completion":"completed"\(suffix)}}
                """
                switch try ConversationEvent.decode(from: Data(json.utf8)).payload {
                case .turnFinal(let payload): return payload.attachments
                case .turnRecoveredAnswer(let payload): return payload.attachments
                default:
                    XCTFail("Expected reply payload for \(kind)")
                    return []
                }
            }

            XCTAssertTrue(try attachments("").isEmpty)
            XCTAssertTrue(try attachments(",\"attachments\":null").isEmpty)
            let descriptors = try attachments("""
                ,"attachments":[
                  {"attachmentId":"image","kind":"image","contentType":"image/png"},
                  {"attachmentId":"video","kind":"file","contentType":"video/mp4"},
                  {"attachmentId":"audio","kind":"file","contentType":"audio/mpeg"},
                  {"attachmentId":"pdf","kind":"file","contentType":"application/pdf","fileName":"report.pdf","byteSize":31},
                  {"attachmentId":"generic","kind":"file","contentType":"application/octet-stream"},
                  {"kind":"image"},
                  {"attachmentId":"future","kind":"new-kind"}
                ]
                """)
            XCTAssertEqual(descriptors.map(\.id), ["image", "video", "audio", "pdf", "generic", "future"])
            XCTAssertEqual(descriptors.map(\.presentation), [.image, .video, .audio, .file, .file, .file])
            XCTAssertEqual(descriptors.first { $0.id == "pdf" }?.fileName, "report.pdf")
            XCTAssertEqual(descriptors.first { $0.id == "pdf" }?.byteSize, 31)
            XCTAssertEqual(descriptors.last?.kind, "new-kind")
        }
    }

    func testOnlyATrueProactiveMarksAMessageTheAgentSentFirst() throws {
        let cases = [
            ("", false),
            (",\"proactive\":true", true),
            (",\"proactive\":false", false),
            (",\"proactive\":null", false),
            (",\"proactive\":\"yes\"", false)
        ]
        for (suffix, expected) in cases {
            let json = """
            {"protocol":"\(ProtocolVersion.current)","eventId":"e","seq":41,"kind":"turn.recovered_answer",
             "identity":{"conversationId":"c-1","submissionId":""},
             "payload":{"text":"by the way"\(suffix)}}
            """
            guard case .turnRecoveredAnswer(let payload) =
                try ConversationEvent.decode(from: Data(json.utf8)).payload else {
                return XCTFail("Expected a recovered answer")
            }
            XCTAssertEqual(payload.text, "by the way")
            XCTAssertEqual(payload.proactive, expected, suffix)
        }
    }

    func testReplayGapCarriesANullSeq() throws {
        let events = try ProtocolFixture.events("all-kinds")
        let gap = try XCTUnwrap(events.first { $0.kind == .conversationReplayGap })

        // The reason dedupe is on `eventId` rather than `seq`.
        XCTAssertNil(gap.seq)
        guard case .replayGap(let payload) = gap.payload else {
            return XCTFail("conversation.replay_gap decoded to \(gap.payload)")
        }
        XCTAssertEqual(payload.retainedFloorSeq, 10)
    }

    func testAnUnrecognisedKindDecodesRatherThanThrowing() throws {
        let events = try ProtocolFixture.events("all-kinds")
        let unknown = events.filter {
            if case .unknown = $0.kind { return true }
            return false
        }

        XCTAssertEqual(unknown.count, 1)
        XCTAssertEqual(
            unknown.first?.kind.rawValue,
            "turn.something_this_build_has_never_seen"
        )
        XCTAssertEqual(unknown.first?.isRenderedKind, false)
    }

    func testAnUnrecognisedEnumRawValueDecodesRatherThanThrowing() throws {
        let events = try ProtocolFixture.events("outcome-unknown-unrecognised-reason")
        let terminal = try XCTUnwrap(events.first { $0.kind == .turnOutcomeUnknown })

        guard case .turnOutcomeUnknown(let payload) = terminal.payload else {
            return XCTFail("turn.outcome_unknown decoded to \(terminal.payload)")
        }
        XCTAssertEqual(
            payload.reason,
            .unrecognized("a_reason_this_build_has_never_seen"),
            "an unknown reason must not fall through to a recognised case"
        )
    }

    func testCancelReasonUnknownIsNotTheSameAsUnrecognised() {
        // `unknown` is a real value on the wire. Collapsing it into the fallback would make "the
        // server said unknown" and "this build has not heard of this" indistinguishable.
        XCTAssertEqual(CancelReason(rawValue: "unknown"), .unknown)
        XCTAssertEqual(CancelReason(rawValue: "brand-new"), .unrecognized("brand-new"))
        XCTAssertNotEqual(CancelReason.unknown, CancelReason.unrecognized("unknown"))
    }

    func testCancelReasonKnowsWhatThisClientInitiated() {
        XCTAssertTrue(CancelReason.user.wasInitiatedHere)
        for reason in [CancelReason.operatorAction, .bridge, .unknown, .unrecognized("x")] {
            XCTAssertFalse(reason.wasInitiatedHere)
        }
    }

    // MARK: - submission.text

    private func submissionText(payload: String) throws -> ConversationEvent {
        try ConversationEvent.decode(
            from: Data(
                (#"{"protocol":"fleet.conversation.v1","eventId":"e1","seq":7,"#
                    + #""kind":"submission.text","identity":{"submissionId":"durable-1"},"#
                    + #""payload":"# + payload + "}").utf8
            )
        )
    }

    func testSubmissionTextReadsItsAttachmentsAndIgnoresWhatItDoesNotKnow() throws {
        // Attachment descriptors ride on the same payload when there are any. The text beside
        // them still decodes, exactly, and a field this build has never heard of costs nothing.
        let event = try submissionText(
            payload: #"{"text":"with a photo","attachments":[{"attachmentId":"a1","kind":"image"}],"later":true}"#
        )

        XCTAssertEqual(event.kind, .submissionText)
        XCTAssertEqual(event.seq, 7)
        XCTAssertEqual(
            event.payload,
            .submissionText(
                SubmissionTextPayload(
                    text: "with a photo",
                    attachments: [AttachmentDescriptor(attachmentId: "a1")]
                )
            )
        )
    }

    func testADescriptorThatDoesNotSayItsKindIsNotTakenForAnImage() throws {
        let event = try submissionText(
            payload: #"{"text":"with a file","attachments":[{"attachmentId":"a1"}]}"#
        )

        guard case .submissionText(let payload) = event.payload else {
            return XCTFail("expected a submission.text payload")
        }
        XCTAssertEqual(payload.attachments.map(\.isImage), [false])
    }

    func testValidEmptySubmissionTextIsNotMissingText() throws {
        XCTAssertEqual(
            try submissionText(payload: #"{"text":""}"#).payload,
            .submissionText(SubmissionTextPayload(text: ""))
        )
    }

    func testSubmissionTextWithoutAStringDecodesAsMissingRatherThanThrowing() throws {
        // One malformed event must not cost the rest of a catch-up page, and must not become an
        // empty message either: the machine sees `nil` and ignores it.
        for payload in [#"{}"#, #"{"text":null}"#, #"{"text":42}"#, #"{"text":["a"]}"#, #""text""#] {
            XCTAssertEqual(
                try submissionText(payload: payload).payload,
                .submissionText(SubmissionTextPayload(text: nil)),
                payload
            )
        }
    }

    func testAMissingPayloadDecodesRatherThanThrowing() throws {
        let json = Data(
            #"{"protocol":"fleet.conversation.v1","eventId":"e1","seq":1,"kind":"turn.started"}"#
                .utf8
        )
        let event = try ConversationEvent.decode(from: json)

        XCTAssertEqual(event.kind, .turnStarted)
        XCTAssertNil(event.identity.submissionId)
    }

    func testAnAbsentFieldAndAnExplicitNullAreTheSame() throws {
        let absent = Data(
            #"{"protocol":"fleet.conversation.v1","eventId":"a","kind":"turn.started"}"#.utf8
        )
        let explicit = Data(
            #"{"protocol":"fleet.conversation.v1","eventId":"a","seq":null,"kind":"turn.started"}"#
                .utf8
        )

        XCTAssertEqual(
            try ConversationEvent.decode(from: absent).seq,
            try ConversationEvent.decode(from: explicit).seq
        )
    }

    func testProtocolVersionIsComparedOrdinally() {
        XCTAssertTrue(ProtocolVersion.isSupported("fleet.conversation.v1"))
        XCTAssertFalse(ProtocolVersion.isSupported(nil))
        XCTAssertFalse(ProtocolVersion.isSupported(""))
        XCTAssertFalse(ProtocolVersion.isSupported("fleet.conversation.v2"))
        XCTAssertFalse(ProtocolVersion.isSupported("Fleet.Conversation.v1"))
    }
}

extension ConversationEvent {
    /// Reads through to the kind, so the assertion above says what it means.
    var isRenderedKind: Bool { kind.isRendered }
}
