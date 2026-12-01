import Foundation

#if !os(Linux)
    import Observation
#endif

/// Hands links to the app's windows: one per app, while each window has its own `ConversationBrowser`.
///
/// A tapped notification is not an `openURL`, and the app delegate that receives it cannot reach a window, so
/// it leaves the link here (`open(_:)`) and a window takes it (`takePendingLink()`). Windows also say which
/// conversation they show, so that a notification about it is not shown as a banner.
@MainActor
#if !os(Linux)
    @Observable
#endif
public final class AppLinkRouter {
    /// The link no window has taken yet.
    public private(set) var pendingLink: AppLink?

    /// Counts the notifications received while the app is in front: windows reload what they show when it
    /// changes (a Run just ended).
    public private(set) var notificationsReceived = 0

    private var windows: [UUID: @MainActor (String) -> Bool] = [:]

    public init() {}

    /// A notification arrived while the app is in front.
    public func noteNotificationReceived() {
        notificationsReceived += 1
    }

    /// Leaves a link for a window to take. A newer link replaces one not taken yet.
    public func open(_ link: AppLink) {
        pendingLink = link
    }

    /// The pending link, which no other window gets then.
    public func takePendingLink() -> AppLink? {
        defer { pendingLink = nil }
        return pendingLink
    }

    /// A window on screen. `showsConversation` tells whether it shows the conversation with an id (forks
    /// included, see `ConversationBrowser.isOpen(_:)`).
    public func registerWindow(_ id: UUID, showsConversation: @escaping @MainActor (String) -> Bool) {
        windows[id] = showsConversation
    }

    public func unregisterWindow(_ id: UUID) {
        windows[id] = nil
    }

    /// `true` while at least one window is registered.
    public var hasWindow: Bool {
        !windows.isEmpty
    }

    /// `true` when a window shows the conversation with this id.
    public func isShowingConversation(_ sessionID: String) -> Bool {
        windows.values.contains { $0(sessionID) }
    }

    /// Whether a notification that arrives while the app is in front shows as a banner: not when it is about
    /// a conversation a window shows.
    public func shouldPresentNotification(for link: AppLink?) -> Bool {
        guard case .conversation(let sessionID)? = link else { return true }
        return !isShowingConversation(sessionID)
    }
}
