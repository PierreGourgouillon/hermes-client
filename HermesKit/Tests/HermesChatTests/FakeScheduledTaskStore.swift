import Foundation
import HermesAPI

@testable import HermesChat

/// A sidecar that keeps its recurring tasks in memory. Records the calls it receives; each kind of call can be
/// made to fail.
actor FakeScheduledTaskStore: ScheduledTaskStoring {
    enum Call: Equatable {
        case list
        case modify(String, name: String?, prompt: String?, schedule: String?)
        case pause(String)
        case resume(String)
        case delete(String)
    }

    private(set) var tasks: [RecurringTask]
    private(set) var calls: [Call] = []
    private var failures: [String: ScheduledTaskError] = [:]

    init(tasks: [RecurringTask] = []) {
        self.tasks = tasks
    }

    /// Makes every later call of this kind (`list`, `modify`, `pause`, `resume`, `delete`) fail, or succeed
    /// again with `nil`.
    func fail(_ kind: String, with error: ScheduledTaskError?) {
        failures[kind] = error
    }

    func set(_ tasks: [RecurringTask]) {
        self.tasks = tasks
    }

    func listScheduledTasks() async throws -> [RecurringTask] {
        calls.append(.list)
        try check("list")
        return tasks
    }

    func modifyScheduledTask(taskID: String, name: String?, prompt: String?, schedule: String?) async throws
        -> RecurringTask
    {
        calls.append(.modify(taskID, name: name, prompt: prompt, schedule: schedule))
        try check("modify")
        return try update(taskID) { task in
            RecurringTask(
                id: task.id, name: name ?? task.name, prompt: prompt ?? task.prompt,
                schedule: schedule.map { TaskSchedule(kind: "cron", expr: $0, display: $0) } ?? task.schedule,
                paused: task.paused, nextRunAt: task.nextRunAt, runs: task.runs
            )
        }
    }

    func pauseScheduledTask(taskID: String) async throws -> RecurringTask {
        calls.append(.pause(taskID))
        try check("pause")
        return try update(taskID) { $0.pausing(true) }
    }

    func resumeScheduledTask(taskID: String) async throws -> RecurringTask {
        calls.append(.resume(taskID))
        try check("resume")
        return try update(taskID) { $0.pausing(false) }
    }

    func deleteScheduledTask(taskID: String) async throws -> ScheduledTaskDeletion {
        calls.append(.delete(taskID))
        try check("delete")
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { throw ScheduledTaskError.taskNotFound }
        let task = tasks.remove(at: index)
        return ScheduledTaskDeletion(runsDeleted: task.runs.count, runsNotDeleted: 0)
    }

    private func update(_ taskID: String, _ change: (RecurringTask) -> RecurringTask) throws -> RecurringTask {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { throw ScheduledTaskError.taskNotFound }
        tasks[index] = change(tasks[index])
        return tasks[index]
    }

    private func check(_ kind: String) throws {
        if let error = failures[kind] { throw error }
    }
}

extension RecurringTask {
    func pausing(_ paused: Bool) -> RecurringTask {
        RecurringTask(
            id: id, name: name, prompt: prompt, schedule: schedule, paused: paused,
            nextRunAt: paused ? nil : nextRunAt, runs: runs
        )
    }
}

/// A grouping cache in memory.
final class FakeRunGroupingCache: RunGroupingCache, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Set<String>

    init(_ stored: Set<String> = []) {
        self.stored = stored
    }

    func load() -> Set<String> {
        lock.withLock { stored }
    }

    func save(_ runIDs: Set<String>) {
        lock.withLock { stored = runIDs }
    }
}
