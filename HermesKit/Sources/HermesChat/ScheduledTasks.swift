import Foundation
import HermesAPI

/// Reminders: the runs of a scheduled (cron) job of the instance, and the forks made to answer them.
///
/// Each run is its own session (`source` `cron`). Its first message, stored with the role `user`, is the
/// prompt the instance gives the agent, not something the user wrote. Answering a run forks it (the run is
/// over), and the fork copies that prompt too. The app hides the prompt and shows one row per reminder.
public enum Reminder {
    /// How the instance's cron prompt starts. Matched on this prefix only: the rest of the text changes between
    /// versions of the instance.
    public static let cronPromptPrefix = "[IMPORTANT: You are running as a scheduled cron job"

    /// How the message starts that the sidecar sends in a conversation when a reminder asked for there fires
    /// (`hermes-sidecar`, `reminders::DELIVERY_PREFIX`): `[SCHEDULED REMINDER: <name>]`, a note for the agent,
    /// a blank line, then the reminder. Stored as a user message, but the user did not write it.
    public static let deliveryPrefix = "[SCHEDULED REMINDER"

    /// The banner for a reminder delivered into a conversation: its label (`Reminder · <name>`) and the reminder
    /// text, or `nil` when `content` is not such a message.
    public static func deliveredReminder(in content: String?) -> (label: String, text: String)? {
        guard let content, content.hasPrefix(deliveryPrefix) else { return nil }
        let firstLine = content.prefix { $0 != "\n" }
        var name = firstLine.dropFirst(deliveryPrefix.count)
        if name.hasPrefix(":") { name = name.dropFirst() }
        if name.hasSuffix("]") { name = name.dropLast() }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let label = trimmed.isEmpty ? "Reminder" : "Reminder · \(trimmed)"
        let text = content.range(of: "\n\n").map { String(content[$0.upperBound...]) } ?? ""
        return (label, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// What a reminder row says before its text is loaded.
    public static let placeholderPreview = "Reminder"

    /// Whether `text` is the instance's cron prompt.
    public static func isCronPrompt(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.drop(while: \.isWhitespace).hasPrefix(cronPromptPrefix)
    }

    /// `sessions` with each reminder collapsed to its most recent session (by `last_active`, else start). The
    /// cron session and older forks of a reminder are left out; other sessions, user forks of normal
    /// conversations included, are kept as they are. A fork whose parent is not in `sessions` is looked at
    /// alone: nothing more is fetched.
    public static func collapsing(_ sessions: [RemoteSession]) -> [RemoteSession] {
        let chains = Chains(sessions)
        var latest: [String: RemoteSession] = [:]
        for session in sessions {
            guard let key = chains.reminderKey(of: session) else { continue }
            if let kept = latest[key], !isMoreRecent(session, than: kept) { continue }
            latest[key] = session
        }
        let kept = Set(latest.values.map(\.id))
        return sessions.filter { chains.reminderKey(of: $0) == nil || kept.contains($0.id) }
    }

    /// The most recent session of the reminder that `sessionID` belongs to, among `sessions`: the latest fork
    /// of a cron session once it was answered. `nil` when `sessions` holds no session of that reminder other
    /// than, possibly, `sessionID` itself.
    public static func latestSession(of sessionID: String, in sessions: [RemoteSession]) -> RemoteSession? {
        let chains = Chains(sessions)
        // The run itself may be missing from `sessions`: its forks still name it as their ancestor.
        let key = sessions.first { $0.id == sessionID }.flatMap { chains.reminderKey(of: $0) } ?? sessionID
        return sessions
            .filter { chains.reminderKey(of: $0) == key }
            .max { isMoreRecent($1, than: $0) }
    }

    /// Whether `session` is a reminder: a cron session, a fork whose chain goes back to one in `sessions`, or a
    /// fork whose preview is the cron prompt (its parent not loaded).
    public static func isReminder(_ session: RemoteSession, in sessions: [RemoteSession]) -> Bool {
        Chains(sessions).reminderKey(of: session) != nil
    }

    /// `true` when `lhs` was active after `rhs`. Sessions without a date count as the oldest; ties go to the
    /// greater id, so the choice is stable.
    static func isMoreRecent(_ lhs: RemoteSession, than rhs: RemoteSession) -> Bool {
        switch (lhs.lastActive ?? lhs.startedAt, rhs.lastActive ?? rhs.startedAt) {
        case let (left?, right?) where left != right:
            left > right
        case (_?, nil):
            true
        case (nil, _?):
            false
        default:
            lhs.id > rhs.id
        }
    }

    /// The fork chains of a set of sessions, by id.
    private struct Chains {
        let byID: [String: RemoteSession]

        init(_ sessions: [RemoteSession]) {
            byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// The id shared by every session of the reminder `session` belongs to, or `nil` when it is not a
        /// reminder: the oldest ancestor in the set, or the id of its parent when that parent is not loaded
        /// (so that sibling forks of a run not loaded still collapse).
        func reminderKey(of session: RemoteSession) -> String? {
            var chain = [session]
            var visited: Set<String> = [session.id]
            while let parentID = chain.last?.parentSessionID, let parent = byID[parentID],
                  visited.insert(parentID).inserted {
                chain.append(parent)
            }
            guard chain.contains(where: \.isReminderOnItsOwn) else { return nil }
            let oldest = chain[chain.count - 1]
            return oldest.parentSessionID.flatMap { byID[$0] == nil ? $0 : nil } ?? oldest.id
        }
    }
}

extension RemoteSession {
    /// Whether this session alone shows it is a reminder: a cron session, or a fork whose first message is the
    /// cron prompt (a fork copies the messages of the run).
    public var isReminderOnItsOwn: Bool {
        source == Self.cronSource || (parentSessionID != nil && Reminder.isCronPrompt(preview))
    }

    /// The preview to show for this session: `Reminder.placeholderPreview` instead of the cron prompt, since the
    /// reminder text (the first reply) is not in the list.
    public var displayPreview: String? {
        Reminder.isCronPrompt(preview) ? Reminder.placeholderPreview : preview
    }
}

extension RemoteSession {
    /// This fork, with what it shares with `original` filled in when the instance's answer left it out: the parent
    /// id and the preview (a fork copies the messages, cron prompt included). Lets a reminder's first fork show
    /// as the reminder before the list is reloaded.
    func filling(forkOf original: RemoteSession) -> RemoteSession {
        guard original.isReminderOnItsOwn, parentSessionID == nil || preview == nil else { return self }
        return RemoteSession(
            id: id, title: title, startedAt: startedAt, lastActive: lastActive, pinned: pinned, source: source,
            parentSessionID: parentSessionID ?? original.id, preview: preview ?? original.preview
        )
    }
}

extension String {
    /// The title without the ` #<n>` the instance appends to a fork's title.
    var withoutForkNumber: String {
        guard let hash = range(of: " #", options: .backwards) else { return self }
        let number = self[hash.upperBound...]
        guard !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber) else { return self }
        return String(self[..<hash.lowerBound])
    }
}
