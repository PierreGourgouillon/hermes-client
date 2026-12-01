import Foundation
import Testing

@testable import HermesAPI

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A scripted reply for `ScheduledTasksURLProtocol`.
struct ScheduledTasksReply: Sendable {
    var status = 200
    var body = Data()
    var failure: URLError?
}

/// Intercepts the requests of the scheduled tasks suite only. It has its own state, so that it does not race
/// with the suites that use the other URL protocols.
final class ScheduledTasksURLProtocol: URLProtocol {
    nonisolated(unsafe) static var responder: (@Sendable (URLRequest) -> ScheduledTasksReply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []

    static func reset() {
        responder = nil
        requests = []
        bodies = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.readBody(request))
        let reply = Self.responder?(request) ?? ScheduledTasksReply(status: 500)
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// On Darwin, URLSession hands the body to a URLProtocol as a stream, not as `httpBody`.
    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

@Suite("SidecarClient scheduled tasks", .serialized)
struct SidecarScheduledTasksTests {
    private static let task = #"""
        {
          "id": "a1b2c3d4e5f6", "name": "Morning mail", "prompt": "Summarise my mail.",
          "schedule": { "kind": "cron", "expr": "0 8 * * *", "minutes": null, "display": "0 8 * * *" },
          "paused": false, "next_run_at": "2026-12-02T08:00:00.250000+01:00",
          "runs": [
            { "conversation_id": "local-run2", "ended_at": "2026-12-01T07:00:42Z", "outcome": "replied" },
            { "conversation_id": "local-run1", "ended_at": "2026-11-30T07:00:40Z", "outcome": "no_reply" }
          ],
          "added_later": true
        }
        """#

    init() {
        ScheduledTasksURLProtocol.reset()
    }

    private func makeSidecar() -> SidecarClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScheduledTasksURLProtocol.self]
        let base = URL(string: "https://hermes.example.test/sidecar") ?? URL(filePath: "/")
        return SidecarClient(
            configuration: HermesClientConfiguration(baseURL: base, apiKey: "test-key-123"),
            session: URLSession(configuration: config)
        )
    }

    private static func errorBody(_ code: String, _ message: String = "message") -> Data {
        Data(#"{"error":{"code":"\#(code)","message":"\#(message)"}}"#.utf8)
    }

    private func onlyRequest() throws -> URLRequest {
        #expect(ScheduledTasksURLProtocol.requests.count == 1)
        return try #require(ScheduledTasksURLProtocol.requests.first)
    }

    @Test("the paths are under /scheduled-tasks")
    func paths() {
        #expect(SidecarPaths.scheduledTasks == "/scheduled-tasks")
        #expect(SidecarPaths.scheduledTask("ab12") == "/scheduled-tasks/ab12")
        #expect(SidecarPaths.scheduledTaskPause("ab12") == "/scheduled-tasks/ab12/pause")
        #expect(SidecarPaths.scheduledTaskResume("ab12") == "/scheduled-tasks/ab12/resume")
    }

    @Test("listing is an authenticated GET that decodes the tasks, their schedule and their Runs")
    func list() async throws {
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(body: Data("[\(Self.task)]".utf8)) }

        let tasks = try await makeSidecar().listScheduledTasks()

        let request = try onlyRequest()
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://hermes.example.test/sidecar/scheduled-tasks")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-123")
        let task = try #require(tasks.first)
        #expect(tasks.count == 1)
        #expect(task.id == "a1b2c3d4e5f6")
        #expect(task.name == "Morning mail")
        #expect(task.prompt == "Summarise my mail.")
        #expect(task.schedule == TaskSchedule(kind: "cron", expr: "0 8 * * *", display: "0 8 * * *"))
        #expect(!task.paused)
        #expect(task.nextRunAt == Date(timeIntervalSince1970: 1_796_194_800.25))
        #expect(task.runs.map(\.conversationID) == ["local-run2", "local-run1"])
        #expect(task.runs.map(\.outcome) == [.replied, .noReply])
        #expect(task.runs.first?.endedAt == Date(timeIntervalSince1970: 1_796_108_442))
    }

    @Test("a task with only an id decodes, and an unknown outcome reads as no reply")
    func sparse() async throws {
        let body = #"[{"id":"x","runs":[{"conversation_id":"r","outcome":"failed"}]}]"#
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(body: Data(body.utf8)) }

        let task = try #require(try await makeSidecar().listScheduledTasks().first)

        #expect(task == RecurringTask(id: "x", name: "", runs: [TaskRun(conversationID: "r", outcome: .noReply)]))
    }

    @Test("a sidecar without push answers 503 push_not_configured, an older one 404 without a code")
    func unavailable() async {
        ScheduledTasksURLProtocol.responder = { _ in
            ScheduledTasksReply(status: 503, body: Self.errorBody("push_not_configured"))
        }
        await #expect(throws: ScheduledTaskError.pushNotConfigured) {
            _ = try await makeSidecar().listScheduledTasks()
        }
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(status: 404) }
        await #expect(throws: ScheduledTaskError.sidecarTooOld) {
            _ = try await makeSidecar().listScheduledTasks()
        }
    }

    @Test("other failures are API errors: the key, the server, the network, a body that is not the contract")
    func failures() async {
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(status: 401) }
        await #expect(throws: ScheduledTaskError.api(.unauthorized)) { _ = try await makeSidecar().listScheduledTasks() }
        ScheduledTasksURLProtocol.responder = { _ in
            ScheduledTasksReply(status: 502, body: Self.errorBody("hermes_unavailable"))
        }
        await #expect(throws: ScheduledTaskError.api(.http(status: 502))) {
            _ = try await makeSidecar().listScheduledTasks()
        }
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(failure: URLError(.notConnectedToInternet)) }
        await #expect(throws: ScheduledTaskError.api(.network)) { _ = try await makeSidecar().listScheduledTasks() }
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(body: Data("{}".utf8)) }
        await #expect(throws: ScheduledTaskError.api(.invalidResponse)) {
            _ = try await makeSidecar().listScheduledTasks()
        }
    }

    @Test("modifying is a JSON PATCH that sends only the fields to change")
    func modify() async throws {
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(body: Data(Self.task.utf8)) }

        let task = try await makeSidecar().modifyScheduledTask(taskID: "a1b2c3d4e5f6", name: "Mail digest", schedule: "every 2h")

        let request = try onlyRequest()
        #expect(request.httpMethod == "PATCH")
        #expect(request.url?.absoluteString == "https://hermes.example.test/sidecar/scheduled-tasks/a1b2c3d4e5f6")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(ScheduledTasksURLProtocol.bodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["name": "Mail digest", "schedule": "every 2h"])
        #expect(task.id == "a1b2c3d4e5f6")
    }

    @Test("a change the instance refuses carries its message; a task that is gone is not found")
    func modifyRefused() async {
        ScheduledTasksURLProtocol.responder = { _ in
            ScheduledTasksReply(status: 422, body: Self.errorBody("scheduled_task_rejected", "Invalid schedule 'x'"))
        }
        await #expect(throws: ScheduledTaskError.rejected("Invalid schedule 'x'")) {
            _ = try await makeSidecar().modifyScheduledTask(taskID: "t", schedule: "x")
        }
        ScheduledTasksURLProtocol.responder = { _ in
            ScheduledTasksReply(status: 404, body: Self.errorBody("scheduled_task_not_found"))
        }
        await #expect(throws: ScheduledTaskError.taskNotFound) {
            _ = try await makeSidecar().modifyScheduledTask(taskID: "t", name: "x")
        }
    }

    @Test("pausing and resuming are POSTs without a body that answer with the task")
    func pauseResume() async throws {
        ScheduledTasksURLProtocol.responder = { _ in ScheduledTasksReply(body: Data(Self.task.utf8)) }
        let sidecar = makeSidecar()

        _ = try await sidecar.pauseScheduledTask(taskID: "t1")
        _ = try await sidecar.resumeScheduledTask(taskID: "t1")

        let requests = ScheduledTasksURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["POST", "POST"])
        #expect(requests.map { $0.url?.path } == ["/sidecar/scheduled-tasks/t1/pause", "/sidecar/scheduled-tasks/t1/resume"])
        let sentBodies = ScheduledTasksURLProtocol.bodies.filter { !$0.isEmpty }
        #expect(sentBodies.isEmpty)
    }

    @Test("deleting is a DELETE that says what happened to the Runs")
    func delete() async throws {
        ScheduledTasksURLProtocol.responder = { _ in
            ScheduledTasksReply(body: Data(#"{"runs_deleted":3,"runs_not_deleted":1}"#.utf8))
        }

        let deletion = try await makeSidecar().deleteScheduledTask(taskID: "t1")

        let request = try onlyRequest()
        #expect(request.httpMethod == "DELETE")
        #expect(deletion == ScheduledTaskDeletion(runsDeleted: 3, runsNotDeleted: 1))
    }

    @Test("an id that cannot be a path segment names no task, and no request is sent")
    func badID() async {
        for id in ["", "a/b"] {
            await #expect(throws: ScheduledTaskError.taskNotFound) {
                _ = try await makeSidecar().deleteScheduledTask(taskID: id)
            }
        }
        #expect(ScheduledTasksURLProtocol.requests.isEmpty)
    }
}
