import Foundation
import HermesAPI
import Testing

@testable import HermesChat

@MainActor
@Suite("ConversationBrowser scheduled tasks")
struct ConversationBrowserScheduledTasksTests {
    private static let cronPrompt = "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: …]\n\nSummarise"

    private static func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    /// A normal conversation, two Runs of the recurring task (the first one replied to, so forked), a Run made
    /// before the sidecar grouped anything, and the Run of a one-off task created outside the app.
    private static let sessions = [
        RemoteSession(id: "chat", title: "Alpha", lastActive: at(900), source: "api_server"),
        RemoteSession(id: "run2", title: "Morning mail · Dec 02", lastActive: at(800), source: "cron", preview: cronPrompt),
        RemoteSession(
            id: "fork1", title: "Morning mail · Dec 01 #2", lastActive: at(700), source: "api_server",
            parentSessionID: "run1", preview: cronPrompt
        ),
        RemoteSession(id: "run1", title: "Morning mail · Dec 01", lastActive: at(600), source: "cron", preview: cronPrompt),
        RemoteSession(id: "old", title: "Morning mail · Nov 20", lastActive: at(500), source: "cron", preview: cronPrompt),
        RemoteSession(id: "once", title: "Reminder · Dec 01", lastActive: at(400), source: "cron", preview: cronPrompt),
    ]

    private static let mail = RecurringTask(
        id: "mail", name: "Morning mail",
        runs: [TaskRun(conversationID: "run2"), TaskRun(conversationID: "run1")]
    )

    private func makeBrowser(
        store: FakeScheduledTaskStore? = FakeScheduledTaskStore(tasks: [mail]),
        cache: FakeRunGroupingCache = FakeRunGroupingCache(),
        projects: FakeProjectStore? = nil
    ) -> ConversationBrowser {
        ConversationBrowser(
            remoteSessions: RemoteSessionList(source: FakeInstance(sessions: Self.sessions)),
            projects: projects.map { ProjectList(store: $0) },
            scheduledTasks: store.map { ScheduledTaskList(store: $0, cache: cache) }
        )
    }

    @Test("the Runs of a recurring task leave Recents, replied ones included; other Runs stay")
    func recents() async {
        let browser = makeBrowser()

        await browser.reloadSessions()

        #expect(browser.scheduledTasks?.state == .loaded)
        #expect(browser.recentSessions.map(\.id) == ["chat", "old", "once"])
        // Each Run as its most recent session: the fork that holds the reply.
        #expect(browser.groupedRunSessions.map(\.id) == ["run2", "fork1"])
    }

    @Test("the sessions of a task's Runs follow the task's order, each as its most recent session")
    func runSessions() async throws {
        let browser = makeBrowser()
        await browser.reloadSessions()
        let task = try #require(browser.scheduledTasks?.task(id: "mail"))

        #expect(browser.runSessions(of: task).map(\.id) == ["run2", "fork1"])
    }

    @Test("a grouped Run and the reply to it cannot go in a project; other conversations can")
    func groupedRun() async throws {
        let browser = makeBrowser()
        await browser.reloadSessions()
        let byID = Dictionary(uniqueKeysWithValues: Self.sessions.map { ($0.id, $0) })

        #expect(browser.isGroupedRun(try #require(byID["run2"])))
        #expect(browser.isGroupedRun(try #require(byID["fork1"])))
        #expect(!browser.isGroupedRun(try #require(byID["old"])))
        #expect(!browser.isGroupedRun(try #require(byID["chat"])))
    }

    @Test("without a sidecar nothing changes: every conversation is in Recents, each Run once")
    func noSidecar() async {
        let browser = makeBrowser(store: nil)
        await browser.reloadSessions()

        #expect(browser.scheduledTasks == nil)
        #expect(browser.recentSessions.map(\.id) == ["chat", "run2", "fork1", "old", "once"])
        #expect(browser.groupedRunSessions.isEmpty)
    }

    @Test("a sidecar that cannot serve the tasks leaves every Run in Recents")
    func unavailable() async {
        let store = FakeScheduledTaskStore(tasks: [Self.mail])
        await store.fail("list", with: .sidecarTooOld)
        let browser = makeBrowser(store: store, cache: FakeRunGroupingCache(["run2", "run1"]))

        await browser.reloadSessions()

        #expect(browser.recentSessions.map(\.id) == ["chat", "run2", "fork1", "old", "once"])
    }

    @Test("at launch, the Runs grouped last time are already out of Recents before the tasks are loaded")
    func rememberedGrouping() async {
        let store = FakeScheduledTaskStore(tasks: [Self.mail])
        await store.fail("list", with: .api(.network))
        let browser = makeBrowser(store: store, cache: FakeRunGroupingCache(["run2", "run1"]))

        await browser.reloadSessions()

        #expect(browser.scheduledTasks?.hasLoaded == false)
        #expect(browser.recentSessions.map(\.id) == ["chat", "old", "once"])
    }

    @Test("Recents leaves out both the conversations in a project and the grouped Runs")
    func withProjects() async {
        let projects = FakeProjectStore(projects: [Project(id: "p1", name: "Hermes", conversationIDs: ["chat"])])
        let browser = makeBrowser(projects: projects)

        await browser.reloadSessions()

        #expect(browser.recentSessions.map(\.id) == ["old", "once"])
    }
}
