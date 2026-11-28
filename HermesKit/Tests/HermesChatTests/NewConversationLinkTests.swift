import Foundation
import HermesAPI
import Testing

@testable import HermesChat

@Suite("AppLink")
struct AppLinkTests {
    @Test("the new conversation link round-trips through its URL")
    func roundTrip() {
        #expect(AppLink.newConversation.url.absoluteString == "hermes://new-conversation")
        #expect(AppLink(url: AppLink.newConversation.url) == .newConversation)
    }

    @Test("scheme and host are matched without regard to case")
    func caseInsensitive() throws {
        #expect(AppLink(url: try #require(URL(string: "HERMES://New-Conversation"))) == .newConversation)
    }

    @Test("other schemes and unknown links are ignored", arguments: [
        "https://new-conversation",
        "hermes://settings",
        "hermes:",
    ])
    func unknown(_ string: String) throws {
        #expect(AppLink(url: try #require(URL(string: string))) == nil)
    }
}

@MainActor
@Suite("ConversationBrowser new conversation link")
struct NewConversationLinkTests {
    @Test("with nothing open, the link creates and opens a new conversation")
    func createsWhenNothingOpen() async throws {
        let instance = FakeInstance()
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))

        try await browser.showNewConversation()

        let created = await instance.created
        #expect(created.count == 1)
        #expect(browser.openedRemote?.sessionID == created.first)
    }

    @Test("following the link again keeps the empty new conversation instead of creating another")
    func keepsUntouchedNewConversation() async throws {
        let instance = FakeInstance()
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        let session = try await browser.createConversation()

        try await browser.showNewConversation()

        #expect(await instance.created == [session.id])
        #expect(await instance.deleted.isEmpty)
        #expect(browser.openedRemote?.sessionID == session.id)
    }

    @Test("a conversation with a message is left for a new one")
    func replacesUsedConversation() async throws {
        let instance = FakeInstance()
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        let first = try await browser.createConversation()
        let transcript = try #require(browser.openedRemote)
        await transcript.send("Hello")

        try await browser.showNewConversation()

        #expect(await instance.created.count == 2)
        #expect(browser.openedRemote?.sessionID != first.id)
        #expect(await instance.deleted.isEmpty)
    }

    @Test("an existing session that is open is left for a new one")
    func replacesExistingSession() async throws {
        let instance = FakeInstance(sessions: [RemoteSession(id: "a")])
        let browser = ConversationBrowser(remoteSessions: RemoteSessionList(source: instance))
        await browser.reloadSessions()
        browser.selectSession("a")

        try await browser.showNewConversation()

        #expect(await instance.created.count == 1)
        #expect(browser.openedRemote?.sessionID != "a")
    }

    @Test("an empty new conversation in a project is left for one in no project")
    func leavesProject() async throws {
        let instance = FakeInstance()
        let browser = ConversationBrowser(
            remoteSessions: RemoteSessionList(source: instance),
            projects: ProjectList(store: FakeProjectStore(projects: [Project(id: "p1", name: "Hermes")]))
        )
        await browser.reloadSessions()
        let first = try await browser.createConversation(inProject: "p1")
        #expect(browser.openedProjectID == "p1")

        try await browser.showNewConversation()

        #expect(await instance.created.count == 2)
        #expect(browser.openedRemote?.sessionID != first.id)
        #expect(browser.openedProjectID == nil)
    }
}
