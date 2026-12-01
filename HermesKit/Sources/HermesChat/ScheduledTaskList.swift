import Foundation
import HermesAPI

#if !os(Linux)
    import Observation
#endif

/// The scheduled task endpoints of the sidecar. `SidecarClient` conforms; tests provide a fake.
public protocol ScheduledTaskStoring: Sendable {
    func listScheduledTasks() async throws -> [RecurringTask]
    func modifyScheduledTask(taskID: String, name: String?, prompt: String?, schedule: String?) async throws
        -> RecurringTask
    func pauseScheduledTask(taskID: String) async throws -> RecurringTask
    func resumeScheduledTask(taskID: String) async throws -> RecurringTask
    func deleteScheduledTask(taskID: String) async throws -> ScheduledTaskDeletion
}

extension SidecarClient: ScheduledTaskStoring {}

/// Where the app remembers, between launches, which conversations are Runs grouped under a task: without
/// it they would show in Recents until the tasks are loaded.
public protocol RunGroupingCache: Sendable {
    func load() -> Set<String>
    func save(_ runIDs: Set<String>)
}

/// The grouping kept in `UserDefaults`. Only conversation ids: no name, no text.
public struct UserDefaultsRunGroupingCache: RunGroupingCache, @unchecked Sendable {
    private let defaults: UserDefaults
    static let key = "scheduledTasks.groupedRunIDs"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    public func save(_ runIDs: Set<String>) {
        if runIDs.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set(runIDs.sorted(), forKey: Self.key)
        }
    }
}

/// The recurring Scheduled Tasks of the instance and their Runs, as the sidecar lists them.
///
/// Only built when a sidecar is configured. The sidecar may still be unable to serve them (`availability`):
/// too old, or without push notifications. A reload that fails for another reason keeps the last list.
///
/// `@Observable` is applied on Apple platforms, see `RemoteSessionList` for why it is left out on Linux.
@MainActor
#if !os(Linux)
    @Observable
#endif
public final class ScheduledTaskList {
    /// Whether the sidecar can serve the tasks.
    public enum Availability: Equatable, Sendable {
        /// Not asked yet, or the sidecar could not be reached.
        case unknown
        case available
        /// The sidecar does not know the routes: it must be updated.
        case sidecarTooOld
        /// The sidecar has no push configuration, which the watching of Runs needs.
        case pushNotConfigured
    }

    public enum State: Equatable, Sendable {
        case idle
        case loading
        case loaded
        /// The last reload failed. `tasks` still holds the list from before, if any.
        case failed(ScheduledTaskError)
    }

    /// The tasks in the order the sidecar returns them: by name, ignoring case.
    public private(set) var tasks: [RecurringTask] = []
    public private(set) var availability: Availability = .unknown
    public private(set) var state: State = .idle
    /// `true` once a list was loaded: an empty `tasks` then means the instance has no recurring task.
    public private(set) var hasLoaded = false

    private let store: any ScheduledTaskStoring
    private let cache: any RunGroupingCache
    /// The grouping of the last launch, used until the tasks are loaded.
    private var rememberedRunIDs: Set<String>

    public init(store: any ScheduledTaskStoring, cache: any RunGroupingCache = UserDefaultsRunGroupingCache()) {
        self.store = store
        self.cache = cache
        rememberedRunIDs = cache.load()
    }

    public var isLoading: Bool {
        state == .loading
    }

    /// The ids of the conversations that are Runs grouped under a task. Before the first load, the ones
    /// remembered from the last launch.
    public var runConversationIDs: Set<String> {
        hasLoaded ? Set(tasks.flatMap { $0.runs.map(\.conversationID) }) : rememberedRunIDs
    }

    /// The task with this id, or `nil`.
    public func task(id: String) -> RecurringTask? {
        tasks.first { $0.id == id }
    }

    /// The task that holds this Run, or `nil`.
    public func task(containingRun conversationID: String) -> RecurringTask? {
        tasks.first { $0.runs.contains { $0.conversationID == conversationID } }
    }

