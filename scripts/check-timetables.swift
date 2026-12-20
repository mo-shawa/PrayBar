// Run against Adhan's pinned historical fixtures. See docs/maintaining.md.
// Exercise PrayBar's local day selection, schedule cache and alert planner together.
import Adhan
import Foundation
import PrayBarCore

struct Reference: Decodable {
    struct Place: Decodable {
        let latitude, longitude: Double
        let timezone, method, madhab: String
    }
    let params: Place
    let variance: Int?
    let times: [[String: String]]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("Expected Adhan’s Tests/Resources/Times directory") }
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
guard files.count == 8 else { fail("Expected the eight fixture files from Adhan 1.5.0") }

let clock = DateFormatter()
clock.locale = Locale(identifier: "en_US_POSIX")
clock.dateFormat = "yyyy-MM-dd h:mm a"
var days = 0, exact = 0
for file in files {
    let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: file))
    let p = reference.params
    guard let zone = TimeZone(identifier: p.timezone),
          let method = CalculationMethod.selectable.first(where: { String(describing: $0).lowercased() == p.method.lowercased() }),
          ["Hanafi", "Shafi"].contains(p.madhab), !reference.times.isEmpty else { fail("Invalid fixture \(file.lastPathComponent)") }
    clock.timeZone = zone
    let inputs = ScheduleInputs(point: GeoPoint(latitude: p.latitude, longitude: p.longitude), timeZone: zone,
                                method: method, asr: p.madhab == "Hanafi" ? .hanafi : .standard)
    let cache = ScheduleCache()
    let tolerance = Double(reference.variance ?? 0)
    for row in reference.times {
        guard let day = row["date"], let midnight = clock.date(from: day + " 12:00 AM") else { fail("Invalid date in \(p.method)") }
        let label = "\(p.method) \(day)"
        let snapshot = cache.snapshot(at: midnight, inputs: inputs)
        guard let today = snapshot.today, let sunrise = today.sunrise, today.prayers.count == 5 else { fail("\(label) missing times") }
        var times = today.prayers.map { ($0.name.rawValue.lowercased(), $0.time) }
        times.append(("sunrise", sunrise))
        for (name, value) in times {
            guard let time = row[name], let expected = clock.date(from: day + " " + time) else { fail("\(label) invalid \(name)") }
            let delta = abs(value.timeIntervalSince(expected)) / 60
            if delta > tolerance { fail("\(label) \(name) differs by \(delta) minutes, allowed \(tolerance)") }
            if delta == 0 { exact += 1 }
        }
        let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: .init(atPrayer: true, beforePrayer: true, reminderMinutes: 10), now: midnight)
        guard Set(plan.map(\.identifier)).count == plan.count else { fail("\(label) duplicate notification") }
        for prayer in today.prayers {
            let pair = plan.filter { $0.prayer == prayer }
            guard pair.count == 2, pair[0].kind == .reminder, pair[1].kind == .prayer,
                  pair[0].date == prayer.time.addingTimeInterval(-600), pair[1].date == prayer.time else {
                fail("\(label) incorrect \(prayer.name.rawValue) alerts")
            }
        }
        days += 1
    }
    print(file.lastPathComponent, reference.times.count, "dates within tolerance")
}
print(days, "dates,", days * 6, "times,", exact, "exact,", days * 10, "planned alerts")
