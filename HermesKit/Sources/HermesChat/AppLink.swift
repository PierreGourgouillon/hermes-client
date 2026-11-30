import Foundation

/// A link into the app: opened by its widget (or any `hermes://` URL), or by tapping a push notification.
public enum AppLink: Equatable, Sendable {
    /// Opens an empty conversation, in no project.
    case newConversation
    /// Opens the conversation (Hermes session) with this id: a push notification's `session_id`.
    case conversation(String)

    /// The URL scheme the app registers.
    public static let scheme = "hermes"

    /// The key of the session id in a push notification sent by the sidecar.
    public static let notificationSessionIDKey = "session_id"

    public var url: URL {
        switch self {
        case .newConversation:
            URL(string: "\(Self.scheme)://new-conversation")!
        case .conversation(let sessionID):
            URL(string: "\(Self.scheme)://conversation/")!.appending(path: sessionID)
        }
    }

    /// `nil` for a URL of another scheme or one the app does not know.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        switch url.host()?.lowercased() {
        case "new-conversation":
            self = .newConversation
        case "conversation":
            let components = url.pathComponents.filter { $0 != "/" }
            guard components.count == 1, let sessionID = components.first, !sessionID.isEmpty else { return nil }
            self = .conversation(sessionID)
        default:
            return nil
        }
    }

    /// The conversation a push notification of the sidecar names, from its `userInfo`:
    /// `{"aps": {…}, "session_id": "<id>"}`. `nil` when it has no usable `session_id`.
    public init?(notificationUserInfo userInfo: [AnyHashable: Any]) {
        guard let sessionID = userInfo[Self.notificationSessionIDKey] as? String else { return nil }
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        // The id goes into a request path: one non-empty segment.
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return nil }
        self = .conversation(trimmed)
    }
}
