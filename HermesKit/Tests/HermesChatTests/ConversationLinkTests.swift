import Foundation
import HermesAPI
import Testing

@testable import HermesChat

@Suite("AppLink conversation")
struct ConversationAppLinkTests {
    @Test("a notification's session_id becomes a conversation link")
    func fromNotification() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Hermes", "body": "New reply"], "sound": "default", "thread-id": "s1"],
            "session_id": "20261129_090000_ab12cd",
        ]
        #expect(AppLink(notificationUserInfo: userInfo) == .conversation("20261129_090000_ab12cd"))
    }

    @Test("a scheduled run's notification opens its conversation the same way")
    func scheduledRun() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Hermes", "body": "New message"]],
            "session_id": "cron_20261130_130000",
        ]
        #expect(AppLink(notificationUserInfo: userInfo) == .conversation("cron_20261130_130000"))
    }

    @Test("a notification without a usable session_id is no link")
    func notificationWithoutSession() {
        let payloads: [[AnyHashable: Any]] = [
            [:],
            ["session_id": ""],
            ["session_id": "  "],
            ["session_id": 42],
            ["session_id": "a/b"],
            ["session_id": ".."],
            ["session_id": "."],
            ["thread-id": "s1"],
        ]
        for userInfo in payloads {
            #expect(AppLink(notificationUserInfo: userInfo) == nil)
        }
    }

    @Test("a conversation link round-trips through its URL")
    func roundTrip() throws {
        let link = AppLink.conversation("20261129_090000_ab12cd")
        #expect(link.url.absoluteString == "hermes://conversation/20261129_090000_ab12cd")
        #expect(AppLink(url: link.url) == link)
        #expect(AppLink(url: AppLink.conversation("with space").url) == .conversation("with space"))
    }

    @Test("a conversation URL without exactly one id is ignored", arguments: [
        "hermes://conversation",
        "hermes://conversation/",
        "hermes://conversation/a/b",
        "hermes://conversation/a%2Fb",
        "hermes://conversation/..",
        "hermes://conversation/.",
        "hermes://conversation/%2E%2E",
        "hermes://conversation/%20",
    ])
    func badConversationURL(_ string: String) throws {
        #expect(AppLink(url: try #require(URL(string: string))) == nil)
    }
}

@MainActor
@Suite("AppLinkRouter")
struct AppLinkRouterTests {
    @Test("a link waits until one window takes it")
    func pending() {
        let router = AppLinkRouter()
        router.open(.conversation("a"))

        #expect(router.pendingLink == .conversation("a"))
        #expect(router.takePendingLink() == .conversation("a"))
        #expect(router.takePendingLink() == nil)
        #expect(router.pendingLink == nil)
    }

    @Test("no banner for a conversation a window shows, a banner otherwise")
    func banner() {
        let router = AppLinkRouter()
        let first = UUID()
        let second = UUID()
        router.registerWindow(first) { $0 == "a" }
        router.registerWindow(second) { $0 == "b" }

        #expect(!router.shouldPresentNotification(for: .conversation("a")))
        #expect(!router.shouldPresentNotification(for: .conversation("b")))
        #expect(router.shouldPresentNotification(for: .conversation("c")))
        #expect(router.shouldPresentNotification(for: nil))
        #expect(router.shouldPresentNotification(for: .newConversation))

        router.unregisterWindow(first)

        #expect(router.shouldPresentNotification(for: .conversation("a")))
        #expect(router.hasWindow)
        router.unregisterWindow(second)
        #expect(!router.hasWindow)
    }

    @Test("a window that shows a fork of the conversation counts, through ConversationBrowser.isOpen")
    func fork() async throws {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()
        browser.selectSession("a")
        let router = AppLinkRouter()
        router.registerWindow(UUID()) { browser.isOpen($0) }

        #expect(!router.shouldPresentNotification(for: .conversation("a")))
        #expect(router.shouldPresentNotification(for: .conversation("b")))
    }
}

@MainActor
@Suite("ConversationBrowser linked session")
struct LinkedSessionTests {
    @Test("a session of the loaded pages opens at once")
    func loaded() async {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a"), RemoteSession(id: "b")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()

        #expect(await browser.openLinkedSession("b"))

        #expect(browser.isOpen("b"))
        #expect(await instance.fetched.isEmpty)
    }

    @Test("after a cold start, a session not loaded yet is fetched, then opened")
    func coldStart() async {
        let instance = FakeInstance(unlisted: [RemoteSession(id: "cron")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))

        #expect(await browser.openLinkedSession("cron"))

        #expect(await instance.fetched == ["cron"])
        #expect(browser.openedRemote?.sessionID == "cron")
    }

    @Test("a session the instance does not have opens nothing")
    func missing() async {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()
        browser.selectSession("a")

        #expect(await !browser.openLinkedSession("gone"))

        #expect(browser.isOpen("a"))
    }

    @Test("a session in a project opens over that project")
    func inProject() async {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a")])
        let browser = ConversationBrowser(
            remoteSessions: RemoteSessionList(source: instance),
            projects: ProjectList(store: FakeProjectStore(projects: [
                Project(id: "p1", name: "Hermes", conversationIDs: ["a"]),
            ]))
        )
        await browser.reloadSessions()

        #expect(await browser.openLinkedSession("a"))

        #expect(browser.isOpen("a"))
        #expect(browser.openedProjectID == "p1")
    }

    @Test("the open conversation stays open, without a request")
    func alreadyOpen() async {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()
        browser.selectSession("a")
        let transcript = browser.openedRemote

        #expect(await browser.openLinkedSession("a"))

        #expect(browser.openedRemote === transcript)
        #expect(await instance.fetched.isEmpty)
    }
}
