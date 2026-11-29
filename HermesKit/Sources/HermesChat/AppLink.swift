import Foundation

/// A link into the app, opened by its widget (or any `hermes://` URL).
public enum AppLink: Equatable, Sendable {
    /// Opens an empty conversation, in no project.
    case newConversation

    /// The URL scheme the app registers.
    public static let scheme = "hermes"

    public var url: URL {
        switch self {
        case .newConversation:
            URL(string: "\(Self.scheme)://new-conversation")!
        }
    }

    /// `nil` for a URL of another scheme or one the app does not know.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        switch url.host()?.lowercased() {
        case "new-conversation":
            self = .newConversation
        default:
            return nil
        }
    }
}
