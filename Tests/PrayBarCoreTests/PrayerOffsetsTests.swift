import XCTest
import Adhan
@testable import PrayBarCore

private let amman = TimeZone(identifier: "Asia/Amman")!
private let london = TimeZone(identifier: "Europe/London")!
private func day(_ month: Int, _ dayOfMonth: Int, _ hour: Int = 12, _ minute: Int = 0, zone: TimeZone = amman) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: 2026, month: month, day: dayOfMonth, hour: hour, minute: minute))!
}
private func automatic(offsets: PrayerOffsets, setFor zone: TimeZone = amman) -> Preferences {
    var preferences = Preferences()
    preferences.setOffsets(offsets, at: PrayerPlace(point: ammanFix.point, zone: zone.identifier))
    return preferences
}
private let ammanFix = LocationFix(point: GeoPoint(latitude: 31.95, longitude: 35.93), acquiredAt: Date(), timeZoneIdentifier: "Asia/Amman")

final class PrayerOffsetsTests: XCTestCase {
    func testOffsetsMoveOnlyTheirOwnPrayerByWholeMinutes() throws {
        var offsets = PrayerOffsets()
        offsets.maghrib = 6; offsets.isha = -3
        let point = GeoPoint(latitude: 31.95, longitude: 35.93)
        let plain = try XCTUnwrap(PrayerCalculator.calculate(day: day(11, 26), inputs: ScheduleInputs(point: point, timeZone: amman, method: .muslimWorldLeague, asr: .standard)))
        let shifted = try XCTUnwrap(PrayerCalculator.calculate(day: day(11, 26), inputs: ScheduleInputs(point: point, timeZone: amman, method: .muslimWorldLeague, asr: .standard, offsets: offsets)))
        let moved = zip(plain.prayers, shifted.prayers).map { $1.time.timeIntervalSince($0.time) / 60 }
        XCTAssertEqual(moved, [0, 0, 0, 6, -3])
    }

    func testAdjustedTimetableAndBothAlertsAgreeForEveryMethodAndAsr() throws {
        let start = day(2, 25, 0)
        var offsets = PrayerOffsets()
        for (prayer, offset) in zip(PrayerName.allCases, [-4, 2, 3, -2, 5]) { offsets[prayer] = offset }
        let cache = ScheduleCache()
        for method in CalculationMethod.selectable {
            for asr in [AsrConvention.standard, .hanafi] {
                let base = ScheduleInputs(point: ammanFix.point, timeZone: amman, method: method, asr: asr)
                let adjusted = ScheduleInputs(point: base.point, timeZone: amman, method: method, asr: asr, offsets: offsets)
                let original = try XCTUnwrap(cache.snapshot(at: start, inputs: base).today)
                let snapshot = cache.snapshot(at: start, inputs: adjusted)
                let events = PrayerNotifications.plan(snapshot: snapshot, preferences: .init(atPrayer: true, beforePrayer: true), now: start)
                for (plain, shifted) in zip(original.prayers, try XCTUnwrap(snapshot.today).prayers) {
                    XCTAssertEqual(shifted.time, plain.time.addingTimeInterval(Double(offsets[plain.name] * 60)), method.label)
                    XCTAssertEqual(events.filter { $0.prayer == shifted }.map(\.date), [shifted.time.addingTimeInterval(-600), shifted.time])
                }
            }
        }
    }

    func testMosqueTimeUsesElapsedMinutesAcrossAClockChange() throws {
        let toronto = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        let before = day(3, 8, 1, 55, zone: toronto)
        XCTAssertEqual(MosqueTime.offset(typed: "03:05", calculated: before, timeZone: toronto), .success(10))
        XCTAssertEqual(MosqueTime.offset(typed: "02:05", calculated: before, timeZone: toronto), .failure(.skippedClockTime))
    }

