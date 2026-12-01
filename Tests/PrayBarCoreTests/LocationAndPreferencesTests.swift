import CoreLocation
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

final class LocationAndPreferencesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func fix(at date: Date) -> LocationFix { LocationFix(point: GeoPoint(latitude: 31.95, longitude: 35.93), acquiredAt: date) }

    func testLocationFailureKeepsValidCacheAndExplainsManualOptionWithoutCache() {
        let cached = fix(at: now)
        var state = LocationRequestState(cache: cached)
        let id = state.begin()!
        XCTAssertTrue(state.finish(id: id, fix: nil, failure: "Permission denied."))
        XCTAssertEqual(state.cache, cached)
        XCTAssertTrue(state.status.contains("Using cached location"))
        XCTAssertNil(state.activeID)
        var empty = LocationRequestState()
        XCTAssertTrue(empty.finish(id: empty.begin()!, fix: nil, failure: "Timed out."))
        XCTAssertNil(empty.cache)
        XCTAssertTrue(empty.status.contains("manual location"))
    }

    func testOverlappingRequestsDeduplicateAndCancelledResultsAreIgnored() {
        var state = LocationRequestState()
        let old = state.begin()!
        XCTAssertNil(state.begin())
        state.cancel() // Manual-mode switch or any configuration change.
        let current = state.begin()!
        XCTAssertNotEqual(old, current)
        XCTAssertFalse(state.finish(id: old, fix: fix(at: now)))
        XCTAssertNil(state.cache)
        XCTAssertEqual(state.activeID, current)
        XCTAssertTrue(state.finish(id: current, fix: fix(at: now)))
        XCTAssertEqual(state.cache, fix(at: now))
        XCTAssertFalse(state.finish(id: current, fix: fix(at: now.addingTimeInterval(10))))
    }

    func testCacheStalenessHasDocumentedBoundAndHandlesClockGoingBackwards() {
        XCTAssertFalse(fix(at: now).isStale(at: now.addingTimeInterval(24 * 3600 - 1)))
        XCTAssertTrue(fix(at: now).isStale(at: now.addingTimeInterval(24 * 3600)))
        XCTAssertTrue(fix(at: now).isStale(at: now.addingTimeInterval(-120)))
        let invalid = LocationFix(point: GeoPoint(latitude: 200, longitude: 0), acquiredAt: now)
        XCTAssertNil(LocationRequestState(cache: invalid).cache)
        var state = LocationRequestState(cache: fix(at: now))
        XCTAssertTrue(state.finish(id: state.begin()!, fix: invalid))
        XCTAssertEqual(state.cache, fix(at: now))
    }

    func testManualValidationAndExplicitTimeZoneSelection() {
        var preferences = Preferences()
        XCTAssertNil(preferences.inputs(cache: nil, systemTimeZone: TimeZone(identifier: "America/Toronto")!))
        XCTAssertEqual(preferences.activeTimeZone(system: TimeZone(identifier: "America/Toronto")!)?.identifier, "America/Toronto")
        preferences.locationMode = .manual
        XCTAssertNotNil(preferences.validationError)
        preferences.manualPoint = GeoPoint(latitude: 31.95, longitude: 35.93)
        preferences.manualTimeZone = "not/a-zone"
        XCTAssertNotNil(preferences.validationError)
        preferences.manualTimeZone = "Asia/Amman"
        XCTAssertNil(preferences.validationError)
        XCTAssertEqual(preferences.inputs(cache: nil, systemTimeZone: TimeZone(identifier: "America/Toronto")!)?.timeZone.identifier, "Asia/Amman")
    }

    func testPreferenceAndLocationPersistenceRoundTripAndMissingConfiguration() {
        let name = "PrayBarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        XCTAssertNil(store.loadPreferences())
        XCTAssertNil(store.loadFix())
        var preferences = Preferences()
        preferences.locationMode = .manual
        preferences.manualPoint = GeoPoint(latitude: 31.95, longitude: 35.93)
        preferences.asr = .hanafi
        preferences.displayMode = .countdown
        store.save(preferences); store.save(fix(at: now))
        XCTAssertEqual(store.loadPreferences(), preferences)
        XCTAssertEqual(store.loadFix(), fix(at: now))
        defaults.set(Data("broken".utf8), forKey: "preferences.v1")
        XCTAssertNil(store.loadPreferences())
    }

    func testFreshLaunchWorksWithExplicitDefaultsAndOffersSettingsAfterFixOnlyOnce() {
        let name = "PrayBarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        let preferences = store.startupPreferences()
        XCTAssertEqual(preferences.locationMode, .automatic)
        XCTAssertEqual(preferences.displayMode, .countdown)
        XCTAssertEqual(preferences.asr, .standard)
        XCTAssertEqual(preferences.method, .muslimWorldLeague)
        XCTAssertNil(preferences.validationError)
        XCTAssertFalse(preferences.notifications.isEnabled)
        XCTAssertEqual(preferences.notifications.reminderMinutes, 10)
        XCTAssertTrue(store.shouldOfferSettings)
        XCTAssertEqual(store.startupPreferences(), preferences)
        store.didOfferSettings()
        XCTAssertFalse(store.shouldOfferSettings)
        XCTAssertEqual(store.startupPreferences(), preferences)
        XCTAssertFalse(store.shouldOfferSettings)
    }

    func testOldSavedConfigurationDecodesWithoutNotificationKeysOrChangingChoices() throws {
        var original = Preferences()
        original.displayMode = .clock
        original.asr = .hanafi
        original.locationMode = .manual
        original.manualPoint = GeoPoint(latitude: 43.65, longitude: -79.38)
        original.manualTimeZone = "America/Toronto"
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "notifications")
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.notifications.isEnabled)
    }

    func testSameZoneCacheKeepsDrivingTheScheduleDuringAWakeFailureAndSleep() {
        let amman = TimeZone(identifier: "Asia/Amman")!
        let cached = LocationFix(point: fix(at: now).point, acquiredAt: now.addingTimeInterval(-86_401), timeZoneIdentifier: amman.identifier)
        var state = LocationRequestState(cache: cached)
        let preferences = Preferences()
        let original = preferences.inputs(cache: cached, systemTimeZone: amman)
        XCTAssertNotNil(original)
        for denied in [false, true] {
            let id = state.begin()!
            XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: amman), original)
            XCTAssertTrue(state.finish(id: id, fix: nil, failure: denied ? "Location permission denied." : "Timed out."))
            XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: amman), original)
            XCTAssertFalse(state.shouldRetryTravel(in: amman, systemSleeping: false, permissionBlocked: denied))
        }
        state.begin()
        state.cancel()
        XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: amman), original)
    }

    func testZoneMismatchSurvivesCancellationRelaunchAndFailureUntilAReadingArrives() {
        let amman = TimeZone(identifier: "Asia/Amman")!
        let london = TimeZone(identifier: "Europe/London")!
        let saved = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: amman.identifier)
        let name = "PrayBarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        store.save(saved)
        var state = LocationRequestState(cache: store.loadFix())
        let preferences = Preferences()
        XCTAssertNil(preferences.inputs(cache: state.cache, systemTimeZone: london))
        let cancelled = state.begin()!
        XCTAssertFalse(state.shouldRetryTravel(in: london, systemSleeping: false, permissionBlocked: false))
        state.cancel()
        XCTAssertFalse(state.finish(id: cancelled, fix: saved))
        XCTAssertTrue(state.finish(id: state.begin()!, fix: nil, failure: "Location lookup failed."))
        XCTAssertNil(preferences.inputs(cache: state.cache, systemTimeZone: london))
        XCTAssertTrue(state.shouldRetryTravel(in: london, systemSleeping: false, permissionBlocked: false))
        XCTAssertFalse(state.shouldRetryTravel(in: london, systemSleeping: true, permissionBlocked: false))
        XCTAssertFalse(state.shouldRetryTravel(in: london, systemSleeping: false, permissionBlocked: true))
        XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: amman)?.point, saved.point)

        let new = LocationFix(point: GeoPoint(latitude: 51.5074, longitude: -0.1278), acquiredAt: now, timeZoneIdentifier: london.identifier)
        XCTAssertTrue(state.finish(id: state.begin()!, fix: new))
        XCTAssertEqual(preferences.inputs(cache: state.cache, systemTimeZone: london)?.point, new.point)
        XCTAssertFalse(state.shouldRetryTravel(in: london, systemSleeping: false, permissionBlocked: false))
    }

    func testFreshSameZoneReadingUsesTheMeasuredPointAndManualLocationIgnoresIt() {
        let zone = TimeZone(identifier: "Atlantic/Reykjavik")!
        let old = LocationFix(point: GeoPoint(latitude: 65.720, longitude: -18.10), acquiredAt: now, timeZoneIdentifier: zone.identifier)
        let new = LocationFix(point: GeoPoint(latitude: 65.736, longitude: -18.10), acquiredAt: now, timeZoneIdentifier: zone.identifier)
        var state = LocationRequestState(cache: old)
        var preferences = Preferences()
        let before = preferences.inputs(cache: state.cache, systemTimeZone: zone)!
        XCTAssertTrue(state.finish(id: state.begin()!, fix: new))
        let after = preferences.inputs(cache: state.cache, systemTimeZone: zone)!
        XCTAssertEqual(after.point, new.point)

        let day = before.calendar.date(from: DateComponents(year: 2026, month: 6, day: 21))!
        XCTAssertNotNil(PrayerCalculator.calculate(day: day, inputs: before))
        XCTAssertNil(PrayerCalculator.calculate(day: day, inputs: after))

        preferences.locationMode = .manual
        preferences.manualPoint = old.point
        preferences.manualTimeZone = zone.identifier
        XCTAssertEqual(preferences.inputs(cache: new, systemTimeZone: TimeZone(identifier: "Europe/London")!), before)
    }

    func testMinimalFreshReadingSurvivesBackwardCorrectionDuringRequest() throws {
        for stamp in [now.addingTimeInterval(-7200), now.addingTimeInterval(86_400)] {
            let reading = CLLocation(coordinate: .init(latitude: 51.5, longitude: -0.12), altitude: 0,
                                     horizontalAccuracy: 10, verticalAccuracy: -1, timestamp: stamp)
            let invalid = CLLocation(coordinate: .init(latitude: 0, longitude: 0), altitude: 0,
                                     horizontalAccuracy: -1, verticalAccuracy: -1, timestamp: now)
            let fix = try XCTUnwrap(LocationProvider.reading(from: [reading, invalid], zone: "Europe/London"))
            XCTAssertEqual(fix.acquiredAt, stamp)
            XCTAssertEqual(fix.point, GeoPoint(latitude: 51.5, longitude: -0.12))
            XCTAssertEqual(fix.timeZoneIdentifier, "Europe/London")
        }
    }

    func testMinimalDistinctZoneNamesWithIdenticalRulesSuspendTheTimetable() throws {
        for (from, to) in [("Africa/Abidjan", "Atlantic/Reykjavik"), ("Africa/Accra", "Africa/Abidjan"),
                           ("Europe/Kiev", "Europe/Kyiv")] {
            let saved = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: from)
            let zone = try XCTUnwrap(TimeZone(identifier: to))
            XCTAssertNil(Preferences().inputs(cache: saved, systemTimeZone: zone))
        }
    }

    func testWakeUsesThePublicFreshMissingStaleAndDeferredRules() {
        let zone = TimeZone(identifier: "Asia/Amman")!
        let state = LocationRequestState(cache: fix(at: now))
        XCTAssertFalse(state.needsRefreshOnWake(at: now, deferred: false, in: zone))
        XCTAssertTrue(state.needsRefreshOnWake(at: now, deferred: true, in: zone))
        XCTAssertTrue(state.needsRefreshOnWake(at: now.addingTimeInterval(86_400), deferred: false, in: zone))
        XCTAssertTrue(LocationRequestState().needsRefreshOnWake(at: now, deferred: false, in: zone))
        XCTAssertFalse(LocationRequestState.resumesOnWake(systemSleeping: false, displaysSleeping: true, waitingForTravel: false))
        XCTAssertTrue(LocationRequestState.resumesOnWake(systemSleeping: false, displaysSleeping: true, waitingForTravel: true))
        XCTAssertFalse(LocationRequestState.resumesOnWake(systemSleeping: true, displaysSleeping: false, waitingForTravel: true))
        XCTAssertEqual((1...6).map(LocationRequestState.retryDelay), [60, 120, 300, 900, 900, 900])
    }

    func testLegacyOfflineUpgradeRecordsStartupZoneAndKeepsThePublicTimetable() throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("""
            {"point":{"latitude":40.7128,"longitude":-74.006},"acquiredAt":817000000}
            """.utf8), forKey: "location.v1")
        let store = PreferenceStore(defaults: defaults)
        let old = try XCTUnwrap(store.loadFix())
        XCTAssertNil(old.timeZoneIdentifier)
        let newYork = TimeZone(identifier: "America/New_York")!
        let london = TimeZone(identifier: "Europe/London")!
        let restored = try XCTUnwrap(store.startupFix(in: newYork))
        XCTAssertEqual(restored.timeZoneIdentifier, newYork.identifier)
        XCTAssertEqual(restored.point, old.point)
        XCTAssertEqual(restored.acquiredAt, old.acquiredAt)
        XCTAssertEqual(Preferences().inputs(cache: restored, systemTimeZone: newYork)?.point, old.point)
        let relaunched = PreferenceStore(defaults: defaults).startupFix(in: london)
        XCTAssertEqual(relaunched?.timeZoneIdentifier, newYork.identifier)
        XCTAssertNil(Preferences().inputs(cache: relaunched, systemTimeZone: london))
    }
}
