import SwiftUI
import BarKit
import PrayBarCore
import Adhan

// Refresh the open form on a location change or day rollover while preserving its draft.
final class SettingsTimetableContext: ObservableObject {
    @Published var now = Date()
    @Published var fix: LocationFix?
    @Published var notificationStatus: String?
    let automaticWasActive: Bool

    init(automaticWasActive: Bool) { self.automaticWasActive = automaticWasActive }

    func baseline(for draft: Preferences, at date: Date, systemZone: TimeZone) -> MosqueBaseline? {
        MosqueBaseline(preferences: draft, settingsFix: automaticWasActive ? fix : nil, systemZone: systemZone, now: date)
    }
}

/// Lives only as long as the open Settings form.
final class SettingsDraft: ObservableObject {
    @Published var value: Preferences
    @Published var notificationStatus: String?
    private var editedNotifications = false
    init(_ value: Preferences, status: String?) {
        self.value = value
        self.notificationStatus = status
    }

    var notificationSelection: Binding<NotificationPreferences> {
        Binding(get: { self.value.notifications }, set: {
            self.editedNotifications = true
            self.value.notifications = $0
        })
    }
    func follow(_ options: NotificationPreferences, status: String) {
        if !editedNotifications, value.notifications != options { value.notifications = options }
        if notificationStatus != status { notificationStatus = status }
    }

}

struct SettingsView: View {
    @ObservedObject var form: SettingsDraft
    private var draft: Preferences { form.value }
    @ObservedObject var details: TimetableDetailsModel
    private let openDetails: () -> Void
    private let confirm: (LocationFix) -> Void
    private let checkForUpdates: () -> Void
    @State private var latitude: String
    @State private var longitude: String
    @State private var launchAtLogin: Bool
    @State private var error: String?
    @State private var edits = MosqueEdits()
    private let refresh: () -> Void
    let save: (Preferences, Bool) -> String?
    private let close: () -> Void
    @ObservedObject private var context: SettingsTimetableContext

