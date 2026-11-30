import HermesAPI

/// What a sidebar row stands for. It picks the icon of the row.
public enum SessionKind: Sendable, Equatable {
    /// A conversation with the agent.
    case chat
    /// A reminder: a session run by a scheduled (cron) job of the instance, or a fork made to answer one.
    case scheduled
}

extension RemoteSession {
    /// The kind of this session. A fork of a reminder is recognised by the cron prompt it copied (its preview).
    public var kind: SessionKind {
        isReminderOnItsOwn ? .scheduled : .chat
    }

    /// The title shown on a row: the session's title, or `ConversationTitle.placeholder` when the instance
    /// has not named it. A reminder's title loses the ` #<n>` the instance appends to forks.
    public var displayTitle: String {
        guard let title else { return ConversationTitle.placeholder }
        return isReminderOnItsOwn ? title.withoutForkNumber : title
    }
}
