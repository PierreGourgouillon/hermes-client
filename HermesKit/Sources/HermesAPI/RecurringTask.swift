import Foundation

/// A recurring Scheduled Task of the instance (a Hermes cron job that runs more than once), with its Runs, as
/// the sidecar lists it (`GET {sidecar}/scheduled-tasks`). See `GLOSSARY.md`. Unknown fields are ignored.
public struct RecurringTask: Sendable, Equatable, Identifiable, Decodable {
    /// The instance's id for the task.
    public let id: String
    public let name: String
    /// What the agent is asked to do on each Run, as the instance stores it.
    public let prompt: String
    public let schedule: TaskSchedule
    /// A paused task keeps its Runs and makes no new one until it is resumed.
    public let paused: Bool
    /// `nil` for a paused task, or when the instance does not say.
    public let nextRunAt: Date?
    /// The Runs the sidecar saw end, most recent first.
    public let runs: [TaskRun]

    public init(
        id: String, name: String, prompt: String = "", schedule: TaskSchedule = TaskSchedule(kind: "cron"),
        paused: Bool = false, nextRunAt: Date? = nil, runs: [TaskRun] = []
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.paused = paused
        self.nextRunAt = nextRunAt
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, prompt, schedule, paused, runs
        case nextRunAt = "next_run_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        schedule = try container.decodeIfPresent(TaskSchedule.self, forKey: .schedule) ?? TaskSchedule(kind: "cron")
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        nextRunAt = try container.decodeIfPresent(String.self, forKey: .nextRunAt).flatMap(TaskDate.parse)
        runs = try container.decodeIfPresent([TaskRun].self, forKey: .runs) ?? []
    }

    /// The same task with other Runs.
    public func with(runs: [TaskRun]) -> RecurringTask {
        RecurringTask(
            id: id, name: name, prompt: prompt, schedule: schedule, paused: paused, nextRunAt: nextRunAt, runs: runs
        )
    }
}

/// When a task runs, as the instance stores it.
public struct TaskSchedule: Sendable, Equatable, Decodable {
    /// `cron` or `interval`.
    public let kind: String
    /// The cron expression, for the kind `cron`.
    public let expr: String?
    /// The interval in minutes, for the kind `interval`.
    public let minutes: Int?
    /// The schedule as the instance words it.
    public let display: String?

    public init(kind: String, expr: String? = nil, minutes: Int? = nil, display: String? = nil) {
        self.kind = kind
        self.expr = expr
        self.minutes = minutes
        self.display = display
    }
}

/// One execution of a Scheduled Task. Its messages are in its conversation, on the instance.
public struct TaskRun: Sendable, Equatable, Identifiable, Decodable {
    public enum Outcome: String, Sendable, Equatable {
        /// The Run ended with a message of the agent.
        case replied
        /// The Run ended without a message.
        case noReply = "no_reply"
    }

    /// The session of the Run on the instance.
    public let conversationID: String
    public let endedAt: Date?
    public let outcome: Outcome

    public var id: String { conversationID }

    public init(conversationID: String, endedAt: Date? = nil, outcome: Outcome = .replied) {
        self.conversationID = conversationID
        self.endedAt = endedAt
        self.outcome = outcome
    }

    private enum CodingKeys: String, CodingKey {
        case outcome
        case conversationID = "conversation_id"
        case endedAt = "ended_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        conversationID = try container.decode(String.self, forKey: .conversationID)
        endedAt = try container.decodeIfPresent(String.self, forKey: .endedAt).flatMap(TaskDate.parse)
        // An outcome this version does not know reads as the quiet one.
        outcome = try container.decodeIfPresent(String.self, forKey: .outcome).flatMap(Outcome.init) ?? .noReply
    }
}

/// What deleting a task did to its Runs (`DELETE {sidecar}/scheduled-tasks/{id}`).
public struct ScheduledTaskDeletion: Sendable, Equatable, Decodable {
    public let runsDeleted: Int
    /// Runs the instance could not delete: they stay, as conversations of their own.
    public let runsNotDeleted: Int

    public init(runsDeleted: Int = 0, runsNotDeleted: Int = 0) {
        self.runsDeleted = runsDeleted
        self.runsNotDeleted = runsNotDeleted
    }

    private enum CodingKeys: String, CodingKey {
        case runsDeleted = "runs_deleted"
        case runsNotDeleted = "runs_not_deleted"
    }
}

/// The times of a task: RFC 3339, with or without fractions of a second.
enum TaskDate {
    static func parse(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// Why a scheduled task request failed. The sidecar answers `{"error": {"code", "message"}}`; the codes the
/// app handles get their own case, every other failure is a `HermesAPIError`.
public enum ScheduledTaskError: Error, Sendable, Equatable {
    /// `503 push_not_configured`: the sidecar only watches the Runs with push notifications configured.
    case pushNotConfigured
    /// `404` without a sidecar error code: this sidecar is older than the scheduled task routes.
    case sidecarTooOld
    /// `404 scheduled_task_not_found`: the task was deleted, or is not a recurring one.
    case taskNotFound
    /// `422 scheduled_task_rejected`: the instance refused the change. Carries its message, as it is.
    case rejected(String)
    /// Any other failure: network, key, server error, unexpected response.
    case api(HermesAPIError)

    /// Maps an error response of the sidecar: its code when the app knows it, else its status.
    static func from(status: Int, body: Data) -> ScheduledTaskError {
        let detail = SidecarErrorBody.detail(in: body)
        switch (status, detail?.code) {
        case (503, "push_not_configured"):
            return .pushNotConfigured
        case (404, "scheduled_task_not_found"):
            return .taskNotFound
        case (422, "scheduled_task_rejected"):
            return .rejected(detail?.message ?? "")
        case (404, nil), (405, nil):
            return .sidecarTooOld
        default:
            return .api(HermesAPIError.from(status: status) ?? .invalidResponse)
        }
    }

    /// Maps any error thrown by a scheduled task request: a `ScheduledTaskError` stays as is, anything else
    /// becomes `.api`.
    public static func from(_ error: any Error) -> ScheduledTaskError {
        if let error = error as? ScheduledTaskError {
            return error
        }
        return .api(HermesAPIError.from(error))
    }
}

extension ScheduledTaskError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .pushNotConfigured:
            "Scheduled Tasks need push notifications configured on the sidecar of this instance."
        case .sidecarTooOld:
            "Scheduled Tasks need a newer sidecar. Update the sidecar of this instance."
        case .taskNotFound:
            "This task no longer exists."
        case .rejected(let message):
            message.isEmpty ? "The instance refused this change." : message
        case .api(let error):
            error.errorDescription
        }
    }
}
