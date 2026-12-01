import Foundation

/// Sunrise ends the Fajr window. It has no PrayerName and cannot enter a reminder plan.
public enum TimetableStop: Equatable {
    case prayer(PrayerName), sunrise

    public static let timeline: [Self] = [.prayer(.fajr), .sunrise, .prayer(.dhuhr), .prayer(.asr), .prayer(.maghrib), .prayer(.isha)]

    public var title: String {
        switch self {
        case let .prayer(prayer): return prayer.rawValue
        case .sunrise: return "Sunrise"
        }
    }
}

public extension DaySchedule {
    func time(for stop: TimetableStop) -> Date? {
        switch stop {
        case .sunrise: return sunrise
        case let .prayer(name): return prayers.first { $0.name == name }?.time
        }
    }
}

public struct UpcomingStop: Equatable {
    public let stop: TimetableStop
    public let time: Date
    public let timetable: DaySchedule
}

public extension ScheduleSnapshot {
    func upcomingStop(at now: Date) -> UpcomingStop? {
        guard today != nil else { return nil }
        // Compare actual instants. High-latitude evenings can overlap the following timetable.
        var earliest: UpcomingStop?
        // As in nextPrayer, today owns exact ties with a neighbouring day.
        for day in [today, previous, tomorrow].compactMap({ $0 }) {
            for stop in TimetableStop.timeline {
                guard let time = day.time(for: stop), time > now else { continue }
                if earliest.map({ time < $0.time }) ?? true {
                    earliest = UpcomingStop(stop: stop, time: time, timetable: day)
                }
                break
            }
        }
        return earliest
    }
}
