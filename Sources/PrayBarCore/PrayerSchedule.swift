import Foundation
import Adhan

public enum PrayerName: String, CaseIterable { case fajr = "Fajr", dhuhr = "Dhuhr", asr = "Asr", maghrib = "Maghrib", isha = "Isha" }
public struct PrayerEntry: Equatable {
    public let name: PrayerName
    public let time: Date
    public init(name: PrayerName, time: Date) { self.name = name; self.time = time }
}

public struct ScheduleInputs: Equatable {
    public let point: GeoPoint
    public let timeZone: TimeZone
    public let method: CalculationMethod
    public let asr: AsrConvention
    public let offsets: PrayerOffsets
    public init(point: GeoPoint, timeZone: TimeZone, method: CalculationMethod, asr: AsrConvention, offsets: PrayerOffsets = PrayerOffsets()) {
        self.point = point; self.timeZone = timeZone; self.method = method; self.asr = asr; self.offsets = offsets
    }
    public var place: PrayerPlace { PrayerPlace(point: point, zone: timeZone.identifier) }
    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

public struct DaySchedule: Equatable {
    public let day: Date
    public let prayers: [PrayerEntry]
    public let sunrise: Date?
    public let unavailableReasons: [String]
    public let offsetWarnings: [String]
    public init?(day: Date, prayers: [PrayerEntry], sunrise: Date? = nil) {
        guard prayers.map(\.name) == PrayerName.allCases,
              prayers.allSatisfy({ $0.time.timeIntervalSince1970.isFinite }),
              zip(prayers, prayers.dropFirst()).allSatisfy({ $0.time < $1.time }) else { return nil }
        self.init(day: day, checked: prayers, sunrise: sunrise, unavailable: [], warnings: [])
    }

    fileprivate init(day: Date, checked: [PrayerEntry], sunrise: Date?, unavailable: [String], warnings: [String]) {
        self.day = day
        prayers = checked
        self.sunrise = sunrise
        self.unavailableReasons = unavailable
        self.offsetWarnings = warnings
    }
}

public enum PrayerCalculator {
    public static func calculate(day: Date, inputs: ScheduleInputs) -> DaySchedule? {
        ScheduleCache().snapshot(at: day, inputs: inputs).today
    }

    static func unadjusted(day: Date, inputs: ScheduleInputs) -> DaySchedule? {
        guard inputs.point.isValid, inputs.method != .other else { return nil }
        let local = inputs.calendar
        // Adhan seeds solar noon by longitude on its UTC Gregorian day. In Samoa the
        // correct seed for Monday's local noon is usually Sunday, even in Ramadan.
        let noon = local.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let seed = noon.addingTimeInterval(inputs.point.longitude * 240)
        var params = inputs.method.params
        params.madhab = inputs.asr == .hanafi ? .hanafi : .shafi
        params.highLatitudeRule = HighLatitudeRule.recommended(for: inputs.point.adhan)
        // Umm al-Qura's documented Ramadan Isha interval is 120 minutes, otherwise 90.
        // Use Saudi Arabia's Umm al-Qura calendar, never the user's calendar preference.
        if inputs.method == .ummAlQura {
            var islamic = Calendar(identifier: .islamicUmmAlQura)
            islamic.timeZone = inputs.timeZone
            if islamic.component(.month, from: day) == 9 { params.adjustments.isha += 30 }
        }
        // Verify transit belongs to this civil date, including the longitude seam at ±180°.
        for delta in [0, -1, 1] {
            let date = utc.dateComponents([.year, .month, .day], from: seed.addingTimeInterval(Double(delta) * 86_400))
            if let times = PrayerTimes(coordinates: inputs.point.adhan, date: date, calculationParameters: params),
               local.isDate(times.dhuhr, inSameDayAs: day) {
                return DaySchedule(day: local.startOfDay(for: day), prayers: [
                    PrayerEntry(name: .fajr, time: times.fajr), PrayerEntry(name: .dhuhr, time: times.dhuhr),
                    PrayerEntry(name: .asr, time: times.asr), PrayerEntry(name: .maghrib, time: times.maghrib),
                    PrayerEntry(name: .isha, time: times.isha)
                ], sunrise: times.sunrise)
            }
        }
        return nil
    }
}

public struct ScheduleSnapshot {
    public let previous: DaySchedule?
    public let today: DaySchedule?
    public let tomorrow: DaySchedule?
    public let rollover: Date
    public let calendar: Calendar
    public func nextPrayer(at now: Date) -> PrayerEntry? {
        [today, previous, tomorrow].compactMap { $0?.prayers.first { $0.time > now } }.min { $0.time < $1.time }
    }

    public func nextDayLabel(for prayer: PrayerEntry, at now: Date) -> String {
        if calendar.isDate(prayer.time, inSameDayAs: now) { return prayer.name.rawValue }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
           calendar.isDate(prayer.time, inSameDayAs: tomorrow) { return "Tomorrow’s " + prayer.name.rawValue }
        let components = calendar.dateComponents([.month, .day], from: prayer.time)
        return "\(prayer.name.rawValue) (\(components.month!)/\(components.day!))"
    }
}

// Keep yesterday through tomorrow for the menu and alerts, plus the adjoining
// nights so the first and last queued prayers have the same bounds after rollover.
public final class ScheduleCache {
    private let calculate: (Date, ScheduleInputs) -> DaySchedule?
    private var raw: [Date: DaySchedule?] = [:]
    private var inputs: ScheduleInputs?
    private var windowStart: Date?
    private var currentSnapshot: ScheduleSnapshot?

