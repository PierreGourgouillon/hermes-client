import Foundation
import HermesAPI
import Testing

@testable import HermesChat

/// One scripted stream: its events, then the error it finishes with, if any.
struct ScriptedStream: Sendable {
    var events: [SessionChatEvent] = []
    var failure: (any Error & Sendable)?

    func make() -> AsyncThrowingStream<SessionChatEvent, any Error> {
        AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            if let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
    }
}

/// A sidecar whose answers are scripted in order: each status check takes the next status (the last one
/// repeats), each attach the next stream (the last one repeats). Records the calls it receives.
actor ScriptedTurnStreamer: TurnStreaming {
    private var statuses: [Result<SidecarStreamStatus, HermesAPIError>]
    private let reply: ScriptedStream
    private var attaches: [ScriptedStream]
    private(set) var statusRequests = 0
    private(set) var attached = 0
    private(set) var sent: [String] = []

    init(
        statuses: [Result<SidecarStreamStatus, HermesAPIError>],
        reply: ScriptedStream,
        attaches: [ScriptedStream] = []
    ) {
        self.statuses = statuses
        self.reply = reply
        self.attaches = attaches
    }

    func setStatuses(_ statuses: [Result<SidecarStreamStatus, HermesAPIError>]) {
        self.statuses = statuses
    }

    func activeStreamStatus(sessionID: String) async throws -> SidecarStreamStatus {
        statusRequests += 1
        let next = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        return try next.get()
    }

    func streamChat(
        sessionID: String, message: String, images: [ImageAttachment]
    ) -> AsyncThrowingStream<SessionChatEvent, any Error> {
        sent.append(message)
        return reply.make()
    }

    func attachStream(sessionID: String) -> AsyncThrowingStream<SessionChatEvent, any Error> {
        attached += 1
        let next = attaches.count > 1 ? attaches.removeFirst() : (attaches.first ?? ScriptedStream())
        return next.make()
    }
}

/// The stored messages of the session, which a test changes as the turn goes on server side.
actor StoredTurnSource: SessionListing {
    private var messages: [SessionMessage]
    private let directReply: ScriptedStream
    private(set) var pageRequests = 0

    init(messages: [SessionMessage], directReply: ScriptedStream = ScriptedStream()) {
        self.messages = messages
        self.directReply = directReply
    }

    func setMessages(_ messages: [SessionMessage]) {
        self.messages = messages
    }

    func forkSession(sessionID: String) async throws -> RemoteSession {
        throw HermesAPIError.notFound
    }

    func listSessions(limit: Int, offset: Int) async throws -> SessionPage {
        SessionPage(sessions: [RemoteSession(id: "s1", source: "api_server")], hasMore: false)
    }

    func listSessionMessages(sessionID: String, limit: Int, offset: Int) async throws -> SessionMessagesPage {
        pageRequests += 1
        return SessionMessagesPage(sessionID: sessionID, messages: messages, hasMore: false)
    }

    func streamSessionChat(
        sessionID: String, message: String, images: [ImageAttachment]
    ) -> AsyncThrowingStream<SessionChatEvent, any Error> {
        directReply.make()
    }
}

@MainActor
@Suite("RemoteTranscript recovery after a dropped stream")
struct RemoteTranscriptRecoveryTests {
    private static let running = Result<SidecarStreamStatus, HermesAPIError>.success(
        SidecarStreamStatus(isActive: true, messageID: "msg_1", startedAt: "2026-11-29T17:13:11Z")
    )
    private static let idle = Result<SidecarStreamStatus, HermesAPIError>.success(SidecarStreamStatus(isActive: false))
    /// What the stream of a reply gets when iOS suspends the app: the sidecar had answered, then the socket died.
    private static let dropped = ChatStreamError.interrupted(.network)

    private static let finishedTurn = [
        SessionMessage(id: "m1", role: "user", content: "Hi"),
        SessionMessage(id: "m2", role: "assistant", content: "Full reply"),
    ]

