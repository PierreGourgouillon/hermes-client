import Foundation
import HermesAPI
import Testing

@testable import HermesChat

/// Sessions shaped as the instance lists a reminder (Hermes 0.23.5): the cron run, then the fork made to
/// answer it, which copies the run's messages, cron prompt included.
private enum Fixture {
    static let prompt = "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: your final response will be "
        + "delivered automatically.]\n\nRemind Pierre to drink water."

    static func date(_ minutes: Double) -> Date {
        Date(timeIntervalSince1970: 1_796_068_000 + minutes * 60)
    }

    static func cron(_ id: String = "local-c0ffee", at minutes: Double = 0) -> RemoteSession {
        RemoteSession(
            id: id, title: "Rappel 20h52 · Nov 30 20:52", startedAt: date(minutes), lastActive: date(minutes),
            source: "cron", preview: prompt
        )
    }

    static func fork(_ id: String, of parent: String, number: Int = 2, at minutes: Double) -> RemoteSession {
        RemoteSession(
            id: id, title: "Rappel 20h52 · Nov 30 20:52 #\(number)", startedAt: date(minutes), lastActive: date(minutes),
            source: "api_server", parentSessionID: parent, preview: prompt
        )
    }

    static func chat(_ id: String, at minutes: Double, parent: String? = nil, title: String = "Trip plan #2")
        -> RemoteSession
    {
        RemoteSession(
            id: id, title: title, startedAt: date(minutes), lastActive: date(minutes), source: "api_server",
            parentSessionID: parent, preview: "Plan a trip to Lyon"
        )
    }
}

@Suite("Reminder sessions")
struct ReminderTests {
    @Test("the cron prompt is recognised by its prefix only")
    func promptPrefix() {
        #expect(Reminder.isCronPrompt(Fixture.prompt))
        #expect(Reminder.isCronPrompt("  \n[IMPORTANT: You are running as a scheduled cron job, newer wording"))
        #expect(!Reminder.isCronPrompt("Remind me: [IMPORTANT: You are running as a scheduled cron job"))
        #expect(!Reminder.isCronPrompt("[IMPORTANT: something else]"))
        #expect(!Reminder.isCronPrompt(""))
        #expect(!Reminder.isCronPrompt(nil))
    }

    @Test("a reminder's preview is a placeholder instead of the cron prompt; other previews stay")
    func preview() {
        #expect(Fixture.cron().displayPreview == "Reminder")
        #expect(Fixture.fork("api_1", of: "local-c0ffee", at: 1).displayPreview == "Reminder")
        #expect(Fixture.chat("api_2", at: 0).displayPreview == "Plan a trip to Lyon")
        #expect(RemoteSession(id: "x").displayPreview == nil)
    }

    @Test("reminders show as scheduled, without the fork number in their title")
    func kindAndTitle() {
        let fork = Fixture.fork("api_1", of: "local-c0ffee", number: 3, at: 1)
        #expect(fork.kind == .scheduled)
        #expect(fork.displayTitle == "Rappel 20h52 · Nov 30 20:52")
        #expect(Fixture.cron().kind == .scheduled)

        // A user fork of a normal conversation keeps today's behaviour.
        let userFork = Fixture.chat("api_3", at: 0, parent: "api_2")
        #expect(userFork.kind == .chat)
        #expect(userFork.displayTitle == "Trip plan #2")
    }

    @Test("only a trailing ` #<digits>` is removed from a title", arguments: [
        ("Rappel · Nov 30 #2", "Rappel · Nov 30"),
        ("Rappel · Nov 30 #12", "Rappel · Nov 30"),
        ("Issue #42 review", "Issue #42 review"),
        ("Rappel #", "Rappel #"),
        ("Rappel #2a", "Rappel #2a"),
        ("Rappel#2", "Rappel#2"),
    ])
    func forkNumber(title: String, expected: String) {
        #expect(title.withoutForkNumber == expected)
    }

