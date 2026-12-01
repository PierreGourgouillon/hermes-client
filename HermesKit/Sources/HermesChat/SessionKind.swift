import HermesAPI

/// What a sidebar row stands for. It picks the icon of the row.
public enum SessionKind: Sendable, Equatable {
    /// A conversation with the agent.
    case chat
    /// A Run of a Scheduled Task (a cron job of the instance), or a fork made to answer one.
    case scheduled
}

extension RemoteSession {
    /// The kind of this session. A fork of a Run is recognised by the cron prompt it copied (its preview).
    public var kind: SessionKind {
        isRunOnItsOwn ? .scheduled : .chat
    }

    /// The title shown on a row: the session's title, or `ConversationTitle.placeholder` when the instance
    /// has not named it. A Run's title loses the ` #<n>` the instance appends to forks.
    public var displayTitle: String {
        guard let title else { return ConversationTitle.placeholder }
        return isRunOnItsOwn ? title.withoutForkNumber : title
    }
}
