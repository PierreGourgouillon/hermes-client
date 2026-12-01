import Foundation
import HermesAPI
import Testing

@testable import HermesChat

@Suite("ScheduleChoice")
struct ScheduleChoiceTests {
    private func cron(_ expr: String) -> TaskSchedule {
        TaskSchedule(kind: "cron", expr: expr, display: expr)
    }

    @Test("an interval reads as hours when it is whole hours, else as minutes")
    func interval() {
        #expect(ScheduleChoice(TaskSchedule(kind: "interval", minutes: 120)) == .interval(every: 2, unit: .hours))
        #expect(ScheduleChoice(TaskSchedule(kind: "interval", minutes: 90)) == .interval(every: 90, unit: .minutes))
        #expect(ScheduleChoice(TaskSchedule(kind: "interval", minutes: 2)) == .interval(every: 2, unit: .minutes))
    }

    @Test("a cron expression at one time of every day is the daily choice")
    func daily() {
        #expect(ScheduleChoice(cron("0 8 * * *")) == .daily(hour: 8, minute: 0))
        #expect(ScheduleChoice(cron(" 30  18 * * * ")) == .daily(hour: 18, minute: 30))
    }

    @Test("a cron expression at one time on listed days is the weekly choice; 7 is Sunday")
    func weekly() {
        #expect(ScheduleChoice(cron("0 9 * * 1-5")) == .weekly(weekdays: [1, 2, 3, 4, 5], hour: 9, minute: 0))
        #expect(ScheduleChoice(cron("15 7 * * 1,3,5")) == .weekly(weekdays: [1, 3, 5], hour: 7, minute: 15))
        #expect(ScheduleChoice(cron("0 10 * * 6,7")) == .weekly(weekdays: [0, 6], hour: 10, minute: 0))
    }

    @Test("anything else is advanced, with the instance's text", arguments: [
        "*/5 * * * *", "0 8 1 * *", "0 8,20 * * *", "0 8 * * MON", "0 8 * * 1-9", "0 25 * * *", "@daily", "0 8 * *",
    ])
    func advanced(expr: String) {
        #expect(ScheduleChoice(cron(expr)) == .advanced(expr))
    }

    @Test("an interval without minutes, or a schedule without an expression, is advanced with what is known")
    func unknown() {
        #expect(ScheduleChoice(TaskSchedule(kind: "interval", display: "every 2h")) == .advanced("every 2h"))
        #expect(ScheduleChoice(TaskSchedule(kind: "cron")) == .advanced(""))
    }

    @Test("a choice is written in the grammar the instance takes")
    func hermesText() {
        #expect(ScheduleChoice.interval(every: 2, unit: .hours).hermesText == "every 2h")
        #expect(ScheduleChoice.interval(every: 2, unit: .minutes).hermesText == "every 2m")
        #expect(ScheduleChoice.daily(hour: 8, minute: 5).hermesText == "5 8 * * *")
        #expect(ScheduleChoice.weekly(weekdays: [5, 1, 3], hour: 18, minute: 30).hermesText == "30 18 * * 1,3,5")
        #expect(ScheduleChoice.advanced("  0 8 1 * *\n").hermesText == "0 8 1 * *")
    }

    @Test("reading a simple cron schedule and writing it back gives the same schedule", arguments: [
        "0 8 * * *", "30 18 * * *", "0 9 * * 1,2,3,4,5", "15 7 * * 0,6",
    ])
    func roundTrip(expr: String) {
        #expect(ScheduleChoice(cron(expr)).hermesText == expr)
    }

    @Test("a weekly choice needs a day and an advanced one a text")
    func completeness() {
        #expect(ScheduleChoice.daily(hour: 8, minute: 0).isComplete)
        #expect(!ScheduleChoice.weekly(weekdays: [], hour: 8, minute: 0).isComplete)
        #expect(!ScheduleChoice.advanced("  ").isComplete)
        #expect(ScheduleChoice.advanced("@daily").isComplete)
        #expect(!ScheduleChoice.interval(every: 0, unit: .hours).isComplete)
    }

    @Test("the schedule in words")
    func words() {
        #expect(ScheduleChoice.interval(every: 2, unit: .hours).words == "Every 2 hours")
        #expect(ScheduleChoice.interval(every: 1, unit: .minutes).words == "Every minute")
        #expect(ScheduleChoice.daily(hour: 8, minute: 0).words == "Every day at 08:00")
        #expect(ScheduleChoice.weekly(weekdays: [0, 1, 5], hour: 18, minute: 30).words == "Mon, Fri, Sun at 18:30")
        #expect(ScheduleChoice.weekly(weekdays: Set(0...6), hour: 9, minute: 0).words == "Every day at 09:00")
        #expect(ScheduleChoice.advanced("0 8 1 * *").words == "0 8 1 * *")
    }

    @Test("a task's schedule in words falls back to the instance's wording when it is not a simple one")
    func taskWords() {
        let monthly = TaskSchedule(kind: "cron", expr: "0 8 1 * *", display: "monthly on the 1st")
        #expect(RecurringTask(id: "a", name: "A", schedule: monthly).scheduleWords == "monthly on the 1st")
        #expect(RecurringTask(id: "b", name: "B", schedule: cron("0 8 * * *")).scheduleWords == "Every day at 08:00")
    }
}
