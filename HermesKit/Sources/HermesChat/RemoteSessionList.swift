import Foundation
import HermesAPI

#if !os(Linux)
    import Observation
#endif

/// The session endpoints of a Hermes instance: list, read, create, rename, delete and chat.
/// `HermesClient` conforms; tests provide a fake.
public protocol SessionListing: Sendable {
    func listSessions(limit: Int, offset: Int) async throws -> SessionPage
    func listSessionMessages(sessionID: String, limit: Int, offset: Int) async throws -> SessionMessagesPage
    func streamSessionChat(
        sessionID: String, message: String, images: [ImageAttachment]
    ) async -> AsyncThrowingStream<SessionChatEvent, any Error>
    func forkSession(sessionID: String) async throws -> RemoteSession
    func createSession() async throws -> RemoteSession
    func renameSession(sessionID: String, title: String) async throws -> RemoteSession
    func deleteSession(sessionID: String) async throws
    func getSession(sessionID: String) async throws -> RemoteSession
}

extension HermesClient: SessionListing {}

/// The sessions stored on the Hermes instance: every conversation of the app.
///
/// Pages are requested with an offset. The instance back-fills pinned sessions past the limit, so the
/// offset counts only the unpinned rows received; counting every row would skip some of them.
///
/// `@Observable` is applied on Apple platforms only: the Observation library does not link with the
/// Linux toolchain used to run the tests.
@MainActor
#if !os(Linux)
    @Observable
