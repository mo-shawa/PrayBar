import Foundation

public struct LocationFix: Codable, Equatable, Sendable {
    public let point: GeoPoint
    public let acquiredAt: Date
    public let timeZoneIdentifier: String?
    public let horizontalAccuracy: Double?
    // The anchor stays fixed across small readings. Calculations always use the measured point.
    fileprivate var placeAnchor: GeoPoint?
    public var confirmedCenter: GeoPoint { placeAnchor ?? point }
    public enum Requirement: String, Codable, Sendable { case freshReading, confirmZone, freshReadingAndZone }
    public var requirement: Requirement?

    public init(point: GeoPoint, acquiredAt: Date, timeZoneIdentifier: String? = nil, horizontalAccuracy: Double? = nil) {
        self.point = point
        self.acquiredAt = acquiredAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.horizontalAccuracy = horizontalAccuracy
    }

    private enum CodingKeys: String, CodingKey { case point, acquiredAt, timeZoneIdentifier, requirement, horizontalAccuracy, placeAnchor }
    private enum OldKeys: String, CodingKey { case timeZoneUnconfirmedUntil }
    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        point = try data.decode(GeoPoint.self, forKey: .point)
        acquiredAt = try data.decode(Date.self, forKey: .acquiredAt)
        timeZoneIdentifier = try data.decodeIfPresent(String.self, forKey: .timeZoneIdentifier)
        horizontalAccuracy = try data.decodeIfPresent(Double.self, forKey: .horizontalAccuracy)
        placeAnchor = try data.decodeIfPresent(GeoPoint.self, forKey: .placeAnchor)
        requirement = try data.decodeIfPresent(Requirement.self, forKey: .requirement)
        if try decoder.container(keyedBy: OldKeys.self).decodeIfPresent(Date.self, forKey: .timeZoneUnconfirmedUntil) != nil {
            requirement = .confirmZone
        }
    }

    public var isValid: Bool { point.isValid && acquiredAt.timeIntervalSince1970.isFinite }
    public func isUsable(in zone: TimeZone) -> Bool { isValid && requirement == nil && timeZoneIdentifier == zone.identifier }
    public func isStale(at now: Date) -> Bool {
        let age = now.timeIntervalSince(acquiredAt)
        return !isValid || age < -60 || age >= LocationRequestState.staleAfter
    }
}

public struct LocationRequestState {
    public static let staleAfter: TimeInterval = 24 * 60 * 60
    public static let timeout: TimeInterval = 30
    public static let samePlaceRadius: Double = 2_000
    public private(set) var activeID: UInt64?
    public private(set) var cache: LocationFix?
    public private(set) var failure: String?
    public private(set) var retryDelay: TimeInterval?
    private var startedUptime: TimeInterval = 0
    private var generation: UInt64 = 0
    private var observedZone: String?

    public init(cache: LocationFix? = nil) { self.cache = cache?.isValid == true ? cache : nil }

    // A zone change is evidence even if a second change restores the old zone before a reading.
    @discardableResult public mutating func observe(zone: TimeZone) -> Bool {
        let previous = observedZone ?? cache?.timeZoneIdentifier
        observedZone = zone.identifier
        guard let previous, previous != zone.identifier else { return false }
        activeID = nil
        let zoneWasUnconfirmed = cache?.requirement == .confirmZone || cache?.requirement == .freshReadingAndZone
        cache?.requirement = zoneWasUnconfirmed ? .freshReadingAndZone : .freshReading
        return true
    }

    public func shouldRefreshStaleFix(at now: Date) -> Bool {
        activeID == nil && retryDelay == nil && cache?.isStale(at: now) == true
    }

    public func acceptsSample(at timestamp: Date, now: Date, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return activeID != nil && age >= 0 && age <= min(Self.timeout, max(0, uptime - startedUptime))
    }

    @discardableResult public mutating func begin(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> UInt64? {
        guard activeID == nil else { return nil }
        generation &+= 1
        activeID = generation
        startedUptime = uptime
        retryDelay = nil
        return generation
    }

    public mutating func cancel() { activeID = nil }

    @discardableResult public mutating func finish(id: UInt64, fix: LocationFix?, failure reason: String? = nil, retryable: Bool = true) -> Bool {
        guard activeID == id else { return false }
        guard var fix, fix.isValid else {
            activeID = nil
            retryDelay = failure == nil && retryable ? 30 : 300
            failure = reason ?? "Location unavailable."
            return true
        }
        if let old = cache, let zone = old.timeZoneIdentifier, zone == fix.timeZoneIdentifier {
            let distance = old.confirmedCenter.distance(to: fix.point)
            if distance > Self.samePlaceRadius {
                let uncertainty = (old.horizontalAccuracy ?? 0) + (fix.horizontalAccuracy ?? 0)
                guard distance > uncertainty else { return false } // Keep listening until the timeout.
                fix.requirement = .confirmZone
            } else {
                if old.requirement == .confirmZone || old.requirement == .freshReadingAndZone { fix.requirement = .confirmZone }
                if old.confirmedCenter != fix.point { fix.placeAnchor = old.confirmedCenter }
            }
        }
        activeID = nil
        cache = fix
        observedZone = fix.timeZoneIdentifier
        failure = nil
        retryDelay = nil
        return true
    }

    @discardableResult public mutating func confirmZone(for presented: LocationFix, zone: TimeZone, now: Date) -> Bool {
        guard let cache, cache.requirement == .confirmZone, presented == cache, !cache.isStale(at: now),
              cache.timeZoneIdentifier == zone.identifier else { return false }
        self.cache?.requirement = nil
        return true
    }

    public func needsAttention(at now: Date) -> Bool {
        guard let cache else { return false }
        return failure != nil || cache.requirement != nil || cache.timeZoneIdentifier == nil || cache.isStale(at: now)
    }

    public func guidance(zone: TimeZone, now: Date) -> String {
        if let cache, cache.requirement == .confirmZone, cache.timeZoneIdentifier == zone.identifier, !cache.isStale(at: now) {
            return "New location found. Confirm the time zone below, or change it in System Settings → Date & Time."
        }
        let remedy = "Choose Refresh Location or enter a manual location in Settings."
        let reason = failure.map { $0 + (activeID == nil ? " PrayBar will retry. " : " Checking again. ") } ?? ""
        if let cache, cache.isUsable(in: zone) {
            if failure != nil || cache.isStale(at: now) { return reason + "Using your last confirmed location. " + remedy }
            return activeID == nil ? "Using your confirmed location." : "Checking location. Using your last confirmed location."
        }
        if cache?.timeZoneIdentifier == nil, cache != nil, cache?.requirement == nil {
            return reason + "Checking the location saved by an earlier version. " + remedy
        }
        let checking = activeID != nil ? "Finding your location." : "Waiting for a new location."
        return reason + checking + " " + remedy
    }
}
