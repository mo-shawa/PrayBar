import Adhan
import XCTest
@testable import PrayBarCore

// Characterize v1.0.1 at the reviewed boundaries. Calculation changes belong in a separate release.
final class PublicTimetableTests: XCTestCase {
    private let both = NotificationPreferences(atPrayer: true, beforePrayer: true)
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private func board(_ point: GeoPoint, _ zone: String, _ method: CalculationMethod, at now: Date) -> ScheduleSnapshot {
        let inputs = ScheduleInputs(point: point, timeZone: TimeZone(identifier: zone)!, method: method, asr: .standard)
        return ScheduleCache().snapshot(at: now, inputs: inputs)
    }

    func testTromsoAndBodoFixedIntervalIshaAndAkureyriOverlapMatchPublicRelease() throws {
        for (point, iso, sunrise, isha) in [
            (GeoPoint(latitude: 69.6492, longitude: 18.9553), "2026-05-17T10:00:00Z", "2026-05-17T22:52:09Z", "2026-05-17T23:50:00Z"),
            (GeoPoint(latitude: 67.28, longitude: 14.40), "2026-05-29T10:00:00Z", "2026-05-29T23:27:33Z", "2026-05-30T00:00:00Z")
        ] {
            let now = date(iso)
            let s = board(point, "Europe/Oslo", .ummAlQura, at: now)
            XCTAssertNil(s.tomorrow)
            XCTAssertEqual(s.today?.prayers.last?.time, date(isha))
            let alerts = PrayerNotifications.plan(snapshot: s, preferences: both, now: now).filter { $0.prayer.name == .isha && $0.prayer.time == date(isha) }
            XCTAssertEqual(alerts.map(\.date), [date(isha).addingTimeInterval(-600), date(isha)])
            XCTAssertGreaterThan(try XCTUnwrap(alerts.first).date, date(sunrise))
        }
        let now = date("2026-06-09T12:00:00Z")
        let s = board(.init(latitude: 65.68, longitude: -18.09), "Atlantic/Reykjavik", .ummAlQura, at: now)
        XCTAssertEqual(s.tomorrow?.prayers.first?.time, date("2026-06-10T01:47:00Z"))
        XCTAssertEqual(s.today?.prayers.last?.time, date("2026-06-10T01:53:00Z"))
    }

    func testHelsinkiTieWithholdsWholePlanAndBodoWinterDhuhrStaysAfterSunrise() {
        let now = date("2026-05-26T03:00:00Z")
        let helsinki = board(.init(latitude: 60.1699, longitude: 24.9384), "Europe/Helsinki", .tehran, at: now)
        XCTAssertNil(helsinki.today)
        XCTAssertNotNil(helsinki.tomorrow)
        XCTAssertNil(helsinki.nextPrayer(at: now))
        XCTAssertTrue(PrayerNotifications.plan(snapshot: helsinki, preferences: both, now: now).isEmpty)
        let winter = board(.init(latitude: 67.28, longitude: 14.40), "Europe/Oslo", .muslimWorldLeague, at: date("2026-12-21T08:00:00Z"))
        XCTAssertEqual(winter.today?.prayers.first { $0.name == .dhuhr }?.time, date("2026-12-21T11:01:00Z")) // Sunrise 10:36 UTC.
    }

    func testDateLineTimetableDateMatchesPublicRelease() {
        for (point, zone) in [(GeoPoint(latitude: -13.8333, longitude: -171.75), "Pacific/Apia"),
                              (GeoPoint(latitude: 1.87, longitude: -157.43), "Pacific/Kiritimati")] {
            let now = date("2026-11-29T18:00:00Z")
            let s = board(point, zone, .muslimWorldLeague, at: now)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: zone)!
            XCTAssertEqual(cal.component(.day, from: now), 30)
            XCTAssertEqual(s.today?.prayers.map { cal.component(.day, from: $0.time) }, [1, 1, 1, 1, 1])
        }
    }
}
