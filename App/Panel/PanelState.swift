import Foundation
import PrayBarCore

enum MosqueTimetable: Equatable {
    case calculated, matched, paused(home: String)
}

enum LocationAction: Equatable { case refresh, edit, retry, waiting, allow, useHere, confirmZone }

struct PanelPlace: Equatable {
    let title: String
    let detail: String
    let symbol: String
    let action: LocationAction
    let explanation: String
    var confirmation: LocationFix? = nil

    static func make(preferences: Preferences, location: LocationRequestState, blocked: Bool,
                     zone: TimeZone, mosque: MosqueTimetable, now: Date = Date(), clock: (Date) -> String) -> Self {
        let manual = preferences.locationMode == .manual
        let activeZone = preferences.activeTimeZone(system: zone)
        let city = activeZone?.identifier.split(separator: "/").last?.replacingOccurrences(of: "_", with: " ") ?? "Location"
        let place = manual && !preferences.locationLabel.isEmpty ? preferences.locationLabel : city
        if preferences.validationError != nil {
            return Self(title: "Check settings", detail: "", symbol: "exclamationmark.circle", action: .edit,
                        explanation: preferences.validationError ?? "")
        }
        if !manual, let fix = location.cache, fix.requirement == .confirmZone,
           fix.timeZoneIdentifier == zone.identifier, !fix.isStale(at: now) {
            return Self(title: zone.identifier, detail: "", symbol: "location", action: .confirmZone,
                        explanation: "Use \(zone.identifier) for the new location at \(fix.point.latitude), \(fix.point.longitude).", confirmation: fix)
        }
        if case let .paused(home) = mosque, manual || (!blocked && location.failure == nil && location.activeID == nil) {
            return Self(title: place, detail: " · mosque times paused", symbol: "pause.circle", action: .useHere,
                        explanation: "Using calculated times for \(place). Mosque times are saved for \(home).")
        }
        if manual {
            return Self(title: place, detail: " · manual", symbol: "location.fill", action: .edit,
                        explanation: "Manual location: \(place). Edit coordinates in Settings.")
        }
        let waiting = location.cache.map { !$0.isUsable(in: zone) } == true
        if blocked {
            let detail = !waiting && location.cache != nil ? " · \(place)" : ""
            return Self(title: "Check location", detail: detail, symbol: "location.slash", action: .allow,
                        explanation: location.guidance(zone: zone, now: now) + " Allow location in System Settings, then choose Try Again.")
        }
        if location.activeID != nil {
            return Self(title: "Finding location…", detail: "", symbol: "location", action: .waiting,
                        explanation: waiting ? "Checking the new time zone. Times and reminders are paused." : location.guidance(zone: zone, now: now))
        }
        if waiting {
            return Self(title: "Time zone changed", detail: "", symbol: "location.slash", action: .retry,
                        explanation: "Times and reminders are paused. PrayBar will try again while your Mac is awake.")
        }
        guard let fix = location.cache else {
            return Self(title: "Location needed", detail: "", symbol: "location.slash", action: .retry, explanation: location.guidance(zone: zone, now: now))
        }
        let stamp = clock(fix.acquiredAt)
        if location.failure != nil {
            return Self(title: "Saved \(place)", detail: " · \(stamp)", symbol: "location.slash", action: .retry,
                        explanation: "\(location.guidance(zone: zone, now: now)) Using \(place) from \(stamp).")
        }
        return Self(title: place, detail: "", symbol: "location.fill", action: .refresh,
                    explanation: "\(place), location updated at \(stamp).")
    }
}

enum PanelNotifications: Equatable {
    case off, on, denied, paused, checkingLocation
    case failed(String)

    var title: String {
        switch self {
        case .off, .on, .checkingLocation: return "Notifications"
        case .denied: return "Notifications blocked"
        case .paused: return "Reminders paused"
        case .failed: return "Reminder error"
        }
    }
    var detail: String {
        switch self {
        case .off: return "Prayer notifications are off."
        case .checkingLocation: return "Keeping previously scheduled reminders while checking your location."
        case .on: return "Prayer reminders are turned on."
        case .denied: return "Allow PrayBar in System Settings → Notifications."
        case .paused: return "Reminders are paused until PrayBar confirms your location in this time zone."
        case let .failed(message): return message
        }
    }
}