#endif
public final class RemoteSessionList {
    public enum State: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case failed(HermesAPIError)
    }

    /// Page size requested from the instance.
    public static let pageSize = 50

    public private(set) var sessions: [RemoteSession] = []
    public private(set) var state: State = .idle
    public private(set) var hasMore = false

    private let source: any SessionListing
    /// Sessions fetched by id because the loaded pages did not hold them (see `fetchMissing(_:)`).
    private var fetchedSessions: [String: RemoteSession] = [:]
    /// Ids the instance answered `404` for.
    private var orphanIDs: Set<String> = []
    private var fetchingIDs: Set<String> = []
    /// The start of the first reply of the sessions asked for (see `loadReplyPreview(of:)`).
    private var replyPreviews: [String: String] = [:]
    private var loadingPreviews: Set<String> = []
    private let storedImages: StoredImageLoader?
    private let sidecar: (any TurnStreaming)?
    /// Number of unpinned rows received so far, which is the offset of the next page.
    private var windowOffset = 0

    /// `storedImages` gets back the images stored messages name, through the sidecar. `nil` without one:
    /// transcripts then show those images as not available. `sidecar` is the sidecar's stream endpoints:
    /// transcripts send through it and attach to turns already running; `nil` without a sidecar.
    public init(
        source: any SessionListing, storedImages: StoredImageLoader? = nil, sidecar: (any TurnStreaming)? = nil
    ) {
        self.source = source
        self.storedImages = storedImages
        self.sidecar = sidecar
    }

    public var isLoading: Bool {
        state == .loading
    }

    /// The sessions, most recent activity first: the last activity of a session, or its start time when
    /// that is missing. Sessions without any date go last. Ties are broken by id, so the order is stable.
    /// A Run shows once, as its most recent session (see `ScheduledTask.collapsing(_:)`).
    public var recentFirst: [RemoteSession] {
        Self.recentFirst(ScheduledTask.collapsing(sessions))
    }

    /// The most recent loaded session of the Run `sessionID` belongs to, or `sessionID` itself when it is
    /// not a Run or has no newer session loaded: a tapped notification names the cron run, and opening it
    /// again after an answer should show the fork that holds the answer.
    public func latestSessionID(ofRun sessionID: String) -> String {
        let known = sessions + fetchedSessions.values.filter { fetched in !sessions.contains { $0.id == fetched.id } }
        return ScheduledTask.latestSession(of: sessionID, in: known)?.id ?? sessionID
    }

    /// The known sessions with these ids, most recent activity first: from the loaded pages, or fetched one
    /// by one with `fetchMissing(_:)`. Ids not known yet, and orphans (sessions gone from the instance), are
    /// left out.
    public func sessions(withIDs ids: [String]) -> [RemoteSession] {
        let wanted = Set(ids)
        var found = sessions.filter { wanted.contains($0.id) }
        let listed = Set(found.map(\.id))
        found += wanted.subtracting(listed).compactMap { fetchedSessions[$0] }
        return Self.recentFirst(found)
    }

    /// How many characters of a Run's reply a row shows at most.
    static let replyPreviewLength = 200

    /// The start of the first reply in a session, once `loadReplyPreview(of:)` read it: what a Run said. The
    /// list itself only has the session's first user message, which for a Run is the instance's prompt.
    public func replyPreview(of sessionID: String) -> String? {
        replyPreviews[sessionID]
    }

    /// Reads the start of the first reply of a session, once: one request, for the row of a Run. Nothing is
    /// kept when the session has no reply or cannot be read; it is then asked again next time.
    public func loadReplyPreview(of sessionID: String) async {
        guard replyPreviews[sessionID] == nil, !loadingPreviews.contains(sessionID) else { return }
        loadingPreviews.insert(sessionID)
        defer { loadingPreviews.remove(sessionID) }
        guard let page = try? await source.listSessionMessages(sessionID: sessionID, limit: 50, offset: 0) else {
            return
        }
        let reply = page.messages.lazy
            .filter { $0.role == "assistant" }
            .compactMap { ($0.displayContent ?? $0.content)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let reply else { return }
        let oneLine = reply.split(whereSeparator: \.isNewline).joined(separator: " ")
        replyPreviews[sessionID] = String(oneLine.prefix(Self.replyPreviewLength))
    }

    /// `true` when every one of these ids is known or an orphan: nothing is left to fetch.
    public func knowsAll(_ ids: [String]) -> Bool {
        ids.allSatisfy { isKnown($0) || orphanIDs.contains($0) }
    }

    /// Fetches, one request each, the sessions with these ids that the loaded pages do not hold. A session the
    /// instance no longer has (`404`) is an orphan and is not asked for again; other failures are retried on
    /// the next call.
    public func fetchMissing(_ ids: [String]) async {
        let missing = Set(ids).filter { !isKnown($0) && !orphanIDs.contains($0) && !fetchingIDs.contains($0) }
        guard !missing.isEmpty else { return }
        fetchingIDs.formUnion(missing)
        defer { fetchingIDs.subtract(missing) }
        let source = source
        let results = await withTaskGroup(of: (String, FetchResult).self) { group in
            for id in missing {
                group.addTask {
                    do {
                        return (id, .found(try await source.getSession(sessionID: id)))
                    } catch let error as HermesAPIError where error == .notFound {
                        return (id, .gone)
                    } catch {
                        return (id, .failed)
                    }
                }
            }
            var results: [(String, FetchResult)] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        for (id, result) in results {
            switch result {
            case .found(let session):
                fetchedSessions[id] = session
            case .gone:
                orphanIDs.insert(id)
            case .failed:
                break
            }
        }
    }

    private enum FetchResult: Sendable {
        case found(RemoteSession)
        case gone
        case failed
    }

    private func isKnown(_ id: String) -> Bool {
        fetchedSessions[id] != nil || sessions.contains { $0.id == id }
    }

    private static func recentFirst(_ sessions: [RemoteSession]) -> [RemoteSession] {
        sessions.sorted { lhs, rhs in
            switch (lhs.lastActive ?? lhs.startedAt, rhs.lastActive ?? rhs.startedAt) {
            case let (left?, right?) where left != right:
                left > right
            case (_?, nil):
                true
            case (nil, _?):
                false
            default:
                lhs.id < rhs.id
            }
        }
    }

    /// Loads the first page and replaces the list. Ignored while a request is running.
    public func reload() async {
        guard !isLoading else { return }
        state = .loading
        do {
            let page = try await source.listSessions(limit: Self.pageSize, offset: 0)
            sessions = page.sessions
            windowOffset = page.sessions.filter { !$0.pinned }.count
            hasMore = page.hasMore
            state = .loaded
        } catch is CancellationError {
            state = .idle
        } catch {
            state = .failed(HermesAPIError.from(error))
        }
    }

    /// Appends the next page, if the instance reported one. Sessions already listed are not repeated.
    public func loadNextPage() async {
        guard hasMore, !isLoading else { return }
        state = .loading
        do {
            let page = try await source.listSessions(limit: Self.pageSize, offset: windowOffset)
            let known = Set(sessions.map(\.id))
            sessions += page.sessions.filter { !known.contains($0.id) }
            windowOffset += page.sessions.filter { !$0.pinned }.count
            hasMore = page.hasMore
            state = .loaded
        } catch is CancellationError {
            state = .loaded
        } catch {
            state = .failed(HermesAPIError.from(error))
        }
    }

    /// Creates an empty session on the instance and puts it at the top of the list.
    public func create() async throws -> RemoteSession {
        let session = try await source.createSession()
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        return session
    }

    /// Renames a session on the instance, then updates its row. A blank title is ignored.
    public func rename(_ sessionID: String, to title: String) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let renamed = try await source.renameSession(sessionID: sessionID, title: trimmed)
        replace(sessionID, with: renamed)
    }

    /// Deletes a session on the instance, then removes its row.
    public func delete(_ sessionID: String) async throws {
        try await source.deleteSession(sessionID: sessionID)
        sessions.removeAll { $0.id == sessionID }
        fetchedSessions[sessionID] = nil
    }

    /// The messages of one session, loaded on demand by the conversation screen. When the transcript moves
    /// to a fork to accept a message, the fork takes the original's row.
    public func transcript(for session: RemoteSession) -> RemoteTranscript {
        let transcript = RemoteTranscript(
            sessionID: session.id,
            title: session.title,
            source: source,
            acceptsMessages: session.acceptsAPIMessages,
            hidesCronPrompt: ScheduledTask.isRun(session, in: sessions + [session]),
            storedImages: storedImages,
            sidecar: sidecar
        )
        transcript.onFork = { [weak self] fork in
            self?.replace(session.id, with: fork.filling(forkOf: session))
        }
        return transcript
    }

    /// Puts `session` in place of the row with id `originalID`, or at the top if that row is gone.
    func replace(_ originalID: String, with session: RemoteSession) {
        fetchedSessions[originalID] = nil
        fetchedSessions[session.id] = nil
        sessions.removeAll { $0.id == session.id && $0.id != originalID }
        if let index = sessions.firstIndex(where: { $0.id == originalID }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
    }
}