    /// Loads the tasks and replaces the list. A sidecar that cannot serve them empties it, and its Runs go
    /// back to Recents; any other failure keeps the last list. Ignored while a request is running.
    public func reload() async {
        guard !isLoading else { return }
        state = .loading
        do {
            tasks = try await store.listScheduledTasks()
            availability = .available
            hasLoaded = true
            state = .loaded
            remember()
        } catch is CancellationError {
            state = hasLoaded ? .loaded : .idle
        } catch {
            let error = ScheduledTaskError.from(error)
            switch error {
            case .sidecarTooOld:
                clear(as: .sidecarTooOld)
            case .pushNotConfigured:
                clear(as: .pushNotConfigured)
            default:
                break
            }
            state = .failed(error)
        }
    }

    /// Changes the name, the prompt or the schedule of a task (those given). Throws `ScheduledTaskError`:
    /// `rejected` with the instance's message, `taskNotFound` for a task that is gone (it then leaves the list).
    @discardableResult
    public func modify(
        _ taskID: String, name: String? = nil, prompt: String? = nil, schedule: String? = nil
    ) async throws -> RecurringTask {
        try await change(taskID) {
            try await store.modifyScheduledTask(taskID: taskID, name: name, prompt: prompt, schedule: schedule)
        }
    }

    /// Pauses or resumes a task. Throws `ScheduledTaskError`.
    @discardableResult
    public func setPaused(_ paused: Bool, for taskID: String) async throws -> RecurringTask {
        try await change(taskID) {
            paused
                ? try await store.pauseScheduledTask(taskID: taskID)
                : try await store.resumeScheduledTask(taskID: taskID)
        }
    }

    /// Deletes a task and its Runs on the instance and removes it from the list. Throws `ScheduledTaskError`;
    /// a task already gone is removed from the list too.
    @discardableResult
    public func delete(_ taskID: String) async throws -> ScheduledTaskDeletion {
        do {
            let deletion = try await Self.run { try await store.deleteScheduledTask(taskID: taskID) }
            remove(taskID)
            return deletion
        } catch ScheduledTaskError.taskNotFound {
            remove(taskID)
            throw ScheduledTaskError.taskNotFound
        }
    }

    /// Takes a Run out of its task once its conversation was deleted on the instance.
    public func forgetRun(_ conversationID: String) {
        guard let index = tasks.firstIndex(where: { $0.runs.contains { $0.conversationID == conversationID } })
        else { return }
        tasks[index] = tasks[index].with(runs: tasks[index].runs.filter { $0.conversationID != conversationID })
        remember()
    }

    // MARK: Private

    private func change(_ taskID: String, _ call: () async throws -> RecurringTask) async throws -> RecurringTask {
        do {
            let task = try await Self.run(call)
            insert(task)
            return task
        } catch ScheduledTaskError.taskNotFound {
            remove(taskID)
            throw ScheduledTaskError.taskNotFound
        }
    }

    private func clear(as availability: Availability) {
        tasks = []
        self.availability = availability
        hasLoaded = true
        remember()
    }

    private func remove(_ taskID: String) {
        tasks.removeAll { $0.id == taskID }
        remember()
    }

    /// Puts a task at its place in the sidecar order: by name ignoring case, then by id.
    private func insert(_ task: RecurringTask) {
        tasks.removeAll { $0.id == task.id }
        let index = tasks.firstIndex { Self.sortsBefore(task, $0) } ?? tasks.endIndex
        tasks.insert(task, at: index)
        remember()
    }

    private func remember() {
        rememberedRunIDs = Set(tasks.flatMap { $0.runs.map(\.conversationID) })
        cache.save(rememberedRunIDs)
    }

    private static func sortsBefore(_ lhs: RecurringTask, _ rhs: RecurringTask) -> Bool {
        let left = lhs.name.lowercased()
        let right = rhs.name.lowercased()
        return left != right ? left < right : lhs.id < rhs.id
    }

    /// Runs a store call and maps its failure to `ScheduledTaskError`. Cancellation is rethrown as is.
    private static func run<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ScheduledTaskError.from(error)
        }
    }
}