    func testRepeatedClockTimeWithTwoPossibleOffsetsRequiresAnExplicitChoice() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        let fallback = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T06:00:00Z"))
        // Both 30 minutes before and 30 minutes after show 01:30 on the fall-back morning.
        XCTAssertEqual(MosqueTime.offset(typed: "01:30", calculated: fallback, timeZone: zone), .failure(.repeatedClockTime))
        let before = fallback.addingTimeInterval(-300)
        XCTAssertEqual(MosqueTime.offset(typed: "01:05", calculated: before, timeZone: zone), .success(10))
    }

    func testExplicitMorningTimeIsNeverSilentlyReadAsAfternoon() {
        XCTAssertEqual(MosqueTime.offset(typed: "05:39", calculated: day(11, 26, 17, 39), timeZone: amman), .failure(.tooFar(minutes: -720)))
        XCTAssertEqual(MosqueTime.offset(typed: "00:05", calculated: day(11, 26, 12, 5), timeZone: amman), .failure(.tooFar(minutes: -720)))
    }

    func testUmmAlQuraRamadanIshaAddsToTheUserOffset() throws {
        var offsets = PrayerOffsets()
        offsets.isha = 5
        let inputs = ScheduleInputs(point: GeoPoint(latitude: 21.42, longitude: 39.83), timeZone: TimeZone(identifier: "Asia/Riyadh")!, method: .ummAlQura, asr: .standard, offsets: offsets)
        let ramadan = try XCTUnwrap(PrayerCalculator.calculate(day: day(2, 25, zone: inputs.timeZone), inputs: inputs))
        XCTAssertEqual(ramadan.prayers[4].time.timeIntervalSince(ramadan.prayers[3].time), (120 + 5) * 60)
    }

    func testSavingSettingsMovesOnlyEditedOffsets() throws {
        var home = PrayerOffsets()
        home.maghrib = 6; home.fajr = -2
        var preferences = automatic(offsets: home)
        let foreign = LocationFix(point: .init(latitude: 51.5, longitude: -0.12), acquiredAt: day(11, 30), timeZoneIdentifier: london.identifier)
        let basis = try XCTUnwrap(MosqueBaseline(preferences: preferences, settingsFix: foreign, systemZone: london, now: foreign.acquiredAt))
        XCTAssertTrue(basis.inputs.offsets.isZero)
        var edit = MosqueEdits()
        edit.set(.minutes(4), for: .isha, using: basis)
        XCTAssertNil(edit.save(into: &preferences, using: basis, now: foreign.acquiredAt))
        var expected = PrayerOffsets(); expected.isha = 4
        XCTAssertEqual(preferences.inputs(cache: foreign, systemTimeZone: london)?.offsets, expected)
        XCTAssertEqual(preferences.inputs(cache: ammanFix, systemTimeZone: amman)?.offsets, home)
        // Explicitly entering the same value as home is a real edit here too.
        let again = try XCTUnwrap(MosqueBaseline(preferences: preferences, settingsFix: foreign, systemZone: london, now: foreign.acquiredAt))
        edit = MosqueEdits()
        edit.set(.minutes(6), for: .maghrib, using: again)
        XCTAssertNil(edit.save(into: &preferences, using: again, now: foreign.acquiredAt))
        expected.maghrib = 6
        XCTAssertEqual(preferences.inputs(cache: foreign, systemTimeZone: london)?.offsets, expected)
    }

    func testFarMoveNeverBorrowsHomeOffsetsEvenAfterTheZoneIsConfirmed() throws {
        var home = PrayerOffsets(); home.maghrib = 7
        let preferences = automatic(offsets: home)
        var state = LocationRequestState(cache: ammanFix)
        state.finish(id: state.begin()!, fix: LocationFix(point: .init(latitude: 51.5, longitude: -0.12), acquiredAt: day(11, 30), timeZoneIdentifier: amman.identifier))
        XCTAssertNil(preferences.inputs(cache: state.cache, systemTimeZone: amman))
        let fresh = try XCTUnwrap(state.cache)
        XCTAssertTrue(state.confirmZone(for: fresh, zone: amman, now: fresh.acquiredAt))
        XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: amman)?.offsets, PrayerOffsets())
        XCTAssertEqual(preferences.inputs(cache: ammanFix, systemTimeZone: amman)?.offsets, home)
    }

    func testManualCoordinatesOwnTheOffsetsIndependentlyOfMacZone() throws {
        var home = PrayerOffsets(); home.maghrib = 6
        var preferences = automatic(offsets: home)
        preferences.locationMode = .manual
        preferences.manualPoint = ammanFix.point; preferences.manualTimeZone = amman.identifier
        XCTAssertEqual(preferences.inputs(cache: nil, systemTimeZone: london)?.offsets, home)
        preferences.manualPoint = GeoPoint(latitude: 32.07, longitude: 36.09)
        XCTAssertEqual(preferences.inputs(cache: nil, systemTimeZone: amman)?.offsets, PrayerOffsets())
    }

    func testOldPreferencesDecodeWithoutGuessingWhereAnOffsetWasEntered() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences())) as? [String: Any])
        json.removeValue(forKey: "mosques")
        json["offsetsTimeZone"] = amman.identifier
        json["offsets"] = ["maghrib": 6, "fajr": 0, "dhuhr": 0, "asr": 0, "isha": 0]
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.inputs(cache: ammanFix, systemTimeZone: amman)?.offsets, PrayerOffsets())
        let kept = automatic(offsets: { var o = PrayerOffsets(); o.fajr = -2; return o }())
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(kept)), kept)
    }

    func testSummaryListsOnlyOffsetPrayers() {
        var offsets = PrayerOffsets()
        XCTAssertNil(offsets.summary)
        offsets.maghrib = 6; offsets.fajr = -2
        XCTAssertEqual(offsets.summary, "Fajr -2 · Maghrib +6")
    }

    func testSaveDistinguishesMissingChangedMalformedAndDistantEditsAndCanDiscardOne() throws {
        let now = day(11, 30)
        var preferences = Preferences()
        preferences.locationMode = .manual
        preferences.manualTimeZone = amman.identifier; preferences.manualPoint = ammanFix.point
        let basis = try XCTUnwrap(MosqueBaseline(preferences: preferences, settingsFix: nil, systemZone: amman, now: now))
        var edits = MosqueEdits()
        edits.set(.minutes(2), for: .asr, using: basis)
        edits.set(.clock("aa"), for: .fajr, using: basis)
        XCTAssertTrue(edits.save(into: &preferences, using: nil, now: now)?.contains("current timetable") == true)
        XCTAssertTrue(edits.save(into: &preferences, using: basis, now: now)?.contains("24-hour") == true)
        edits.set(.clock("12:55"), for: .fajr, using: basis)
        XCTAssertTrue(edits.save(into: &preferences, using: basis, now: now)?.contains("30 minutes") == true)
        preferences.manualPoint = .init(latitude: 33, longitude: 36)
        let moved = try XCTUnwrap(MosqueBaseline(preferences: preferences, settingsFix: nil, systemZone: amman, now: now))
        XCTAssertTrue(edits.save(into: &preferences, using: moved, now: now)?.contains("changed") == true)
        edits.discard(.fajr)
        preferences.manualPoint = ammanFix.point
        XCTAssertNil(edits.save(into: &preferences, using: basis, now: now))
        XCTAssertEqual(preferences.inputs(cache: nil, systemTimeZone: amman)?.offsets.asr, 2)
        XCTAssertEqual(preferences.inputs(cache: nil, systemTimeZone: amman)?.offsets.fajr, 0)
    }

    func testSaveRejectsStepperOrClockReversalAndLeavesStoredTimesAlone() throws {
        var preferences = Preferences()
        preferences.locationMode = .manual
        preferences.manualTimeZone = "Atlantic/Reykjavik"; preferences.manualPoint = .init(latitude: 64.15, longitude: -21.94)
        let now = day(6, 21, zone: TimeZone(identifier: preferences.manualTimeZone)!)
        let basis = try XCTUnwrap(MosqueBaseline(preferences: preferences, settingsFix: nil, systemZone: amman, now: now))
        for value in [MosqueEdits.Value.minutes(30), .clock("00:34"), .minutes(31)] {
            var edits = MosqueEdits()
            edits.set(value, for: .maghrib, using: basis)
            XCTAssertNotNil(edits.save(into: &preferences, using: basis, now: now))
            XCTAssertTrue(preferences.mosques.isEmpty)
        }
    }

    func testTypedMosqueTimeBecomesAnOffset() {
        let maghrib = day(11, 26, 17, 33)
        XCTAssertEqual(MosqueTime.offset(typed: "17:39", calculated: maghrib, timeZone: amman), .success(6))
        XCTAssertEqual(MosqueTime.offset(typed: " 17.30 ", calculated: maghrib, timeZone: amman), .success(-3))
        XCTAssertEqual(MosqueTime.offset(typed: "5:39", calculated: maghrib, timeZone: amman), .failure(.tooFar(minutes: -714)))
        XCTAssertEqual(MosqueTime.offset(typed: "05:28", calculated: day(11, 26, 5, 33), timeZone: amman), .success(-5))
        XCTAssertEqual(MosqueTime.offset(typed: "12:10", calculated: day(11, 26, 12, 5), timeZone: amman), .success(5))
        XCTAssertEqual(MosqueTime.offset(typed: "12:10", calculated: day(11, 26, 0, 5), timeZone: amman), .failure(.tooFar(minutes: -715)))
        XCTAssertEqual(MosqueTime.offset(typed: "00:05", calculated: day(11, 26, 23, 58), timeZone: amman), .success(7))
    }

    func testTypedMosqueTimeRejectsUnreadableOrDistantTimes() {
        let maghrib = day(11, 26, 17, 33)
        XCTAssertEqual(MosqueTime.offset(typed: "18:30", calculated: maghrib, timeZone: amman), .failure(.tooFar(minutes: 57)))
        for text in ["", "abc", "17:3", "1739", "25:00", "17:60", "17:39:00", "17::39", ":17:39", "17:39.", "+5:39"] {
            XCTAssertEqual(MosqueTime.offset(typed: text, calculated: maghrib, timeZone: amman), .failure(.unreadable), text)
        }
    }
}