    @Test("a reminder chain (run, fork, fork of fork) shows once, as its most recent session")
    func collapsesChain() {
        let sessions = [
            Fixture.cron(at: 0),
            Fixture.chat("api_other", at: 5),
            Fixture.fork("api_1", of: "local-c0ffee", at: 2),
            Fixture.fork("api_2", of: "api_1", number: 3, at: 9),
        ]
        #expect(Reminder.collapsing(sessions).map(\.id) == ["api_other", "api_2"])
        #expect(Reminder.latestSession(of: "local-c0ffee", in: sessions)?.id == "api_2")
        #expect(Reminder.latestSession(of: "api_1", in: sessions)?.id == "api_2")
    }

    @Test("two reminders stay apart")
    func separateReminders() {
        let sessions = [
            Fixture.cron("local-a", at: 0), Fixture.fork("api_a", of: "local-a", at: 1),
            Fixture.cron("local-b", at: 2),
        ]
        #expect(Reminder.collapsing(sessions).map(\.id) == ["api_a", "local-b"])
        #expect(Reminder.latestSession(of: "local-b", in: sessions)?.id == "local-b")
    }

    @Test("a fork whose run is not in the page is a reminder on its own; its siblings collapse")
    func parentNotLoaded() {
        let older = Fixture.fork("api_1", of: "local-gone", at: 1)
        let newer = Fixture.fork("api_2", of: "local-gone", number: 3, at: 4)
        #expect(Reminder.collapsing([older]).map(\.id) == ["api_1"])
        #expect(Reminder.collapsing([older, newer]).map(\.id) == ["api_2"])
        #expect(Reminder.latestSession(of: "local-gone", in: [older, newer])?.id == "api_2")
        #expect(Reminder.isReminder(older, in: [older]))
    }

    @Test("a user fork of a normal conversation is left as it is")
    func userFork() {
        let sessions = [Fixture.chat("api_1", at: 0, title: "Trip plan"), Fixture.chat("api_2", at: 3, parent: "api_1")]
        #expect(Reminder.collapsing(sessions).map(\.id) == ["api_1", "api_2"])
        #expect(Reminder.latestSession(of: "api_1", in: sessions)?.id == nil)
        #expect(!Reminder.isReminder(sessions[1], in: sessions))
        // Parent not loaded either.
        #expect(Reminder.collapsing([sessions[1]]).map(\.id) == ["api_2"])
    }

    @Test("a fork listed without its preview still joins the run it comes from")
    func forkWithoutPreview() {
        let bare = RemoteSession(
            id: "api_1", title: "Rappel #2", lastActive: Fixture.date(3), source: "api_server",
            parentSessionID: "local-c0ffee"
        )
        #expect(Reminder.collapsing([Fixture.cron(), bare]).map(\.id) == ["api_1"])
        #expect(Reminder.isReminder(bare, in: [Fixture.cron(), bare]))
    }

    @Test("a parent loop does not hang")
    func parentLoop() {
        let a = RemoteSession(id: "a", source: "api_server", parentSessionID: "b")
        let b = RemoteSession(id: "b", source: "api_server", parentSessionID: "a")
        #expect(Reminder.collapsing([a, b]).map(\.id) == ["a", "b"])
    }

    @Test("a fresh fork returned without parent or preview keeps the reminder's")
    func freshFork() {
        let fork = RemoteSession(id: "api_1", title: "Rappel #2", source: "api_server")
        let filled = fork.filling(forkOf: Fixture.cron())
        #expect(filled.parentSessionID == "local-c0ffee")
        #expect(filled.kind == .scheduled)
        #expect(fork.filling(forkOf: Fixture.chat("api_2", at: 0)) == fork)
    }
}

@Suite("Reminder transcripts")
@MainActor
struct ReminderTranscriptTests {
    private let messages = [
        SessionMessage(id: "1", role: "user", content: Fixture.prompt),
        SessionMessage(id: "2", role: "assistant", content: "Time to drink some water!"),
        SessionMessage(id: "3", role: "user", content: "Merci"),
    ]

    @Test("a reminder starts with its text: the cron prompt is hidden")
    func hidesPrompt() {
        let lines = RemoteTranscript.lines(from: messages, hidingCronPrompt: true)
        #expect(lines.map(\.text) == ["Time to drink some water!", "Merci"])
    }

    @Test("other conversations show every user message")
    func keepsOthers() {
        #expect(RemoteTranscript.lines(from: messages).count == 3)
    }

