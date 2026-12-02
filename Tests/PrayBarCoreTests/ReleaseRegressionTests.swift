import Adhan
import XCTest
@testable import PrayBarCore

final class ReleaseRegressionTests: XCTestCase {
    let home = GeoPoint(latitude: 31.95, longitude: 35.93)
    let iceland = GeoPoint(latitude: 65.68, longitude: -18.09)
    let zone = TimeZone(identifier: "Asia/Amman")!
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let alerts = NotificationPreferences(atPrayer: true, beforePrayer: true)

    func local(_ month: Int, _ day: Int, _ zone: String, hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    func testWakeFailureAndCancellationKeepConfirmedPrayerAndAdvanceReminder() throws {
        let fix = LocationFix(point: home, acquiredAt: now, timeZoneIdentifier: zone.identifier)
        var state = LocationRequestState(cache: fix)
        func plan(_ state: LocationRequestState, _ date: Date) -> [PrayerNotification] {
            guard let inputs = Preferences().inputs(cache: state.cache, systemTimeZone: zone) else { return [] }
            return PrayerNotifications.plan(snapshot: ScheduleCache().snapshot(at: date, inputs: inputs), preferences: alerts, now: date)
        }
        let due = try XCTUnwrap(plan(state, now).first { $0.kind == .reminder })
        let both = plan(state, now).filter { $0.prayer == due.prayer }
        XCTAssertEqual(both.count, 2)
        for event in both {
            let wake = event.date.addingTimeInterval(-5)
            let id = state.begin()!
            XCTAssertTrue(plan(state, wake).contains(event))
            state.finish(id: id, fix: nil, failure: "Timed out.")
            XCTAssertTrue(plan(state, wake).contains(event))
            XCTAssertTrue((state.retryDelay != nil))
            state.cancel()
            XCTAssertTrue(plan(state, wake).contains(event))
        }
        let stale = now.addingTimeInterval(25 * 3600)
        XCTAssertFalse(plan(state, stale).isEmpty)
    }

    func testLaunchAndZoneFailuresRetryThroughMultipleTimeoutsAndDenial() {
        var state = LocationRequestState()
        for message in ["Timed out.", "Timed out.", "Location permission denied."] {
            let id = state.begin()!
            state.finish(id: id, fix: nil, failure: message, retryable: !message.contains("denied"))
            XCTAssertTrue((state.retryDelay != nil), message)
        }
    }

    func testBackwardClockDoesNotLockOutACurrentSample() {
        var state = LocationRequestState()
        _ = state.begin(uptime: 10)
        let corrected = now.addingTimeInterval(-115)
        XCTAssertTrue(state.acceptsSample(at: corrected.addingTimeInterval(-2), now: corrected, uptime: 15))
        XCTAssertFalse(state.acceptsSample(at: corrected.addingTimeInterval(-6), now: corrected, uptime: 15))
        XCTAssertFalse(state.acceptsSample(at: now, now: corrected, uptime: 15))
    }

    func testNearPolarBoundaryUsesMeasuredPointAndItsActualAvailability() throws {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        let day = local(6, 21, zone.identifier)
        let first = LocationFix(point: .init(latitude: 65.720, longitude: -18.10), acquiredAt: day, timeZoneIdentifier: zone.identifier)
        let second = LocationFix(point: .init(latitude: 65.736, longitude: -18.10), acquiredAt: day.addingTimeInterval(10), timeZoneIdentifier: zone.identifier)
        var state = LocationRequestState(cache: first)
        let preferences = Preferences()
        XCTAssertNotNil(PrayerCalculator.calculate(day: day, inputs: try XCTUnwrap(preferences.inputs(cache: first, systemTimeZone: zone))))
        XCTAssertNil(PrayerCalculator.calculate(day: day, inputs: try XCTUnwrap(preferences.inputs(cache: second, systemTimeZone: zone))))
        state.finish(id: state.begin()!, fix: second)
        let inputs = try XCTUnwrap(preferences.inputs(cache: state.cache, systemTimeZone: zone))
        XCTAssertEqual(inputs.point, second.point)
        XCTAssertNil(PrayerCalculator.calculate(day: day, inputs: inputs))
    }

    func testLegacyUpgradeUsesFirstMeasuredPointWithoutAnInventedWait() {
        let legacy = LocationFix(point: home, acquiredAt: now)
        var state = LocationRequestState(cache: legacy)
        let london = TimeZone(identifier: "Europe/London")!
        let point = GeoPoint(latitude: 51.50, longitude: -0.12)
        state.finish(id: state.begin()!, fix: LocationFix(point: point, acquiredAt: now, timeZoneIdentifier: london.identifier))
        XCTAssertEqual(Preferences().inputs(cache: state.cache, systemTimeZone: london)?.point, point)
    }

    func testTimeAloneCannotConfirmLondonUnderAStaleAmmanZone() {
        var state = LocationRequestState(cache: LocationFix(point: home, acquiredAt: now, timeZoneIdentifier: zone.identifier))
        state.finish(id: state.begin()!, fix: LocationFix(point: .init(latitude: 51.5, longitude: -0.12), acquiredAt: now, timeZoneIdentifier: zone.identifier))
        state.cancel()
        XCTAssertNil(Preferences().inputs(cache: state.cache, systemTimeZone: zone))
    }

    func testDateLineNoonBelongsToRequestedCivilDayAndRamadanUsesThatDay() throws {
        for (identifier, point) in [("Pacific/Apia", GeoPoint(latitude: -13.8333, longitude: -171.75)),
                                    ("Pacific/Kiritimati", GeoPoint(latitude: 1.87, longitude: -157.43))] {
            let inputs = ScheduleInputs(point: point, timeZone: TimeZone(identifier: identifier)!, method: .ummAlQura, asr: .standard)
            for (month, d, interval) in [(2, 18, 120), (3, 20, 90), (11, 30, 90)] {
                let start = local(month, d, identifier)
                let snapshot = ScheduleCache().snapshot(at: start, inputs: inputs)
                let today = try XCTUnwrap(snapshot.today)
                XCTAssertTrue(inputs.calendar.isDate(today.prayers[1].time, inSameDayAs: start), identifier)
                let actual = PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: start)
                    .filter { $0.kind == .prayer && inputs.calendar.isDate($0.date, inSameDayAs: start) }
                let maghrib = try XCTUnwrap(actual.first { $0.prayer.name == .maghrib })
                let isha = try XCTUnwrap(actual.first { $0.prayer.name == .isha })
                XCTAssertEqual(isha.date.timeIntervalSince(maghrib.date), Double(interval * 60))
            }
        }
    }

