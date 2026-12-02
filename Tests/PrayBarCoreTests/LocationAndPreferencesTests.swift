import XCTest
@testable import PrayBarCore

final class LocationAndPreferencesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func fix(at date: Date) -> LocationFix { LocationFix(point: GeoPoint(latitude: 31.95, longitude: 35.93), acquiredAt: date) }

    func testLocationFailureKeepsValidCacheAndExplainsManualOptionWithoutCache() {
        let cached = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: "Asia/Amman")
        var state = LocationRequestState(cache: cached)
        let id = state.begin()!
        XCTAssertFalse(state.needsAttention(at: now))
        XCTAssertTrue(state.finish(id: id, fix: nil, failure: "Permission denied."))
        XCTAssertEqual(state.cache, cached)
        XCTAssertTrue((state.failure != nil))
        XCTAssertTrue(state.needsAttention(at: now), "A failed lookup must be visible, not silent.")
        XCTAssertNil(state.activeID)
        var empty = LocationRequestState()
        XCTAssertTrue(empty.finish(id: empty.begin()!, fix: nil, failure: "Timed out."))
        XCTAssertNil(empty.cache)
        XCTAssertTrue(empty.guidance(zone: .current, now: now).contains("manual location"))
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

    func testSampleGateRejectsPreRequestAndFutureTimestamps() {
        var state = LocationRequestState(cache: fix(at: now))
        _ = state.begin(uptime: 100)
        XCTAssertFalse(state.acceptsSample(at: now.addingTimeInterval(-1), now: now, uptime: 100))
        XCTAssertFalse(state.acceptsSample(at: now.addingTimeInterval(1), now: now, uptime: 100))
        XCTAssertTrue(state.acceptsSample(at: now, now: now, uptime: 100))
        state.cancel()
        XCTAssertFalse(state.acceptsSample(at: now, now: now, uptime: 100))
    }

    func testInterruptedRetryCannotUndoPositiveEvidenceEvenWhenZoneChangesBack() throws {
        let home = TimeZone(identifier: "Asia/Amman")!, away = TimeZone(identifier: "Europe/London")!
        let cached = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: home.identifier)
        var state = LocationRequestState(cache: cached)
        let old = state.begin()!
        XCTAssertTrue(state.observe(zone: away))
        XCTAssertFalse(state.finish(id: old, fix: cached), "An in-flight callback from the old zone has already lost authority.")
        state.finish(id: state.begin()!, fix: nil)
        XCTAssertNotNil(state.retryDelay)
        state.cancel() // Still in the retry delay, no intervening begin().
        XCTAssertTrue(state.observe(zone: home))
        let restored = try JSONDecoder().decode(LocationFix.self, from: JSONEncoder().encode(state.cache))
        XCTAssertNil(Preferences().inputs(cache: restored, systemTimeZone: home))
        state.finish(id: state.begin()!, fix: cached)
        XCTAssertEqual(Preferences().inputs(cache: state.cache, systemTimeZone: home)?.point, cached.point)
    }

    func testDenialKeepsSameZoneScheduleAndOffersManualRecovery() {
        let zone = TimeZone(identifier: "Asia/Amman")!
        let cached = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: zone.identifier)
        var state = LocationRequestState(cache: cached)
        state.finish(id: state.begin()!, fix: nil, failure: "Location permission denied.", retryable: false)
        XCTAssertNotNil(state.retryDelay)
        XCTAssertNotNil(Preferences().inputs(cache: state.cache, systemTimeZone: zone))
        XCTAssertTrue(state.guidance(zone: zone, now: now).contains("manual location"))
    }

    func testAgeBoundaryStartsOneCheckAndFailureHandsOffToRetryTimer() {
        var state = LocationRequestState(cache: fix(at: now))
        let deadline = now.addingTimeInterval(LocationRequestState.staleAfter)
        XCTAssertFalse(state.shouldRefreshStaleFix(at: deadline.addingTimeInterval(-1)))
        XCTAssertTrue(state.shouldRefreshStaleFix(at: deadline))
        let id = state.begin()!
        XCTAssertFalse(state.shouldRefreshStaleFix(at: deadline))
        state.finish(id: id, fix: nil)
        XCTAssertFalse(state.shouldRefreshStaleFix(at: deadline))
        XCTAssertEqual(state.retryDelay, 30)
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

    func testFailedLookupStaysVisibleThroughCancellationUntilASuccess() {
        var state = LocationRequestState(cache: fix(at: now))
        XCTAssertTrue(state.finish(id: state.begin()!, fix: nil, failure: "Timed out."))
        _ = state.begin(); state.cancel() // Sleep or a settings change interrupts the retry.
        XCTAssertTrue((state.failure != nil))
        XCTAssertTrue(state.needsAttention(at: now))
        XCTAssertTrue(state.finish(id: state.begin()!, fix: LocationFix(point: fix(at: now).point, acquiredAt: now.addingTimeInterval(60), timeZoneIdentifier: "Asia/Amman")))
        XCTAssertFalse((state.failure != nil))
        XCTAssertFalse(state.needsAttention(at: now.addingTimeInterval(60)))
        XCTAssertTrue(state.needsAttention(at: now.addingTimeInterval(60 + LocationRequestState.staleAfter)), "A day-old fix is in doubt even without a failure.")
        XCTAssertFalse(LocationRequestState().needsAttention(at: now), "No location at all is a different state with its own title.")
    }

    func testAutomaticModeRefusesAFixFoundUnderAnotherTimeZone() {
        let amman = TimeZone(identifier: "Asia/Amman")!, riyadh = TimeZone(identifier: "Asia/Riyadh")!
        let preferences = Preferences() // Automatic location.
        let ammanFix = LocationFix(point: GeoPoint(latitude: 31.95, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: "Asia/Amman")
        XCTAssertEqual(preferences.inputs(cache: ammanFix, systemTimeZone: amman)?.point, ammanFix.point)
        // Same UTC offset, different place: the old fix must not be paired with the new zone.
        XCTAssertNil(preferences.inputs(cache: ammanFix, systemTimeZone: riyadh))
        // A legacy fix still decodes, but cannot establish which zone it belongs to.
        XCTAssertNil(preferences.inputs(cache: fix(at: now), systemTimeZone: riyadh))
        // Manual mode never consults the automatic fix.
        var manual = preferences
        manual.locationMode = .manual
        manual.manualPoint = GeoPoint(latitude: 21.42, longitude: 39.83)
        manual.manualTimeZone = "Asia/Riyadh"
        XCTAssertEqual(manual.inputs(cache: ammanFix, systemTimeZone: amman)?.timeZone, riyadh)
    }

    func testSavedFixWithoutTimeZoneStillDecodesAndNewFixRoundTrips() throws {
        let legacy = Data(#"{"point":{"latitude":31.95,"longitude":35.93},"acquiredAt":800000000}"#.utf8)
        let decoded = try JSONDecoder().decode(LocationFix.self, from: legacy)
        XCTAssertNil(decoded.timeZoneIdentifier)
        XCTAssertTrue(decoded.isValid)
        let current = LocationFix(point: GeoPoint(latitude: 31.95, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: "Asia/Amman")
        XCTAssertEqual(try JSONDecoder().decode(LocationFix.self, from: JSONEncoder().encode(current)), current)
    }

    func testEveryFreshReadingUsesItsMeasuredPointAndAMaterialMoveNeedsZoneConfirmation() {
        let saved = LocationFix(point: GeoPoint(latitude: 31.9810, longitude: 35.8611), acquiredAt: now, timeZoneIdentifier: "Asia/Amman")
        var state = LocationRequestState(cache: saved)
        // About 500 m away: same place, newer timestamp.
        let jitter = LocationFix(point: GeoPoint(latitude: 31.9850, longitude: 35.8640), acquiredAt: now.addingTimeInterval(3600), timeZoneIdentifier: "Asia/Amman")
        XCTAssertTrue(state.finish(id: state.begin()!, fix: jitter))
        XCTAssertEqual(state.cache?.point, jitter.point)
        XCTAssertEqual(state.cache?.acquiredAt, jitter.acquiredAt)
        // Zarqa is about 25 km away: a real move.
        let moved = LocationFix(point: GeoPoint(latitude: 32.0728, longitude: 36.0880), acquiredAt: now.addingTimeInterval(7200), timeZoneIdentifier: "Asia/Amman")
        XCTAssertTrue(state.finish(id: state.begin()!, fix: moved))
        XCTAssertEqual(state.cache?.point, moved.point)
        XCTAssertEqual(state.cache?.requirement, .confirmZone)
        XCTAssertEqual(GeoPoint(latitude: 0, longitude: 0).distance(to: GeoPoint(latitude: 0, longitude: 1)), 111_195, accuracy: 10)
    }

    func testZoneConfirmationMustMatchExactlyWhatWasPresented() throws {
        let zone = TimeZone(identifier: "Asia/Amman")!
        let home = LocationFix(point: fix(at: now).point, acquiredAt: now, timeZoneIdentifier: zone.identifier)
        var state = LocationRequestState(cache: home)
        func reading(_ longitude: Double) -> LocationFix {
            LocationFix(point: .init(latitude: 51.5, longitude: longitude), acquiredAt: now, timeZoneIdentifier: zone.identifier)
        }
        state.finish(id: state.begin()!, fix: reading(0))
        let presented = try XCTUnwrap(state.cache)
        XCTAssertTrue(state.guidance(zone: zone, now: now).contains("Confirm the time zone"))
        state.finish(id: state.begin()!, fix: reading(0.05))
        XCTAssertFalse(state.confirmZone(for: presented, zone: zone, now: presented.acquiredAt))
        let current = try XCTUnwrap(state.cache)
        XCTAssertFalse(state.confirmZone(for: current, zone: TimeZone(identifier: "Europe/London")!, now: current.acquiredAt))
        XCTAssertTrue(state.confirmZone(for: current, zone: zone, now: current.acquiredAt))
        XCTAssertEqual(Preferences().inputs(cache: state.cache, systemTimeZone: zone)?.point, current.point)
    }
    func testImpreciseApparentMoveKeepsRequestOpenForABetterReading() {
        let zone = "Asia/Amman"
        let home = LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: zone, horizontalAccuracy: 1_000)
        let uncertain = LocationFix(point: .init(latitude: 31.98, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: zone, horizontalAccuracy: 5_000)
        var state = LocationRequestState(cache: home)
        let id = state.begin()!
        XCTAssertFalse(state.finish(id: id, fix: uncertain))
        XCTAssertEqual(state.cache, home)
        XCTAssertEqual(state.activeID, id)
        XCTAssertTrue(state.finish(id: id, fix: home))
    }

    func testSeveralNearbyReadingsCannotWalkTheConfirmedLocationAcrossTown() {
        var state = LocationRequestState(cache: LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: "Asia/Amman"))
        for lat in [31.96, 31.97] {
            let fix = LocationFix(point: .init(latitude: lat, longitude: 35.93), acquiredAt: now, timeZoneIdentifier: "Asia/Amman")
            state.finish(id: state.begin()!, fix: fix)
        }
        XCTAssertEqual(state.cache?.requirement, .confirmZone)
    }
}