    init(details: TimetableDetailsModel, openDetails: @escaping () -> Void, confirm: @escaping (LocationFix) -> Void,
         checkForUpdates: @escaping () -> Void, preferences: Preferences, context: SettingsTimetableContext, refresh: @escaping () -> Void, save: @escaping (Preferences, Bool) -> String?, close: @escaping () -> Void) {
        form = SettingsDraft(preferences, status: context.notificationStatus)
        self.details = details
        self.openDetails = openDetails
        self.confirm = confirm
        self.checkForUpdates = checkForUpdates
        _latitude = State(initialValue: preferences.manualPoint.map { String($0.latitude) } ?? "")
        _longitude = State(initialValue: preferences.manualPoint.map { String($0.longitude) } ?? "")
        _launchAtLogin = State(initialValue: [.enabled, .requiresApproval].contains(BarLoginItem.status))
        self.save = save; self.close = close
        self.refresh = refresh
        self.context = context
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section("Location") {
                    Picker("Location source", selection: $form.value.locationMode) {
                        Text("Automatic (Core Location)").tag(LocationMode.automatic)
                        Text("Manual coordinates").tag(LocationMode.manual)
                    }
                    if draft.locationMode == .manual {
                        TextField("Latitude", text: $latitude)
                        TextField("Longitude", text: $longitude)
                        TextField("Time zone", text: $form.value.manualTimeZone)
                        TextField("Location label (optional)", text: $form.value.locationLabel)
                        Text("Decimal degrees, using a dot. Time zone example: Asia/Amman or America/Toronto.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("PrayBar keeps using your last confirmed location for times and reminders while it checks again. If your location or time zone changes, check Timetable details for the next step.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Prayer calculation") {
                    Picker("Calculation method", selection: $form.value.method) {
                        ForEach(CalculationMethod.selectable, id: \.self) { Text($0.label).tag($0) }
                    }
                    Text(draft.method.defaultsDescription).font(.caption).foregroundStyle(.secondary)
                    if draft.method == .ummAlQura {
                        Text("Isha is 120 min in Ramadan, using the Umm al-Qura calendar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Asr convention", selection: $form.value.asr) {
                        Text("Standard — earlier Asr (Shafi, Maliki, Hanbali)").tag(AsrConvention.standard)
                        Text("Hanafi — later Asr").tag(AsrConvention.hanafi)
                    }
                    Text("These choices are yours; location does not select them. Adhan’s method offsets and rounding apply. High latitudes use Adhan’s recommended night rule; polar calculations can be unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                matchSection
                Section("Notifications") {
                    Toggle("At the start of each prayer", isOn: form.notificationSelection.atPrayer)
                    Toggle("Reminder before each prayer", isOn: form.notificationSelection.beforePrayer)
                    if draft.notifications.beforePrayer {
                        Stepper("\(draft.notifications.reminderMinutes) \(draft.notifications.reminderMinutes == 1 ? "minute" : "minutes") before", value: form.notificationSelection.reminderMinutes, in: 1...120)
                    }
                    Text("Save to request notifications. PrayBar uses the default notification sound. In System Settings → Notifications → PrayBar, choose the alert style and turn sound on or off.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let status = context.notificationStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                    Button("Open System Settings…") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
                    }
                }
                Section("Menu bar") {
                    Picker("Display", selection: $form.value.displayMode) {
                        Text("Next prayer and clock time").tag(DisplayMode.clock)
                        Text("Next prayer and countdown").tag(DisplayMode.countdown)
                    }
                    Toggle("Open at Login", isOn: $launchAtLogin)
                    if BarLoginItem.status == .requiresApproval {
                        Text("Login launch needs approval in System Settings.").font(.caption)
                        Button("Open Login Items Settings…") { BarLoginItem.openSettings() }
                    }
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Timetable details…", action: openDetails)
                Button("Check for Updates…", action: checkForUpdates)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { apply() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560, height: 660)
        .sheet(isPresented: $details.isPresented) {
            TimetableDetailsSheet(model: details, refresh: refresh, confirm: confirm, website: checkForUpdates)
        }

    }

    private var formPreferences: Preferences {
        var result = draft
        if result.locationMode == .manual {
            result.manualPoint = nil
            if let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)),
               let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)) {
                result.manualPoint = GeoPoint(latitude: lat, longitude: lon)
            }
            result.manualTimeZone = draft.manualTimeZone.trimmingCharacters(in: .whitespacesAndNewlines)
            result.locationLabel = draft.locationLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private func baseline(at now: Date) -> MosqueBaseline? {
        context.baseline(for: formPreferences, at: now, systemZone: .current)
    }

    private var matchSection: some View {
        let today = baseline(at: context.now)
        return Section("Match your mosque") {
            Text("Use today’s Begins or Adhan times in 24-hour format. Jama’ah is the congregation time. Each adjustment moves that prayer and its reminders at this location.")
                .font(.caption).foregroundStyle(.secondary)
            if let today {
                Text(String(format: "Matching %.4f, %.4f · %@", today.inputs.point.latitude, today.inputs.point.longitude, today.inputs.timeZone.identifier))
                    .font(.caption).foregroundStyle(.secondary)
            } else if draft.locationMode == .automatic && !context.automaticWasActive {
                Text("Save Automatic first. Then reopen Settings to match your mosque at the new location.")
            } else if draft.locationMode == .automatic && (context.fix?.isUsable(in: .current) != true || context.fix.map { !(0...900).contains(context.now.timeIntervalSince($0.acquiredAt)) } == true) {
                Text("Waiting for a current location. Check Timetable details for a time-zone question, refresh the location, or enter manual coordinates.")
                Button("Refresh Location", action: refresh)
            } else {
                Text("No calculated timetable for these choices today. Check your coordinates, time zone and calculation method.")
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text("Prayer"); Text("Calculated"); Text("Your mosque"); Text("Offset") }
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(PrayerName.allCases, id: \.self) { name in
                    GridRow {
                        Text(name.rawValue)
                        Text(today.flatMap { basis in basis.time(name).map { clock($0, basis.inputs.timeZone) } } ?? "—")
                            .monospacedDigit().foregroundStyle(.secondary)
                        TextField("", text: clockBinding(name, basis: today), prompt: Text("—"))
                            .textFieldStyle(.roundedBorder).multilineTextAlignment(.center).labelsHidden()
                            .frame(width: 64).monospacedDigit().disabled(today?.time(name) == nil)
                            .accessibilityLabel("\(name.rawValue) at your mosque")
                        HStack(spacing: 5) {
                            let minutes = offset(name, basis: today)
                            Text(minutes.map { "\(PrayerOffsets.signed($0)) min" } ?? "—")
                                .monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                            Stepper("\(name.rawValue) offset", value: Binding(get: { minutes ?? 0 }, set: { value in
                                if let today { edits.set(.minutes(value), for: name, using: today); error = nil }
                            }), in: PrayerOffsets.range).labelsHidden().disabled(today?.time(name) == nil)
                        }
                        if edits.value(for: name) != nil {
                            Button("Discard") { edits.discard(name); error = nil }.controlSize(.small)
                                .accessibilityLabel("Discard \(name.rawValue) edit")
                        }
                    }
                }
            }
            HStack {
                Button("Reset Offsets Here") {
                    guard let today else { return }
                    edits = MosqueEdits()
                    for name in PrayerName.allCases where today.inputs.offsets[name] != 0 {
                        edits.set(.minutes(0), for: name, using: today)
                    }
                    error = nil
                }.disabled(today?.inputs.offsets.isZero != false)
                if !edits.isEmpty {
                    Button("Discard Mosque Edits") { edits = MosqueEdits(); error = nil }
                }
            }
        }
    }

    private func clock(_ date: Date, _ zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour!, time.minute!)
    }

    private func offset(_ name: PrayerName, basis: MosqueBaseline?) -> Int? {
        switch edits.value(for: name) {
        case .minutes(let value): return value
        case .clock(let text):
            guard let basis, let calculated = basis.time(name) else { return nil }
            return try? MosqueTime.offset(typed: text, calculated: calculated, timeZone: basis.inputs.timeZone).get()
        case nil: return basis?.inputs.offsets[name]
        }
    }

    private func clockBinding(_ name: PrayerName, basis: MosqueBaseline?) -> Binding<String> {
        Binding(get: {
            if case .clock(let typed) = edits.value(for: name) { return typed }
            guard let basis, let time = basis.time(name), let minutes = offset(name, basis: basis) else { return "" }
            return clock(time.addingTimeInterval(Double(minutes * 60)), basis.inputs.timeZone)
        }, set: { text in
            if let basis { edits.set(.clock(text), for: name, using: basis); error = nil }
        })
    }

    private func apply() {
        var preferences = formPreferences
        if let validation = preferences.validationError { error = validation; return }
        let now = Date()
        context.now = now
        if let reason = edits.save(into: &preferences, using: baseline(at: now), now: now) {
            error = reason
            return
        }
        error = save(preferences, launchAtLogin)
    }
}
/// The saved timetable stays live while the settings form keeps its unsaved draft.
final class TimetableDetailsModel: ObservableObject {
    struct Prayer: Equatable {
        let name: PrayerName
        let time: String
        let isNext: Bool
    }

    struct Content: Equatable {
        var prayers: [Prayer] = []
        var notes: [String] = []
        var confirmation: LocationFix?
        var canRefresh = false
    }

    @Published var isPresented = false {
        didSet { if !isPresented { content = Content() } }
    }
    @Published var content = Content()
#if DEBUG
    var chooseTestLocation: ((LocationProvider.TestLocation?) -> Void)?
    static let testLocations: [(String, LocationProvider.TestLocation?)] = [
        ("Real Location", nil),
        ("Amman", .place(GeoPoint(latitude: 31.9539, longitude: 35.9106))),
        ("Zarqa · 20 km from Amman", .place(GeoPoint(latitude: 32.0728, longitude: 36.0880))),
        ("London", .place(GeoPoint(latitude: 51.5072, longitude: -0.1276))),
        ("Riyadh", .place(GeoPoint(latitude: 24.7136, longitude: 46.6753))),
        ("Every Lookup Fails", .failing),
    ]
#endif
}

/// The sheet belongs to Settings. Its controls stay visible even when long diagnostic text scrolls.
struct TimetableDetailsSheet: View {
    @ObservedObject var model: TimetableDetailsModel
    let refresh: () -> Void
    let confirm: (LocationFix) -> Void
    let website: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Timetable Details").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Today’s prayers").font(.headline)
                    ForEach(model.content.prayers, id: \.name) { prayer in
                        HStack {
                            Text(prayer.name.rawValue)
                            Spacer()
                            if prayer.isNext { Text("Next").foregroundStyle(.secondary) }
                            Text(prayer.time).monospacedDigit()
                        }
                        .fontWeight(prayer.isNext ? .semibold : .regular)
                        .accessibilityElement(children: .combine)
                    }
                    Divider()
                    ForEach(Array(model.content.notes.enumerated()), id: \.offset) { _, note in
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
            }
            if let fix = model.content.confirmation {
                Button("Use \(TimeZone.current.identifier) at This Location") { confirm(fix) }
            }
            Divider()
            HStack {
                Button("Refresh Location", action: refresh).disabled(!model.content.canRefresh)
                Menu {
#if DEBUG
                    Menu("Test Location") {
                        ForEach(TimetableDetailsModel.testLocations.indices, id: \.self) { index in
                            let choice = TimetableDetailsModel.testLocations[index]
                            Button(choice.0) { model.chooseTestLocation?(choice.1) }
                        }
                    }
#endif
                    Button("PrayBar Website…", action: website)
                    Button("Quit PrayBar") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("More actions")
                Spacer()
                Button("Done") { model.isPresented = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 470)
        .onExitCommand { model.isPresented = false }
    }
}