    func testSummerFajrAdjustmentCannotReachSunriseInEitherAlert() throws {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        let day = local(6, 21, zone.identifier)
        let plain = ScheduleInputs(point: iceland, timeZone: zone, method: .muslimWorldLeague, asr: .standard)
        var params = plain.method.params
        params.highLatitudeRule = HighLatitudeRule.recommended(for: plain.point.adhan)
        let raw = try XCTUnwrap(PrayerTimes(coordinates: plain.point.adhan, date: plain.calendar.dateComponents([.year,.month,.day], from: day), calculationParameters: params))
        let minutes = Int(raw.sunrise.timeIntervalSince(raw.fajr) / 60)
        XCTAssertTrue((1..<30).contains(minutes))
        for offset in [minutes, 30] {
            var offsets = PrayerOffsets()
            offsets.fajr = offset
            let inputs = ScheduleInputs(point: iceland, timeZone: zone, method: plain.method, asr: plain.asr, offsets: offsets)
            let snapshot = ScheduleCache().snapshot(at: day, inputs: inputs)
            let fajr = try XCTUnwrap(snapshot.today?.prayers.first)
            let reminders = PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: day).filter { $0.prayer == fajr }
            XCTAssertEqual(reminders.count, 2)
            XCTAssertLessThan(fajr.time, raw.sunrise)
            XCTAssertTrue(reminders.allSatisfy { $0.date < raw.sunrise })
        }
    }

    func testReykjavikReversalPreservesUnrelatedCalculatedPrayers() throws {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        let day = local(6, 21, zone.identifier)
        var offsets = PrayerOffsets()
        offsets.maghrib = 30
        let inputs = ScheduleInputs(point: .init(latitude: 64.15, longitude: -21.94), timeZone: zone, method: .muslimWorldLeague, asr: .standard, offsets: offsets)
        let snapshot = ScheduleCache().snapshot(at: day, inputs: inputs)
        let today = try XCTUnwrap(snapshot.today)
        XCTAssertEqual(today.prayers.map(\.name), PrayerName.allCases)
        XCTAssertLessThan(today.prayers[3].time, today.prayers[4].time)
        XCTAssertTrue(PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: day).contains { $0.prayer == today.prayers[1] })
    }

    func testLastQueuedEveningIsCheckedAgainstFollowingFajrAndSurvivesRollover() throws {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        for (d, method) in [(10, CalculationMethod.muslimWorldLeague), (9, .ummAlQura)] {
            var offsets = PrayerOffsets()
            if method == .muslimWorldLeague { offsets.fajr = -30; offsets.isha = 30 }
            let inputs = ScheduleInputs(point: iceland, timeZone: zone, method: method, asr: .standard, offsets: offsets)
            let cache = ScheduleCache()
            let start = local(6, d, zone.identifier)
            let snapshot = cache.snapshot(at: start, inputs: inputs)
            let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: .init(atPrayer: true, beforePrayer: true, reminderMinutes: 120), now: start)
            for evening in [snapshot.today, snapshot.tomorrow] {
                let evening = try XCTUnwrap(evening)
                let next = inputs.calendar.date(byAdding: .day, value: 1, to: evening.day)!
                let rolled = cache.snapshot(at: next, inputs: inputs)
                let fajr = try XCTUnwrap(rolled.today?.prayers.first { $0.name == .fajr })
                if method == .muslimWorldLeague { XCTAssertTrue(evening.prayers.contains { $0.name == .isha }) }
                if let isha = evening.prayers.first(where: { $0.name == .isha }) {
                    XCTAssertLessThan(isha.time, fajr.time)
                    XCTAssertEqual(plan.filter { $0.prayer == isha }.count, 2)
                }
                XCTAssertTrue(PrayerNotifications.plan(snapshot: rolled, preferences: alerts, now: next).contains { $0.prayer.name == .dhuhr })
            }
        }
    }

    func testLaterOffsetDoesNotCreateANewIdentityForTodaysReminder() throws {
        let start = local(11, 30, "America/New_York")
        func reminder(_ minutes: Int) throws -> PrayerNotification {
            var offsets = PrayerOffsets()
            offsets.dhuhr = minutes
            let inputs = ScheduleInputs(point: .init(latitude: 40.71, longitude: -74.00), timeZone: TimeZone(identifier: "America/New_York")!, method: .muslimWorldLeague, asr: .standard, offsets: offsets)
            return try XCTUnwrap(PrayerNotifications.plan(snapshot: ScheduleCache().snapshot(at: start, inputs: inputs), preferences: alerts, now: start).first { $0.prayer.name == .dhuhr && $0.kind == .reminder })
        }
        let prior = try reminder(0), shifted = try reminder(5)
        XCTAssertEqual(shifted.date.timeIntervalSince(prior.date), 300)
        XCTAssertEqual(prior.identifier, shifted.identifier)
    }
    func testPhiladelphiaDoesNotInheritNewYorkMosqueMatch() throws {
        let ny = TimeZone(identifier: "America/New_York")!
        let date = local(11, 30, ny.identifier)
        let first = LocationFix(point: .init(latitude: 40.7128, longitude: -74.006), acquiredAt: date, timeZoneIdentifier: ny.identifier)
        let second = LocationFix(point: .init(latitude: 39.9526, longitude: -75.1652), acquiredAt: date, timeZoneIdentifier: ny.identifier)
        var preferences = Preferences()
        let baseline = try XCTUnwrap(PrayerCalculator.calculate(day: date, inputs: try XCTUnwrap(preferences.inputs(cache: first, systemTimeZone: ny))))
        let dhuhr = baseline.prayers[1]
        let correction = try MosqueTime.offset(typed: "11:50", calculated: dhuhr.time, timeZone: ny).get()
        XCTAssertEqual(correction, 4)
        var offsets = PrayerOffsets(); offsets.dhuhr = correction
        preferences.setOffsets(offsets, at: PrayerPlace(point: first.point, zone: ny.identifier))
        let other = try XCTUnwrap(preferences.inputs(cache: second, systemTimeZone: ny))
        XCTAssertEqual(other.offsets.dhuhr, 0)
        XCTAssertEqual(PrayerCalculator.calculate(day: date, inputs: other)?.prayers[1].time, dhuhr.time.addingTimeInterval(240))
    }

    func testNordicTimetablesKeepAvailablePrayersAtPolarBoundaries() throws {
        for (latitude, longitude, day, expected) in [
            (69.6492, 18.9553, 17, "2026-05-17T23:50:00Z"),
            (67.28, 14.40, 29, "2026-05-30T00:00:00Z")
        ] {
            let config = ScheduleInputs(point: .init(latitude: latitude, longitude: longitude),
                                        timeZone: TimeZone(identifier: "Europe/Oslo")!, method: .ummAlQura, asr: .standard)
            let now = local(5, day, "Europe/Oslo", hour: 12)
            let snapshot = ScheduleCache().snapshot(at: now, inputs: config)
            let isha = try XCTUnwrap(snapshot.today?.prayers.first { $0.name == .isha })
            XCTAssertEqual(isha.time, ISO8601DateFormatter().date(from: expected))
            let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: now)
            XCTAssertEqual(plan.filter { $0.prayer == isha }.map(\.date), [isha.time.addingTimeInterval(-600), isha.time])
        }
        let winter = ScheduleInputs(point: .init(latitude: 67.28, longitude: 14.40), timeZone: TimeZone(identifier: "Europe/Oslo")!,
                                    method: .muslimWorldLeague, asr: .standard)
        let day = try XCTUnwrap(ScheduleCache().snapshot(at: local(12, 21, "Europe/Oslo"), inputs: winter).today)
        XCTAssertEqual(day.time(for: .prayer(.dhuhr)), ISO8601DateFormatter().date(from: "2026-12-21T11:01:00Z"))
        XCTAssertLessThan(try XCTUnwrap(day.sunrise), try XCTUnwrap(day.time(for: .prayer(.dhuhr))))

        let helsinki = ScheduleInputs(point: .init(latitude: 60.1699, longitude: 24.9384), timeZone: TimeZone(identifier: "Europe/Helsinki")!,
                                      method: .tehran, asr: .standard)
        let now = local(5, 26, "Europe/Helsinki", hour: 6)
        let snapshot = ScheduleCache().snapshot(at: now, inputs: helsinki)
        XCTAssertNil(snapshot.today)
        XCTAssertNil(snapshot.upcomingStop(at: now))
        let tomorrow = try XCTUnwrap(snapshot.tomorrow)
        let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: now)
        XCTAssertTrue(plan.contains { $0.prayer == tomorrow.prayers.first })
        XCTAssertTrue(plan.allSatisfy { tomorrow.prayers.contains($0.prayer) || snapshot.previous?.prayers.contains($0.prayer) == true })
    }

    func testUnadjustedFixedIshaAfterFajrIsNotQueued() throws {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        let inputs = ScheduleInputs(point: iceland, timeZone: zone, method: .ummAlQura, asr: .standard)
        let start = local(6, 9, zone.identifier)
        let snapshot = ScheduleCache().snapshot(at: start, inputs: inputs)
        let nextFajr = try XCTUnwrap(snapshot.tomorrow?.prayers.first)
        let invalidIsha = try XCTUnwrap(snapshot.today).day.addingTimeInterval((24 * 60 + 113) * 60)
        XCTAssertGreaterThan(invalidIsha, nextFajr.time)
        let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: alerts, now: start)
        XCTAssertFalse(plan.contains { $0.prayer.name == .isha && $0.prayer.time == invalidIsha })
        XCTAssertTrue(plan.contains { $0.prayer == nextFajr })
    }
    func testNextFajrOnPreviousCivilEveningHasTodaysClockLabel() throws {
        let zone = TimeZone(identifier: "Europe/Oslo")!
        var offsets = PrayerOffsets(); offsets.fajr = -30
        let inputs = ScheduleInputs(point: .init(latitude: 70.3705, longitude: 31.1107), timeZone: zone, method: .muslimWorldLeague, asr: .standard, offsets: offsets)
        let evening = local(7, 29, zone.identifier, hour: 23).addingTimeInterval(52 * 60)
        let snapshot = ScheduleCache().snapshot(at: evening, inputs: inputs)
        let next = try XCTUnwrap(snapshot.nextPrayer(at: evening))
        XCTAssertEqual(next.name, .fajr)
        XCTAssertEqual(next.time.timeIntervalSince(evening), 60)
        XCTAssertTrue(snapshot.tomorrow!.prayers.contains(next))
        XCTAssertEqual(snapshot.nextDayLabel(for: next, at: evening), "Fajr")
    }

    func testDateLineCalendarSkipsTheCivilDateThatNeverOccurred() throws {
        let zone = TimeZone(identifier: "Pacific/Apia")!
        let inputs = ScheduleInputs(point: .init(latitude: -13.8333, longitude: -171.75), timeZone: zone, method: .muslimWorldLeague, asr: .standard)
        let when = try XCTUnwrap(inputs.calendar.date(from: DateComponents(year: 2011, month: 12, day: 29, hour: 12)))
        let cache = ScheduleCache()
        let snapshot = cache.snapshot(at: when, inputs: inputs)
        XCTAssertEqual(inputs.calendar.component(.day, from: snapshot.rollover), 31)
        let tomorrow = try XCTUnwrap(snapshot.tomorrow)
        XCTAssertTrue(inputs.calendar.isDate(tomorrow.prayers[1].time, inSameDayAs: snapshot.rollover))
        XCTAssertEqual(cache.snapshot(at: snapshot.rollover, inputs: inputs).today, tomorrow)
    }
}