    private func makeTranscript(
        source: StoredTurnSource = StoredTurnSource(messages: []),
        sidecar: ScriptedTurnStreamer?
    ) -> RemoteTranscript {
        RemoteTranscript(
            sessionID: "s1", title: nil, source: source, sidecar: sidecar, statusRetryDelays: [.zero, .zero]
        )
    }

    // MARK: Dropped during the turn

    @Test("a stream dropped while the turn runs attaches again and replays the reply in place, without an error")
    func droppedWhileRunning() async {
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(events: [.delta("Hal")], failure: Self.dropped),
            attaches: [ScriptedStream(events: [.delta("Half"), .delta(" way"), .completed("Full reply")])]
        )
        let transcript = makeTranscript(sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == nil)
        #expect(await sidecar.statusRequests == 1)
        #expect(await sidecar.attached == 1)
        // The replay starts from the beginning of the turn: the partial "Hal" is not kept in front of it.
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
        #expect(!transcript.isSending)
    }

    @Test("an attached stream that drops again attaches once more")
    func droppedTwice() async {
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(failure: Self.dropped),
            attaches: [
                ScriptedStream(events: [.delta("Ha")], failure: Self.dropped),
                ScriptedStream(events: [.completed("Full reply")]),
            ]
        )
        let transcript = makeTranscript(sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == nil)
        #expect(await sidecar.attached == 2)
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
    }

    @Test("a connection that keeps dropping stops attaching and reports the error")
    func keepsDropping() async {
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(failure: Self.dropped),
            attaches: [ScriptedStream(failure: Self.dropped)]
        )
        let transcript = makeTranscript(sidecar: sidecar)

        await transcript.send("Hi")

        #expect(await sidecar.attached == RemoteTranscript.maxReattachments)
        #expect(transcript.sendError == HermesAPIError.network.errorDescription)
        #expect(!transcript.isSending)
    }

    // MARK: Turn ended in the background

    @Test("a stream dropped after the turn ended reloads the stored reply instead of showing an error")
    func turnEndedInBackground() async {
        let source = StoredTurnSource(messages: Self.finishedTurn)
        let sidecar = ScriptedTurnStreamer(statuses: [Self.idle], reply: ScriptedStream(failure: Self.dropped))
        let transcript = makeTranscript(source: source, sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == nil)
        #expect(await sidecar.attached == 0)
        #expect(await source.pageRequests == 1)
        // The stored messages replace the local lines of the turn: no duplicate.
        #expect(transcript.lines.map(\.id) == ["m1", "m2"])
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
        #expect(!transcript.isSending)
    }

    @Test("a message whose request failed before the sidecar answered keeps its error when no turn runs")
    func notAcceptedKeepsError() async {
        let source = StoredTurnSource(messages: [])
        let sidecar = ScriptedTurnStreamer(statuses: [Self.idle], reply: ScriptedStream(failure: HermesAPIError.network))
        let transcript = makeTranscript(source: source, sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == HermesAPIError.network.errorDescription)
        #expect(await source.pageRequests == 0)
        // The message may never have reached the sidecar: it stays, so that it can be sent again.
        #expect(transcript.lines.map(\.text) == ["Hi"])
    }

    @Test("a request that failed before the sidecar answered still attaches when the turn turns out to run")
    func notAcceptedButRunning() async {
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(failure: HermesAPIError.timeout),
            attaches: [ScriptedStream(events: [.completed("Full reply")])]
        )
        let transcript = makeTranscript(sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == nil)
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
    }

    // MARK: 404 stream_not_active

    @Test("a turn that ends between the status check and the attach reloads the stored reply")
    func notActiveAfterDrop() async {
        let source = StoredTurnSource(messages: Self.finishedTurn)
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(events: [.delta("Hal")], failure: Self.dropped),
            attaches: [ScriptedStream(failure: ChatStreamError.notActive)]
        )
        let transcript = makeTranscript(source: source, sidecar: sidecar)

        await transcript.send("Hi")

        #expect(transcript.sendError == nil)
        #expect(await sidecar.attached == 1)
        #expect(transcript.lines.map(\.id) == ["m1", "m2"])
    }

    @Test("opening a session whose turn ends before the attach shows the stored reply, not an error")
    func notActiveOnOpen() async {
        let source = StoredTurnSource(messages: Self.finishedTurn)
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.running],
            reply: ScriptedStream(),
            attaches: [ScriptedStream(failure: ChatStreamError.notActive)]
        )
        let transcript = makeTranscript(source: source, sidecar: sidecar)

        await transcript.load()
        await waitUntilAttachEnds(transcript)

        #expect(transcript.sendError == nil)
        #expect(transcript.state == .loaded)
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
        #expect(!transcript.isSending)
    }

    // MARK: Network not back yet

    @Test("a status check that fails at first is tried again, then the turn is attached to")
    func networkBackOnRetry() async {
        let sidecar = ScriptedTurnStreamer(
            statuses: [.failure(.network), .failure(.timeout), Self.running],
            reply: ScriptedStream(failure: Self.dropped),
            attaches: [ScriptedStream(events: [.completed("Full reply")])]
        )
        let transcript = makeTranscript(sidecar: sidecar)

        await transcript.send("Hi")

        #expect(await sidecar.statusRequests == 3)
        #expect(transcript.sendError == nil)
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
    }

    @Test("Cannot connect shows only once every status check failed, and the foreground return then catches up")
    func networkStillDown() async {
        let source = StoredTurnSource(messages: [SessionMessage(id: "m1", role: "user", content: "Hi")])
        let sidecar = ScriptedTurnStreamer(
            statuses: [.failure(.network)],
            reply: ScriptedStream(events: [.delta("Hal")], failure: Self.dropped)
        )
        let transcript = makeTranscript(source: source, sidecar: sidecar)

        await transcript.send("Hi")

        #expect(await sidecar.statusRequests == 3)
        #expect(transcript.sendError == HermesAPIError.network.errorDescription)
        #expect(transcript.needsRefresh)

        // The network is back and the turn ended meanwhile.
        await sidecar.setStatuses([Self.idle])
        await source.setMessages(Self.finishedTurn)
        await transcript.resumeAfterForeground()

        #expect(transcript.sendError == nil)
        #expect(!transcript.needsRefresh)
        #expect(transcript.lines.map(\.id) == ["m1", "m2"])
    }

    // MARK: Foreground

    @Test("returning to the foreground attaches to a turn that started meanwhile")
    func foregroundAttaches() async {
        let source = StoredTurnSource(messages: [SessionMessage(id: "m1", role: "user", content: "Hi")])
        let sidecar = ScriptedTurnStreamer(
            statuses: [Self.idle],
            reply: ScriptedStream(),
            attaches: [ScriptedStream(events: [.completed("Full reply")])]
        )
        let transcript = makeTranscript(source: source, sidecar: sidecar)
        await transcript.load()
        #expect(await sidecar.attached == 0)

        await sidecar.setStatuses([Self.running])
        await transcript.resumeAfterForeground()
        await waitUntilAttachEnds(transcript)

        #expect(await sidecar.attached == 1)
        #expect(transcript.lines.map(\.text) == ["Hi", "Full reply"])
    }

    // MARK: Without a sidecar

    @Test("without a sidecar a dropped stream reports the error as before")
    func noSidecar() async {
        let source = StoredTurnSource(messages: [], directReply: ScriptedStream(failure: Self.dropped))
        let transcript = makeTranscript(source: source, sidecar: nil)

        await transcript.send("Hi")

        #expect(transcript.sendError == HermesAPIError.network.errorDescription)
        #expect(await source.pageRequests == 0)
    }
}
