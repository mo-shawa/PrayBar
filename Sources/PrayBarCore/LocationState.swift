import Foundation

public struct LocationFix: Codable, Equatable {
    public let point: GeoPoint
    public let acquiredAt: Date
    public let timeZoneIdentifier: String?
    public init(point: GeoPoint, acquiredAt: Date, timeZoneIdentifier: String? = nil) {
        self.point = point
        self.acquiredAt = acquiredAt
        self.timeZoneIdentifier = timeZoneIdentifier
    }
    public func isInDifferentZone(from systemTimeZone: TimeZone) -> Bool {
        timeZoneIdentifier.map { $0 != systemTimeZone.identifier } ?? false
    }
    public var isValid: Bool { point.isValid && acquiredAt.timeIntervalSince1970.isFinite }
    public func isStale(at now: Date) -> Bool {
        let age = now.timeIntervalSince(acquiredAt)
        return !isValid || age < -60 || age >= LocationRequestState.staleAfter
    }
}

// Small request gate shared by the real Core Location adapter and deterministic tests.
public struct LocationRequestState {
    public static let staleAfter: TimeInterval = 24 * 60 * 60
    public static let timeout: TimeInterval = 30
    public static func resumesOnWake(systemSleeping: Bool, displaysSleeping: Bool, waitingForTravel: Bool) -> Bool {
        !systemSleeping && (!displaysSleeping || waitingForTravel)
    }

    public func needsRefreshOnWake(at now: Date, deferred: Bool, in zone: TimeZone) -> Bool {
        deferred || needsConfirmation(in: zone) || cache?.isStale(at: now) != false
    }

    public func needsConfirmation(in zone: TimeZone) -> Bool {
        cache?.isInDifferentZone(from: zone) == true
    }

    public var waitingTitle: String { "Prayer · Waiting for location" }
    public static func retryDelay(afterFailures: Int) -> TimeInterval {
        [60, 120, 300, 900][min(max(0, afterFailures - 1), 3)]
    }
    public private(set) var activeID: UInt64?
    public private(set) var cache: LocationFix?
    public private(set) var lastLookupFailed = false
    public private(set) var status = "Location has not been requested."
    private var generation: UInt64 = 0
    public init(cache: LocationFix? = nil) { self.cache = cache?.isValid == true ? cache : nil }

    public func shouldRetryTravel(in zone: TimeZone, systemSleeping: Bool, permissionBlocked: Bool) -> Bool {
        needsConfirmation(in: zone) && activeID == nil && !systemSleeping && !permissionBlocked
    }

    @discardableResult public mutating func begin() -> UInt64? {
        guard activeID == nil else { return nil }
        generation &+= 1
        activeID = generation
        status = "Finding location…"
        return generation
    }
    public mutating func cancel() {
        if activeID != nil {
            status = "Location lookup cancelled." + (cache == nil ? "" : " Using cached location.")
        }
        activeID = nil; generation &+= 1
    }

    // Old callbacks cannot replace the cache after settings have invalidated their request.
    @discardableResult public mutating func finish(id: UInt64, fix: LocationFix?, failure: String? = nil) -> Bool {
        guard activeID == id else { return false }
        activeID = nil
        lastLookupFailed = fix?.isValid != true
        if let fix, fix.isValid {
            cache = fix
            status = "Location updated."
        } else {
            let reason = failure ?? "Location unavailable."
            let saved = reason == "Couldn't get a fresh location." ? " Using your saved location." : " Using cached location."
            status = reason + (cache == nil ? " Enter a manual location in Settings." : saved)
        }
        return true
    }
}
