import Foundation
import HermesAPI

/// How the app lets the user say when a recurring Scheduled Task runs: three simple choices, and the
/// instance's own text for everything else.
///
/// The instance stores a schedule as a cron expression or as an interval in minutes, and takes a string when
/// a task is changed (`0 9 * * 1-5`, `every 2h`). A choice is read from the first and written as the second.
/// A schedule that is not exactly one of the simple choices reads as `.advanced`, so that saving a task
/// without touching its schedule never changes it.
public enum ScheduleChoice: Equatable, Sendable {
    public enum Unit: String, Sendable, CaseIterable {
        case minutes, hours
    }

    /// Every `every` minutes or hours, counted from the last Run.
    case interval(every: Int, unit: Unit)
    /// Every day at this time, in the instance's time zone.
    case daily(hour: Int, minute: Int)
    /// On these days at this time. Days are cron's: 0 is Sunday, 6 is Saturday.
    case weekly(weekdays: Set<Int>, hour: Int, minute: Int)
    /// The text the instance understands, as it is.
    case advanced(String)

    /// The choice that says the same as `schedule`.
    public init(_ schedule: TaskSchedule) {
        if schedule.kind == "interval", let minutes = schedule.minutes, minutes > 0 {
            self = minutes.isMultiple(of: 60)
                ? .interval(every: minutes / 60, unit: .hours)
                : .interval(every: minutes, unit: .minutes)
            return
        }
        let text = (schedule.expr ?? schedule.display ?? "").trimmingCharacters(in: .whitespaces)
        self = Self.simple(cron: text) ?? .advanced(text)
    }

    /// The string to send to the instance for this choice.
    public var hermesText: String {
        switch self {
        case .interval(let every, let unit):
            "every \(max(1, every))\(unit == .hours ? "h" : "m")"
        case .daily(let hour, let minute):
            "\(minute) \(hour) * * *"
        case .weekly(let weekdays, let hour, let minute):
            "\(minute) \(hour) * * \(weekdays.sorted().map(String.init).joined(separator: ","))"
        case .advanced(let text):
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Whether the choice can be sent: a weekly one needs a day, an advanced one a text.
    public var isComplete: Bool {
        switch self {
        case .interval(let every, _): every >= 1
        case .daily: true
        case .weekly(let weekdays, _, _): !weekdays.isEmpty
        case .advanced(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The schedule in words, for a row or under the form: "Every 2 hours", "Every day at 08:00",
    /// "Mon, Wed at 18:30". An advanced schedule shows as its text.
    public var words: String {
        switch self {
        case .interval(let every, let unit):
            let noun = unit == .hours ? "hour" : "minute"
            return every == 1 ? "Every \(noun)" : "Every \(every) \(noun)s"
        case .daily(let hour, let minute):
            return "Every day at \(Self.clock(hour, minute))"
        case .weekly(let weekdays, let hour, let minute):
            if weekdays.count == 7 { return "Every day at \(Self.clock(hour, minute))" }
            // Monday first, Sunday last.
            let days = weekdays.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { Self.weekdayNames[$0 % 7] }
            return "\(days.isEmpty ? "No day" : days.joined(separator: ", ")) at \(Self.clock(hour, minute))"
        case .advanced(let text):
            return text
        }
    }

    /// Short names of cron's days, 0 (Sunday) to 6.
    public static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    static func clock(_ hour: Int, _ minute: Int) -> String {
        let pad = { (value: Int) in value < 10 ? "0\(value)" : "\(value)" }
        return "\(pad(hour)):\(pad(minute))"
    }

    /// The daily or weekly choice that is exactly this cron expression, or `nil`.
    private static func simple(cron: String) -> ScheduleChoice? {
        let fields = cron.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*",
              let minute = Int(fields[0]), (0...59).contains(minute),
              let hour = Int(fields[1]), (0...23).contains(hour)
        else { return nil }
        if fields[4] == "*" {
            return .daily(hour: hour, minute: minute)
        }
        guard let weekdays = weekdays(fields[4]) else { return nil }
        return .weekly(weekdays: weekdays, hour: hour, minute: minute)
    }

    /// The days of a cron day-of-week field made of numbers, lists and ranges (`1-5`, `1,3,5`, `0,6`). Names
    /// and steps are left to the advanced field.
    private static func weekdays(_ field: String) -> Set<Int>? {
        var days: Set<Int> = []
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            switch bounds.count {
            case 1:
                guard let day = bounds[0], (0...7).contains(day) else { return nil }
                days.insert(day % 7)
            case 2:
                guard let first = bounds[0], let last = bounds[1], first <= last, first >= 0, last <= 7
                else { return nil }
                for day in first...last { days.insert(day % 7) }
            default:
                return nil
            }
        }
        return days.isEmpty ? nil : days
    }
}

extension RecurringTask {
    /// The task's schedule in words.
    public var scheduleWords: String {
        let choice = ScheduleChoice(schedule)
        if case .advanced(let text) = choice {
            return schedule.display ?? (text.isEmpty ? schedule.kind : text)
        }
        return choice.words
    }
}
