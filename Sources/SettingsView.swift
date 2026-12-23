// The settings (⌘,): analysis, compression, reminder, keys, backups.
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            DataSettings().tabItem { Label("Your Data", systemImage: "externaldrive") }
        }
        .frame(width: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @AppStorage("autoAnalyze") private var auto = true
    @Environment(People.self) private var people
    @AppStorage(People.settingKey) private var groupByPerson = true
    @AppStorage("compress1080p") private var includes1080p = false
    @State private var erase = false
    @AppStorage("reminder") private var reminder = false
    @AppStorage("reminderHour") private var hour = 19
    @State private var isDenied = false

    var body: some View {
        Form {
            Section {
                Toggle("Look for suggestions automatically", isOn: $auto)
                if !auto {
                    HStack {
                        Text("\(Format.n(analysis.newCount(library), .item)) not analyzed yet").foregroundStyle(.secondary)
                        Spacer()
                        Button("Analyze Now") { analysis.restart(library) }.disabled(analysis.isRunning)
                    }
                }
            } footer: { Text("Photos are analyzed on this Mac, in the background. It pauses in Low Power Mode or when the Mac is hot.").font(.caption).foregroundStyle(.secondary) }
            if FaceRecognition.isAvailable {
                Section {
                    Toggle("Group photos by person", isOn: $groupByPerson)
                    if people.hasData {
                        HStack {
                            Text("Faces and names").foregroundStyle(.secondary)
                            Spacer()
                            Button("Erase…") { erase = true }
                        }
                        .confirmationDialog("Erase the faces and names Photo Sort found?", isPresented: $erase) {
                            Button("Erase", role: .destructive) { groupByPerson = false; people.erase(library) }
                        } message: { Text("Your photos and your decisions stay. Backups are cleaned too.") }
                    }
                } footer: { Text("Faces are compared on this Mac only. Nothing is sent, and Photos isn't changed.").font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Offer compression for 1080p videos", isOn: $includes1080p)
            } footer: { Text("When off, videos at 1080p or below keep their full quality.").font(.caption).foregroundStyle(.secondary) }
            Section {
                Toggle("Daily reminder", isOn: $reminder)
                if reminder { Picker("Time", selection: $hour) { ForEach(7...22, id: \.self) { Text(onTheHour($0)).tag($0) } } }
                if isDenied { Text("Notifications are off for Photo Sort. Allow them in System Settings, then try again.").font(.callout).foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: reminder) { schedule() }
        .onChange(of: hour) { schedule() }
    }

    private func onTheHour(_ h: Int) -> String { Format.time(Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date())) }

    private func schedule() {
        Task {
            guard reminder else { if !isDenied { Reminder.cancel() }; return }
            isDenied = !(await Reminder.schedule(hour: hour))
            if isDenied { reminder = false }
        }
    }
}

private struct ShortcutSettings: View {
    @State private var keys = Dictionary(uniqueKeysWithValues: Action.customizable.map { ($0, $0.shortcutKey) })

    var body: some View {
        Form {
            Section("Always") {
                LabeledContent("Delete") { Text(verbatim: "←") }
                LabeledContent("Keep") { Text(verbatim: "→") }
                LabeledContent("Compress") { Text(verbatim: "↓") }
                LabeledContent("Undo") { Text(verbatim: "↑  ⌘Z") }
                LabeledContent("Zoom, or play a video") { Text("Space") }
            }
            Section("Your keys") {
                ForEach(Action.customizable) { a in
                    LabeledContent(a.title) {
                        TextField(a.title, text: Binding(get: { (keys[a] ?? "").uppercased() }, set: { changeKey(a, $0) })).labelsHidden().multilineTextAlignment(.center).frame(width: 44)
                    }
                }
                Button("Restore Defaults") { for a in Action.customizable { a.shortcutKey = a.defaultKey; keys[a] = a.defaultKey } }
            }
        }
        .formStyle(.grouped)
    }

    /// One letter per action; if it was already used, the two actions swap their keys.
    private func changeKey(_ a: Action, _ t: String) {
        guard let c = t.lowercased().last(where: { ($0.isLetter || $0.isNumber) && String($0) != keys[a] }) ?? t.lowercased().last, c.isLetter || c.isNumber else { return }
        let k = String(c)
        if let b = Action.customizable.first(where: { $0 != a && keys[$0] == k }) { b.shortcutKey = keys[a] ?? ""; keys[b] = keys[a] }
        a.shortcutKey = k
        keys[a] = k
    }
}

private struct DataSettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        let copies = Storage.backupList()
        Form {
            Section {
                LabeledContent("Decisions saved") { Text(Format.number(library.decisions.count)) }
                LabeledContent("Backups") { Text(copies.isEmpty ? String(localized: "None yet") : Format.number(copies.count)) }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copies.first ?? Storage.folder]) }
                    Button("Back Up Now") {
                        let u = Storage.copies.appendingPathComponent("photosort-\(Int(Date().timeIntervalSince1970)).db")
                        try? FileManager.default.createDirectory(at: Storage.copies, withIntermediateDirectories: true)
                        do { try library.database.copy(to: u); NSWorkspace.shared.activateFileViewerSelecting([u]) } catch { library.notice = error.localizedDescription }
                    }
                }
            } footer: { Text("Your decisions are backed up once a day, and the last 14 backups are kept. If the file is ever damaged, the latest backup is restored automatically. Photos themselves are never copied.").font(.caption).foregroundStyle(.secondary) }
            Section {
                Label("Your photos stay on this Mac. They are never sent anywhere.", systemImage: "lock")
                Label("Maps are the only thing loaded from the internet: Apple Maps sees the area shown, not your photos.", systemImage: "map").foregroundStyle(.secondary)
                if library.authorization == .limited {
                    Label("Photo Sort can only see some of your photos. Choose Full Access to sort everything.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("Open System Settings") { openPrivacySettings() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
