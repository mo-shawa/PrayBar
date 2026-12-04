import XCTest
@testable import PrayBarCore

final class DisplayStopTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private func schedule(_ day: Date, shift: TimeInterval = 0) -> DaySchedule {
        let prayers = zip(PrayerName.allCases, [5, 12, 15, 18, 20]).map {
            PrayerEntry(name: $0, time: day.addingTimeInterval(Double($1 * 3600) + shift))
        }
        return DaySchedule(day: day, prayers: prayers, sunrise: day.addingTimeInterval(6 * 3600 + shift))!
    }

    func testFajrWindowUsesSunriseAtExactBoundariesAndLeavesRemindersOnDhuhr() throws {
        let day = schedule(now)
        let snap = ScheduleSnapshot(previous: nil, today: day, tomorrow: nil, rollover: now.addingTimeInterval(86400), calendar: .current)
        let fajr = day.prayers[0].time, sunrise = try XCTUnwrap(day.sunrise)
        XCTAssertEqual(snap.upcomingStop(at: fajr.addingTimeInterval(-1))?.stop, .prayer(.fajr))
        XCTAssertEqual(snap.upcomingStop(at: fajr)?.stop, .sunrise)
        XCTAssertEqual(snap.upcomingStop(at: sunrise.addingTimeInterval(-1))?.time, sunrise)
        XCTAssertEqual(snap.upcomingStop(at: sunrise)?.stop, .prayer(.dhuhr))
        XCTAssertEqual(Indicator.nextUpdate(now: fajr, snapshot: snap, mode: .clock), sunrise)
        XCTAssertEqual(snap.nextPrayer(at: fajr)?.name, .dhuhr)
        let plan = PrayerNotifications.plan(snapshot: snap, preferences: .init(atPrayer: true, beforePrayer: true), now: now)
        XCTAssertEqual(plan.count, 10)
        XCTAssertFalse(plan.contains { $0.prayer.time == sunrise })
    }

    func testAfterIshaSelectsTheWholeTomorrowTimetable() {
        let day = schedule(now), next = schedule(now.addingTimeInterval(86400))
        let snap = ScheduleSnapshot(previous: nil, today: day, tomorrow: next, rollover: next.day, calendar: .current)
        let result = snap.upcomingStop(at: day.prayers.last!.time)
        XCTAssertEqual(result?.stop, .prayer(.fajr))
        XCTAssertEqual(result?.timetable, next)
    }

    func testTiedPreviousIshaAndCurrentFajrKeepTheCandidateDayPriority() {
        let previous = schedule(now.addingTimeInterval(-86400), shift: 9 * 3600)
        let today = schedule(now)
        let snapshot = ScheduleSnapshot(previous: previous, today: today, tomorrow: nil, rollover: now.addingTimeInterval(86400), calendar: .current)
        let beforeFajr = today.prayers[0].time.addingTimeInterval(-60)
        XCTAssertEqual(previous.prayers.last?.time, today.prayers[0].time)
        XCTAssertEqual(snapshot.nextPrayer(at: beforeFajr)?.name, .fajr)
        XCTAssertEqual(snapshot.upcomingStop(at: beforeFajr)?.stop, .prayer(.fajr))
    }

    func testPreviousEveningAndMissingCurrentDay() {
        let yesterday = schedule(now.addingTimeInterval(-86400), shift: 6 * 3600)
        let today = schedule(now)
        let snap = ScheduleSnapshot(previous: yesterday, today: today, tomorrow: nil, rollover: now.addingTimeInterval(86400), calendar: .current)
        XCTAssertEqual(snap.upcomingStop(at: now)?.stop, .prayer(.isha))
        XCTAssertEqual(snap.upcomingStop(at: now)?.timetable, yesterday)
        XCTAssertNil(ScheduleSnapshot(previous: yesterday, today: nil, tomorrow: today, rollover: now, calendar: .current).upcomingStop(at: now))
    }
}
