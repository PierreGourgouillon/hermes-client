import Foundation
import HermesAPI
import Testing

@testable import HermesChat

@MainActor
@Suite("ScheduledTaskList")
struct ScheduledTaskListTests {
    private static let mail = RecurringTask(
        id: "mail", name: "Morning mail", prompt: "Summarise my mail.",
        runs: [TaskRun(conversationID: "run2"), TaskRun(conversationID: "run1")]
    )
    private static let health = RecurringTask(id: "health", name: "Server health", runs: [TaskRun(conversationID: "run3")])

    private func makeList(
        tasks: [RecurringTask] = [mail, health], cache: FakeRunGroupingCache = FakeRunGroupingCache()
    ) -> (ScheduledTaskList, FakeScheduledTaskStore, FakeRunGroupingCache) {
        let store = FakeScheduledTaskStore(tasks: tasks)
        return (ScheduledTaskList(store: store, cache: cache), store, cache)
    }

    @Test("reloading loads the tasks, makes the section available and remembers which conversations are Runs")
    func reload() async {
        let (list, _, cache) = makeList()
        #expect(list.availability == .unknown)
        #expect(!list.hasLoaded)

        await list.reload()

        #expect(list.state == .loaded)
        #expect(list.availability == .available)
        #expect(list.hasLoaded)
        #expect(list.tasks.map(\.id) == ["mail", "health"])
        #expect(list.runConversationIDs == ["run1", "run2", "run3"])
        #expect(cache.load() == ["run1", "run2", "run3"])
        #expect(list.task(containingRun: "run3")?.id == "health")
        #expect(list.task(containingRun: "other") == nil)
    }

    @Test("before the first load, the Runs are the ones remembered from the last launch")
    func remembered() async {
        let (list, store, _) = makeList(cache: FakeRunGroupingCache(["old1", "old2"]))
        #expect(list.runConversationIDs == ["old1", "old2"])

        await store.fail("list", with: .api(.network))
        await list.reload()
        #expect(list.runConversationIDs == ["old1", "old2"])

        await store.fail("list", with: nil)
        await list.reload()
        #expect(list.runConversationIDs == ["run1", "run2", "run3"])
    }

    @Test("a sidecar too old or without push makes the section unavailable, and no conversation stays grouped")
    func unavailable() async {
        for (error, availability) in [
            (ScheduledTaskError.sidecarTooOld, ScheduledTaskList.Availability.sidecarTooOld),
            (.pushNotConfigured, .pushNotConfigured),
        ] {
            let (list, store, cache) = makeList(cache: FakeRunGroupingCache(["old1"]))
            await store.fail("list", with: error)

            await list.reload()

            #expect(list.availability == availability)
            #expect(list.state == .failed(error))
            #expect(list.tasks.isEmpty)
            #expect(list.runConversationIDs.isEmpty)
            #expect(cache.load().isEmpty)
        }
    }

    @Test("a reload that fails for another reason keeps the last list")
    func failedReloadKeepsTheList() async {
        let (list, store, _) = makeList()
        await list.reload()
        await store.fail("list", with: .api(.network))

        await list.reload()

        #expect(list.state == .failed(.api(.network)))
        #expect(list.availability == .available)
        #expect(list.tasks.map(\.id) == ["mail", "health"])
        #expect(list.runConversationIDs == ["run1", "run2", "run3"])
    }

    @Test("modifying a task updates it in the list, at its place by name, with its Runs")
    func modify() async throws {
        let (list, store, _) = makeList()
        await list.reload()

        let task = try await list.modify("mail", name: "Zebra digest", schedule: "0 9 * * *")

        #expect(await store.calls.last == .modify("mail", name: "Zebra digest", prompt: nil, schedule: "0 9 * * *"))
        #expect(task.name == "Zebra digest")
        #expect(list.tasks.map(\.id) == ["health", "mail"])
        #expect(list.task(id: "mail")?.runs.count == 2)
    }

    @Test("a refused change throws the instance's message and leaves the task as it was")
    func rejected() async {
        let (list, store, _) = makeList()
        await list.reload()
        await store.fail("modify", with: .rejected("Invalid schedule 'x'"))

        await #expect(throws: ScheduledTaskError.rejected("Invalid schedule 'x'")) {
            try await list.modify("mail", schedule: "x")
        }
        #expect(list.task(id: "mail") == Self.mail)
    }

    @Test("pausing and resuming update the task")
    func pause() async throws {
        let (list, store, _) = makeList()
        await list.reload()

        try await list.setPaused(true, for: "mail")
        #expect(list.task(id: "mail")?.paused == true)
        try await list.setPaused(false, for: "mail")
        #expect(list.task(id: "mail")?.paused == false)
        #expect(await store.calls.suffix(2) == [.pause("mail"), .resume("mail")])
    }

    @Test("a failed pause throws and leaves the task as it was")
    func pauseFails() async {
        let (list, store, _) = makeList()
        await list.reload()
        await store.fail("pause", with: .api(.network))

        await #expect(throws: ScheduledTaskError.api(.network)) { try await list.setPaused(true, for: "mail") }
        #expect(list.task(id: "mail")?.paused == false)
    }

    @Test("deleting a task removes it with its Runs")
    func delete() async throws {
        let (list, _, cache) = makeList()
        await list.reload()

        let deletion = try await list.delete("mail")

        #expect(deletion == ScheduledTaskDeletion(runsDeleted: 2, runsNotDeleted: 0))
        #expect(list.tasks.map(\.id) == ["health"])
        #expect(list.runConversationIDs == ["run3"])
        #expect(cache.load() == ["run3"])
    }

    @Test("a task that is gone leaves the list, whatever was asked of it")
    func gone() async {
        let (list, store, _) = makeList()
        await list.reload()
        await store.set([Self.health])

        await #expect(throws: ScheduledTaskError.taskNotFound) { try await list.modify("mail", name: "x") }
        #expect(list.tasks.map(\.id) == ["health"])

        await store.set([])
        await #expect(throws: ScheduledTaskError.taskNotFound) { try await list.delete("health") }
        #expect(list.tasks.isEmpty)
    }

    @Test("a Run whose conversation was deleted leaves its task")
    func forgetRun() async {
        let (list, _, cache) = makeList()
        await list.reload()

        list.forgetRun("run1")

        #expect(list.task(id: "mail")?.runs.map(\.conversationID) == ["run2"])
        #expect(cache.load() == ["run2", "run3"])
    }
}
