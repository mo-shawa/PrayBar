import Foundation

public struct NotificationPreferences: Codable, Equatable {
    public var atPrayer = false
    public var beforePrayer = false
    public var reminderMinutes = 10
    public var isEnabled: Bool { atPrayer || beforePrayer }
    public init(atPrayer: Bool = false, beforePrayer: Bool = false, reminderMinutes: Int = 10) {
        self.atPrayer = atPrayer; self.beforePrayer = beforePrayer; self.reminderMinutes = reminderMinutes
    }
}

public struct PrayerNotification: Equatable {
    public enum Kind: String { case prayer, reminder }
    public let prayer: PrayerEntry
    public let kind: Kind
    public let date: Date
    public let reminderMinutes: Int
    public let identifier: String
    public var legacyIdentifier: String { "PrayBar.\(kind.rawValue).\(prayer.name.rawValue).\(Int64(prayer.time.timeIntervalSince1970))" }

    public var utcComponents: DateComponents {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.calendar = utc
        components.timeZone = utc.timeZone
        return components
    }
}

public enum PrayerNotifications {
    public static func plan(snapshot: ScheduleSnapshot?, preferences: NotificationPreferences, now: Date) -> [PrayerNotification] {
        guard let snapshot, preferences.isEnabled, (1...120).contains(preferences.reminderMinutes) else { return [] }
        var events: [String: PrayerNotification] = [:]
        for day in [snapshot.previous, snapshot.today, snapshot.tomorrow].compactMap({ $0 }) {
            let civilDay = snapshot.calendar.dateComponents([.year, .month, .day], from: day.day)
            let key = "\(civilDay.year!)-\(civilDay.month!)-\(civilDay.day!)"
            for prayer in day.prayers where prayer.time > now {
                func insert(_ kind: PrayerNotification.Kind, at date: Date) {
                    guard date > now else { return }
                    let id = "PrayBar.\(kind.rawValue).\(prayer.name.rawValue).\(key)"
                    events[id] = PrayerNotification(prayer: prayer, kind: kind, date: date, reminderMinutes: preferences.reminderMinutes, identifier: id)
                }
                if preferences.atPrayer { insert(.prayer, at: prayer.time) }
                if preferences.beforePrayer { insert(.reminder, at: prayer.time.addingTimeInterval(-Double(preferences.reminderMinutes) * 60)) }
            }
        }
        return events.values.sorted { $0.date == $1.date ? $0.identifier < $1.identifier : $0.date < $1.date }
    }
}
