import Foundation
import PrayBarCore

enum MosqueTimetable: Equatable {
    case calculated, matched, paused(home: String)
}

enum LocationAction: Equatable { case refresh, edit, retry, waiting, allow, useHere }

struct PanelPlace: Equatable {
    let title: String
    let detail: String
    let symbol: String
    let action: LocationAction
    let explanation: String

    static func make(preferences: Preferences, location: LocationRequestState, blocked: Bool,
                     zone: TimeZone, mosque: MosqueTimetable, clock: (Date) -> String) -> Self {
        let manual = preferences.locationMode == .manual
        let activeZone = preferences.activeTimeZone(system: zone)
        let city = activeZone?.identifier.split(separator: "/").last?.replacingOccurrences(of: "_", with: " ") ?? "Location"
        let place = manual && !preferences.locationLabel.isEmpty ? preferences.locationLabel : city
        if preferences.validationError != nil {
            return Self(title: "Check settings", detail: "", symbol: "exclamationmark.circle", action: .edit,
                        explanation: preferences.validationError ?? "")
        }
        if case let .paused(home) = mosque {
            return Self(title: place, detail: " · mosque times paused", symbol: "pause.circle", action: .useHere,
                        explanation: "Using calculated times for \(place). Mosque times are saved for \(home).")
        }
        if manual {
            return Self(title: place, detail: " · manual", symbol: "location.fill", action: .edit,
                        explanation: "Manual location: \(place). Edit coordinates in Settings.")
        }
        let waiting = location.needsConfirmation(in: zone)
        if blocked {
            let detail = !waiting && location.cache != nil ? " · \(place)" : ""
            return Self(title: "Location access off", detail: detail, symbol: "location.slash", action: .allow,
                        explanation: location.status + " Allow location access in System Settings or enter a manual location in PrayBar Settings.")
        }
        if location.activeID != nil {
            return Self(title: "Finding location…", detail: "", symbol: "location", action: .waiting,
                        explanation: waiting ? "Checking the new time zone. Times and reminders are paused." : location.status)
        }
        if waiting {
            return Self(title: "Time zone changed", detail: "", symbol: "location.slash", action: .retry,
                        explanation: "Times and reminders are paused. PrayBar will try again while your Mac is awake.")
        }
        guard let fix = location.cache else {
            return Self(title: "Location needed", detail: "", symbol: "location.slash", action: .retry, explanation: location.status)
        }
        let stamp = clock(fix.acquiredAt)
        if location.lastLookupFailed {
            return Self(title: "Saved \(place)", detail: " · \(stamp)", symbol: "location.slash", action: .retry,
                        explanation: "\(location.status) Using \(place) from \(stamp).")
        }
        return Self(title: place, detail: "", symbol: "location.fill", action: .refresh,
                    explanation: "\(place), location updated at \(stamp).")
    }
}

enum PanelNotifications: Equatable { case off, on, denied }

struct PanelState: Equatable {
    let heading: String
    let date: String
    let name: String
    var countdown: String
    let clock: String
    let stop: TimetableStop?
    let times: [String]
    var progress: Double
    let place: PanelPlace
    let notifications: PanelNotifications

    static func make(snapshot: ScheduleSnapshot?, next: UpcomingStop?, now: Date, place: PanelPlace,
                     notifications: PanelNotifications, mosque: MosqueTimetable = .calculated,
                     waiting: Bool = false, clock: (Date) -> String, date: (Date) -> String) -> Self {
        let day = next?.timetable ?? snapshot?.today
        let relative: String
        if let day, day.day == snapshot?.tomorrow?.day { relative = "Tomorrow · " }
        else if let day, day.day == snapshot?.previous?.day { relative = "Yesterday · " }
        else { relative = "" }
        let unavailable: String
        if day != nil { unavailable = "Next unavailable" }
        else if waiting { unavailable = "Waiting for location" }
        else if place.action == .waiting { unavailable = "Locating…" }
        else if place.action == .retry || place.action == .allow { unavailable = "Location needed" }
        else { unavailable = "Times unavailable" }
        return Self(heading: mosque == .matched ? "Mosque times" : "Prayer times",
                    date: relative + date(day?.day ?? now), name: next?.stop.title ?? unavailable,
                    countdown: next.map { countdown(to: $0, now: now) } ?? (waiting ? "Times paused" : "Check settings"),
                    clock: next.map { clock($0.time) } ?? "—", stop: next?.stop,
                    times: TimetableStop.timeline.map { day?.time(for: $0).map(clock) ?? "—" },
                    progress: progress(to: next, now: now), place: place, notifications: notifications)
    }

    static func countdown(to next: UpcomingStop, now: Date) -> String {
        let minutes = max(0, Int(ceil(next.time.timeIntervalSince(now) / 60)))
        if next.stop == .sunrise && minutes >= 60 { return "in \(minutes / 60)h \(minutes % 60)m · Fajr ends" }
        let hours = minutes >= 60 ? "\(minutes / 60) hr " : ""
        return "in \(hours)\(minutes % 60) min" + (next.stop == .sunrise ? " · Fajr ends" : "")
    }

    /// Position in the five equal spaces between the six dots.
    static func progress(to next: UpcomingStop?, now: Date) -> Double {
        guard let next, let index = TimetableStop.timeline.firstIndex(of: next.stop), index > 0,
              let start = next.timetable.time(for: TimetableStop.timeline[index - 1]) else { return 0 }
        let fraction = min(1, max(0, now.timeIntervalSince(start) / next.time.timeIntervalSince(start)))
        return (Double(index - 1) + fraction) / 5
    }
}
