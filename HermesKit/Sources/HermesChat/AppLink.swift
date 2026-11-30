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
            guard components.count == 1, let sessionID = Self.sessionID(components[0]) else { return nil }
            self = .conversation(sessionID)
        default:
            return nil
        }
    }

    /// The conversation a push notification of the sidecar names, from its `userInfo`:
    /// `{"aps": {…}, "session_id": "<id>"}`. `nil` when it has no usable `session_id`.
    public init?(notificationUserInfo userInfo: [AnyHashable: Any]) {
        guard let text = userInfo[Self.notificationSessionIDKey] as? String, let sessionID = Self.sessionID(text)
        else { return nil }
        self = .conversation(sessionID)
    }

    /// A session id received from outside the app (a URL any app can open, a notification), trimmed. It goes
    /// into a request path, so it must be one non-empty segment that cannot leave it: `nil` with a slash, or
    /// for `.` and `..`.
    private static func sessionID(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else { return nil }
        return trimmed
    }
}
