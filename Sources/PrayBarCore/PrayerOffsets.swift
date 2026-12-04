import Foundation

// Whole minutes the user adds to each calculated prayer so PrayBar shows the times their mosque follows.
public struct PrayerOffsets: Codable, Equatable {
    public static let range = -30...30
    public var fajr = 0, dhuhr = 0, asr = 0, maghrib = 0, isha = 0
    public init() {}

    public subscript(name: PrayerName) -> Int {
        get {
            switch name {
            case .fajr: return fajr
            case .dhuhr: return dhuhr
            case .asr: return asr
            case .maghrib: return maghrib
            case .isha: return isha
            }
        }
        set {
            switch name {
            case .fajr: fajr = newValue
            case .dhuhr: dhuhr = newValue
            case .asr: asr = newValue
            case .maghrib: maghrib = newValue
            case .isha: isha = newValue
            }
        }
    }
    public var isZero: Bool { PrayerName.allCases.allSatisfy { self[$0] == 0 } }
    public var isValid: Bool { PrayerName.allCases.allSatisfy { Self.range.contains(self[$0]) } }
    // "Maghrib +6 · Isha +5", or nil when nothing is offset.
    public var summary: String? {
        let parts = PrayerName.allCases.filter { self[$0] != 0 }.map { "\($0.rawValue) \(Self.signed(self[$0]))" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    public static func signed(_ minutes: Int) -> String { minutes > 0 ? "+\(minutes)" : "\(minutes)" }
}

public struct PrayerPlace: Codable, Equatable, Sendable {
    public let point: GeoPoint
    public let zone: String

    public init(point: GeoPoint, zone: String) { self.point = point; self.zone = zone }

    public func contains(_ other: Self) -> Bool {
        zone == other.zone && point.distance(to: other.point) <= LocationRequestState.samePlaceRadius
    }
}

public struct MosqueAdjustments: Codable, Equatable {
    public let place: PrayerPlace
    public internal(set) var offsets: PrayerOffsets
}

public enum MosqueTimeError: Error, Equatable {
    case unreadable, skippedClockTime, repeatedClockTime
    case tooFar(minutes: Int)
}

public enum MosqueTime {
    // The offset that turns a calculated time into the clock time a user typed from their mosque's timetable.
    // A clock entry is always literal 24-hour time, including noon and midnight.
    public static func offset(typed: String, calculated: Date, timeZone: TimeZone) -> Result<Int, MosqueTimeError> {
        let parts = typed.trimmingCharacters(in: .whitespaces).split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "." })
        guard parts.count == 2, parts[1].count == 2, (1...2).contains(parts[0].count),
              parts.allSatisfy({ $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute) else {
            return .failure(.unreadable)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let clock = calendar.dateComponents([.hour, .minute], from: calculated)
        let base = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
        // Take the nearest civil midnight crossing, then check the actual instants at DST.
        let raw = hour * 60 + minute - base
        let nearest = raw > 720 ? raw - 1440 : (raw < -720 ? raw + 1440 : raw)
        // A timetable uses wall time, while the offset shifts an absolute instant.
        // At a clock change the matching instant can be across a skipped or repeated hour.
        let window = Double(PrayerOffsets.range.upperBound * 60)
        if timeZone.secondsFromGMT(for: calculated.addingTimeInterval(-window)) != timeZone.secondsFromGMT(for: calculated.addingTimeInterval(window)) {
            let matches = PrayerOffsets.range.filter { offset in
                let shifted = calendar.dateComponents([.hour, .minute], from: calculated.addingTimeInterval(Double(offset * 60)))
                return shifted.minute == minute && shifted.hour == hour
            }
            if matches.count > 1 { return .failure(.repeatedClockTime) }
            if let offset = matches.first { return .success(offset) }
            if PrayerOffsets.range.contains(nearest) { return .failure(.skippedClockTime) }
        }
        return PrayerOffsets.range.contains(nearest) ? .success(nearest) : .failure(.tooFar(minutes: nearest))
    }
}

// Only a reading obtained for this Settings session (or explicit manual coordinates)
// can be used to measure a new adjustment. Display/reminder eligibility is independent.
public struct MosqueBaseline {
    public let mode: LocationMode
    public let inputs: ScheduleInputs
    public let day: DaySchedule

    public init?(preferences: Preferences, settingsFix: LocationFix?, systemZone: TimeZone, now: Date) {
        if preferences.locationMode == .automatic {
            guard let fix = settingsFix, (0...900).contains(now.timeIntervalSince(fix.acquiredAt)) else { return nil }
        }
        guard let inputs = preferences.inputs(cache: settingsFix, systemTimeZone: systemZone) else { return nil }
        let plain = ScheduleInputs(point: inputs.point, timeZone: inputs.timeZone, method: inputs.method, asr: inputs.asr)
        guard let day = PrayerCalculator.calculate(day: now, inputs: plain) else { return nil }
        self.inputs = inputs
        self.day = day
        mode = preferences.locationMode
    }

    public func time(_ prayer: PrayerName) -> Date? { day.prayers.first { $0.name == prayer }?.time }

    fileprivate func matches(_ other: Self, for prayer: PrayerName) -> Bool {
        mode == other.mode && inputs.place.contains(other.inputs.place) && inputs.method == other.inputs.method
            && inputs.asr == other.inputs.asr && day.day == other.day.day && time(prayer) == other.time(prayer)
    }
}

public struct MosqueEdits {
    public enum Value { case clock(String), minutes(Int) }
    private struct Edit { let value: Value; let basis: MosqueBaseline }
    private var edits: [PrayerName: Edit] = [:]
    public init() {}
    public var isEmpty: Bool { edits.isEmpty }
    public func value(for name: PrayerName) -> Value? { edits[name]?.value }

    public mutating func set(_ value: Value, for name: PrayerName, using basis: MosqueBaseline) {
        edits[name] = Edit(value: value, basis: basis)
    }
    public mutating func discard(_ name: PrayerName) { edits[name] = nil }

    public func save(into preferences: inout Preferences, using current: MosqueBaseline?, now: Date) -> String? {
        guard !edits.isEmpty else { return nil }
        guard let current else {
            return "A current timetable is needed for these mosque edits. Refresh Location, enter a manual location, or discard the edits to save your other settings."
        }
        var offsets = current.inputs.offsets
        for name in PrayerName.allCases {
            guard let edit = edits[name] else { continue }
            guard edit.basis.matches(current, for: name) else {
                return "The place, date or calculation for \(name.rawValue) changed. Re-enter that adjustment for the current timetable or discard it."
            }
            switch edit.value {
            case .minutes(let value): offsets[name] = value
            case .clock(let text):
                guard let calculated = current.time(name) else { return "No calculated start for \(name.rawValue) today. Discard its edit or check your calculation in Settings." }
                switch MosqueTime.offset(typed: text, calculated: calculated, timeZone: current.inputs.timeZone) {
                case .success(let value): offsets[name] = value
                case .failure(.unreadable): return "Enter a valid local 24-hour time for \(name.rawValue), such as 17:39, or discard that edit."
                case .failure(.skippedClockTime): return "The clock skips that local time today. Check the printed time for \(name.rawValue) or discard the edit."
                case .failure(.repeatedClockTime): return "That time occurs twice today. Use the minute stepper to choose how far to move \(name.rawValue) from its calculated start."
                case .failure(.tooFar(let minutes)):
                    return "\(name.rawValue) differs by \(abs(minutes)) minutes. Check the mosque’s start time and location, or use an adjustment within 30 minutes."
                }
            }
        }
        guard offsets.isValid else { return "Choose an adjustment within 30 minutes of the calculated start." }
        let input = current.inputs
        let proposed = ScheduleInputs(point: input.point, timeZone: input.timeZone, method: input.method, asr: input.asr, offsets: offsets)
        let snapshot = ScheduleCache().snapshot(at: now, inputs: proposed)
        let days = [snapshot.previous, snapshot.today, snapshot.tomorrow].compactMap { $0 }
        for day in days where day.prayers.contains(where: { $0.time > now }) || day.day >= current.day.day {
            if let warning = day.offsetWarnings.first {
                let date = day.day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: input.timeZone))
                return "\(date): \(warning) Reduce the adjustment before saving."
            }
        }
        preferences.setOffsets(offsets, at: input.place)
        return nil
    }
}