    public convenience init() { self.init(calculate: PrayerCalculator.unadjusted) }
    public init(calculate: @escaping (Date, ScheduleInputs) -> DaySchedule?) { self.calculate = calculate }

    public func snapshot(at now: Date, inputs newInputs: ScheduleInputs) -> ScheduleSnapshot {
        if inputs == newInputs, let start = windowStart, let existing = currentSnapshot,
           now >= start && now < existing.rollover { return existing }
        if inputs != newInputs { raw.removeAll(); inputs = newInputs }
        let calendar = newInputs.calendar
        let start = calendar.startOfDay(for: now)
        let dates = (-2...2).map { calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0, to: start)!) }
        raw = raw.filter { dates.contains($0.key) }
        for date in dates where raw[date] == nil {
            raw.updateValue(calculate(date, newInputs), forKey: date)
        }
        let checked = Self.checkedDays(dates.map { raw[$0] ?? nil }, offsets: newInputs.offsets)
        let snapshot = ScheduleSnapshot(previous: checked[1], today: checked[2], tomorrow: checked[3], rollover: dates[3], calendar: calendar)
        windowStart = start
        currentSnapshot = snapshot
        return snapshot
    }

    private struct Start {
        let dayIndex: Int
        let prayer: PrayerEntry
        var time: Date
        var issue: String?
    }

    private static func checkedDays(_ days: [DaySchedule?], offsets: PrayerOffsets) -> [DaySchedule?] {
        var starts: [Start] = []
        var notices = Array(repeating: [String](), count: days.count)
        for (index, day) in days.enumerated() {
            guard let day else { continue }
            let nextFajr = index + 1 < days.count ? days[index + 1]?.prayers.first?.time : nil
            for prayer in day.prayers {
                let limit = prayer.name == .fajr ? day.sunrise : nextFajr
                if let limit, prayer.time >= limit {
                    let boundary = prayer.name == .fajr ? "sunrise" : "the next Fajr"
                    notices[index].append("\(prayer.name.rawValue) unavailable. Its calculated start reaches \(boundary). Check your local timetable.")
                    continue
                }
                let minutes = offsets[prayer.name]
                let time = prayer.time.addingTimeInterval(Double(minutes) * 60)
                let issue = !PrayerOffsets.range.contains(minutes) ? "the 30-minute limit" :
                    (prayer.name == .fajr && day.sunrise.map { time >= $0 } == true ? "sunrise" : nil)
                starts.append(Start(dayIndex: index, prayer: prayer, time: issue == nil ? time : prayer.time, issue: issue))
            }
        }

        // Each candidate must be safe beside the calculated starts too. That makes
        // reverting either side of a conflict safe without changing unrelated prayers.
        for index in starts.indices where starts[index].time != starts[index].prayer.time {
            let proposed = starts[index].time
            let previous = index > 0 ? starts[index - 1].prayer : nil
            let next = index + 1 < starts.count ? starts[index + 1].prayer : nil
            let bound: PrayerEntry
            if let previous, proposed <= previous.time { bound = previous }
            else if let next, proposed >= next.time { bound = next }
            else { continue }
            starts[index].issue = bound.name.rawValue
            starts[index].time = starts[index].prayer.time
        }
        for index in starts.indices.dropFirst() where starts[index - 1].time >= starts[index].time {
            starts[index - 1].issue = starts[index].prayer.name.rawValue
            starts[index].issue = starts[index - 1].prayer.name.rawValue
            starts[index - 1].time = starts[index - 1].prayer.time
            starts[index].time = starts[index].prayer.time
        }

        var warnings = Array(repeating: [String](), count: days.count)
        var prayers = Array(repeating: [PrayerEntry](), count: days.count)
        for start in starts {
            prayers[start.dayIndex].append(PrayerEntry(name: start.prayer.name, time: start.time))
            if let issue = start.issue {
                warnings[start.dayIndex].append("\(start.prayer.name.rawValue) offset conflicts with \(issue).")
            }
        }
        return days.enumerated().map { index, day in
            day.map { DaySchedule(day: $0.day, checked: prayers[index], sunrise: $0.sunrise, unavailable: notices[index], warnings: warnings[index]) }
        }
    }
}

public enum Indicator {
    public static func remainingMinutes(to stop: Date, now: Date) -> Int {
        max(0, Int(ceil(stop.timeIntervalSince(now) / 60)))
    }

    public static func countdown(to prayer: Date, now: Date) -> String {
        let minutes = remainingMinutes(to: prayer, now: now)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
    public static func nextUpdate(now: Date, snapshot: ScheduleSnapshot, mode: DisplayMode) -> Date {
        nextUpdate(now: now, nextStop: snapshot.upcomingStop(at: now)?.time, rollover: snapshot.rollover, mode: mode)
    }

    public static func nextUpdate(now: Date, nextStop: Date?, rollover: Date, mode: DisplayMode) -> Date {
        let boundary = min(nextStop ?? rollover, rollover)
        guard mode == .countdown, let nextStop else { return boundary }
        let minutes = remainingMinutes(to: nextStop, now: now)
        guard minutes > 1 else { return boundary }
        return min(rollover, nextStop.addingTimeInterval(-Double(minutes - 1) * 60))
    }
}