struct PanelState: Equatable {
    let heading: String
    let date: String
    let name: String
    var countdown: String
    let clock: String
    let stop: TimetableStop?
    let times: [String]
    let otherDates: [String?]
    var progress: Double
    let place: PanelPlace
    let notifications: PanelNotifications

    static func locationTitle(waiting: Bool, blocked: Bool, locating: Bool) -> String {
        if blocked { return "Location needed" }
        if waiting { return "Waiting for location" }
        return locating ? "Locating…" : "Location needed"
    }

    static func make(snapshot: ScheduleSnapshot?, next: UpcomingStop?, now: Date, zone: TimeZone, place: PanelPlace,
                     notifications: PanelNotifications, mosque: MosqueTimetable = .calculated,
                     waiting: Bool = false, clock: (Date) -> String, date: (Date) -> String) -> Self {
        let day = next?.timetable ?? snapshot?.today
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // Dhuhr belongs to the displayed prayer day even when its calculation key
        // is a day away across the date line, or Isha lands after midnight.
        let civilDay = calendar.startOfDay(for: day?.time(for: .prayer(.dhuhr)) ?? now)
        let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: civilDay).day
        let relative = distance == 1 ? "Tomorrow · " : distance == -1 ? "Yesterday · " : ""
        var times: [String] = []
        var otherDates: [String?] = []
        for stop in TimetableStop.timeline {
            guard let instant = day?.time(for: stop) else {
                times.append("—")
                otherDates.append(nil)
                continue
            }
            let offset = calendar.dateComponents([.day], from: civilDay, to: calendar.startOfDay(for: instant)).day ?? 0
            let mark = offset == 0 ? "" : offset == 1 ? "⁺¹" : offset == -1 ? "⁻¹" : "*"
            times.append(clock(instant) + mark)
            otherDates.append(offset == 0 ? nil : date(instant))
        }
        let unavailable: String
        if day != nil { unavailable = "Next unavailable" }
        else if place.action == .confirmZone { unavailable = "Confirm time zone" }
        else if waiting || [.waiting, .retry, .allow].contains(place.action) {
            unavailable = locationTitle(waiting: waiting, blocked: place.action == .allow, locating: place.action == .waiting)
        }
        else { unavailable = "Times unavailable" }
        return Self(heading: mosque == .matched ? "Mosque times" : "Prayer times",
                    date: relative + date(civilDay), name: next?.stop.title ?? unavailable,
                    countdown: next.map { countdown(to: $0, now: now) } ?? (waiting ? "Times paused" : "Check settings"),
                    clock: next.flatMap { TimetableStop.timeline.firstIndex(of: $0.stop) }.map { times[$0] } ?? "—", stop: next?.stop,
                    times: times, otherDates: otherDates,
                    progress: progress(to: next, day: day, now: now), place: place, notifications: notifications)
    }

    static func countdown(to next: UpcomingStop, now: Date) -> String {
        let minutes = max(0, Int(ceil(next.time.timeIntervalSince(now) / 60)))
        if next.stop == .sunrise && minutes >= 60 { return "in \(minutes / 60)h \(minutes % 60)m · Fajr ends" }
        let hours = minutes >= 60 ? "\(minutes / 60) hr " : ""
        return "in \(hours)\(minutes % 60) min" + (next.stop == .sunrise ? " · Fajr ends" : "")
    }

    /// Position in the five equal spaces between the six dots.
    static func progress(to next: UpcomingStop?, day: DaySchedule? = nil, now: Date) -> Double {
        guard let next else {
            guard let last = day?.prayers.last, now >= last.time else { return 0 }
            return 1
        }
        let stops = TimetableStop.timeline
        guard let end = stops.firstIndex(of: next.stop),
              let start = stops[..<end].lastIndex(where: { next.timetable.time(for: $0) != nil }),
              let time = next.timetable.time(for: stops[start]) else { return 0 }
        let fraction = min(1, max(0, now.timeIntervalSince(time) / next.time.timeIntervalSince(time)))
        return (Double(start) + Double(end - start) * fraction) / Double(stops.count - 1)
    }
}