    @Test("the list hides the cron prompt for a run and its fork, and strips the title's fork number")
    func fromList() async {
        let instance = FakeInstance(sessions: [Fixture.cron(), Fixture.fork("api_1", of: "local-c0ffee", at: 1)])
        let list = RemoteSessionList(source: instance)
        await list.reload()

        #expect(list.recentFirst.map(\.id) == ["api_1"])
        let transcript = list.transcript(for: list.recentFirst[0])
        #expect(transcript.title == "Rappel 20h52 · Nov 30 20:52")
        #expect(list.transcript(for: Fixture.chat("api_9", at: 0)).title == "Trip plan #2")
    }
}

@Suite("Reminder notification taps")
@MainActor
struct ReminderLinkTests {
    @Test("a tapped notification of an answered run opens its latest fork")
    func opensLatestFork() async {
        let instance = FakeInstance(sessions: [
            Fixture.cron(at: 0), Fixture.fork("api_1", of: "local-c0ffee", at: 1),
            Fixture.fork("api_2", of: "api_1", number: 3, at: 2),
        ])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()

        #expect(await browser.openLinkedSession("local-c0ffee"))
        #expect(browser.openedRemote?.sessionID == "api_2")
    }

    @Test("after a cold start the list loads first, so the fork opens too")
    func coldStart() async {
        let instance = FakeInstance(sessions: [Fixture.cron(), Fixture.fork("api_1", of: "local-c0ffee", at: 1)])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))

        #expect(await browser.openLinkedSession("local-c0ffee"))
        #expect(browser.openedRemote?.sessionID == "api_1")
        #expect(await instance.fetched.isEmpty)
    }

    @Test("a run not answered yet opens itself")
    func unanswered() async {
        let instance = FakeInstance(sessions: [Fixture.cron()])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()

        #expect(await browser.openLinkedSession("local-c0ffee"))
        #expect(browser.openedRemote?.sessionID == "local-c0ffee")
    }

    @Test("answering a run in the app leaves one row for it, marked as a reminder")
    func answerInApp() async {
        let instance = FakeInstance(sessions: [Fixture.cron()])
        await instance.allowForks()
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()
        browser.selectSession("local-c0ffee")

        await browser.openedRemote?.send("Merci")

        let rows = browser.recentSessions
        #expect(rows.map(\.id) == ["local-c0ffee-fork"])
        #expect(rows.first?.kind == .scheduled)
    }
}

@Suite("Reminders delivered into a conversation")
@MainActor
struct DeliveredReminderTests {
    private let delivered = "[SCHEDULED REMINDER: Rappel ORL]\nThis note was added automatically when a reminder "
        + "you scheduled in this conversation fired; the user did not write it. Give the user the reminder below "
        + "now.\n\nPierre, c'est l'heure d'appeler l'ORL."

    @Test("the sidecar's message becomes a reminder banner holding the reminder text")
    func banner() throws {
        let reminder = try #require(Reminder.deliveredReminder(in: delivered))
        #expect(reminder.label == "Reminder · Rappel ORL")
        #expect(reminder.text == "Pierre, c'est l'heure d'appeler l'ORL.")
    }

    @Test("in a transcript it shows as a notice, followed by the agent's reply")
    func inTranscript() {
        let lines = RemoteTranscript.lines(from: [
            SessionMessage(id: "1", role: "user", content: "Rappelle-moi d'appeler l'ORL à 14h"),
            SessionMessage(id: "2", role: "assistant", content: "C'est noté."),
            SessionMessage(id: "3", role: "user", content: delivered),
            SessionMessage(id: "4", role: "assistant", content: "Pierre, c'est l'heure d'appeler l'ORL !"),
        ])
        #expect(lines.map(\.notice) == [nil, nil, "Reminder · Rappel ORL", nil])
        #expect(lines[2].text == "Pierre, c'est l'heure d'appeler l'ORL.")
        #expect(lines.map(\.isReminder) == [false, false, true, false])
    }

    @Test("a message without the marker, or a bare marker, is handled", arguments: [
        ("Hello", nil),
        ("[SCHEDULED REMINDER]\n\nCall the doctor.", "Reminder"),
        ("Note: [SCHEDULED REMINDER: x]", nil),
    ] as [(String, String?)])
    func variants(content: String, label: String?) {
        #expect(Reminder.deliveredReminder(in: content)?.label == label)
    }
}
