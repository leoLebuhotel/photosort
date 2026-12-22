// Les réglages (⌘,) : analyse, compression, rappel, touches, copies de secours.
import SwiftUI

struct Reglages: View {
    var body: some View {
        TabView {
            General().tabItem { Label("General", systemImage: "gearshape") }
            Touches().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            Donnees().tabItem { Label("Your Data", systemImage: "externaldrive") }
        }
        .frame(width: 520)
    }
}

private struct General: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @AppStorage("analyseAuto") private var auto = true
    @Environment(Personnes.self) private var personnes
    @AppStorage(Personnes.cle) private var parPersonne = true
    @AppStorage("compresser1080") private var petites = false
    @State private var effacer = false
    @AppStorage("rappel") private var rappel = false
    @AppStorage("rappelHeure") private var heure = 19
    @State private var refuse = false

    var body: some View {
        Form {
            Section {
                Toggle("Look for suggestions automatically", isOn: $auto)
                if !auto {
                    HStack {
                        Text("\(Format.n(analyse.nouveaux(biblio), .element)) not analyzed yet").foregroundStyle(.secondary)
                        Spacer()
                        Button("Analyze Now") { analyse.relancer(biblio) }.disabled(analyse.enCours)
                    }
                }
            } footer: { Text("Photos are analyzed on this Mac, in the background. It pauses in Low Power Mode or when the Mac is hot.").font(.caption).foregroundStyle(.secondary) }
            if Reconnaissance.possible {
                Section {
                    Toggle("Group photos by person", isOn: $parPersonne)
                    if personnes.aDesDonnees {
                        HStack {
                            Text("Faces and names").foregroundStyle(.secondary)
                            Spacer()
                            Button("Erase…") { effacer = true }
                        }
                        .confirmationDialog("Erase the faces and names Photo Sort found?", isPresented: $effacer) {
                            Button("Erase", role: .destructive) { parPersonne = false; personnes.effacer(biblio) }
                        } message: { Text("Your photos and your decisions stay. Backups are cleaned too.") }
                    }
                } footer: { Text("Faces are compared on this Mac only. Nothing is sent, and Photos isn't changed.").font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Offer compression for 1080p videos", isOn: $petites)
            } footer: { Text("When off, videos at 1080p or below keep their full quality.").font(.caption).foregroundStyle(.secondary) }
            Section {
                Toggle("Daily reminder", isOn: $rappel)
                if rappel { Picker("Time", selection: $heure) { ForEach(7...22, id: \.self) { Text(heurePile($0)).tag($0) } } }
                if refuse { Text("Notifications are off for Photo Sort. Allow them in System Settings, then try again.").font(.callout).foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: rappel) { programmer() }
        .onChange(of: heure) { programmer() }
    }

    private func heurePile(_ h: Int) -> String { Format.heure(Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date())) }

    private func programmer() {
        Task {
            guard rappel else { if !refuse { Rappel.annuler() }; return }
            refuse = !(await Rappel.programmer(heure: heure))
            if refuse { rappel = false }
        }
    }
}

private struct Touches: View {
    @State private var touches = Dictionary(uniqueKeysWithValues: Action.reglables.map { ($0, $0.touche) })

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
                ForEach(Action.reglables) { a in
                    LabeledContent(a.titre) {
                        TextField(a.titre, text: Binding(get: { (touches[a] ?? "").uppercased() }, set: { changer(a, $0) })).labelsHidden().multilineTextAlignment(.center).frame(width: 44)
                    }
                }
                Button("Restore Defaults") { for a in Action.reglables { a.touche = a.parDefaut; touches[a] = a.parDefaut } }
            }
        }
        .formStyle(.grouped)
    }

    /// Une seule lettre par action ; si elle servait déjà, les deux actions échangent leur touche.
    private func changer(_ a: Action, _ t: String) {
        guard let c = t.lowercased().last(where: { ($0.isLetter || $0.isNumber) && String($0) != touches[a] }) ?? t.lowercased().last, c.isLetter || c.isNumber else { return }
        let k = String(c)
        if let b = Action.reglables.first(where: { $0 != a && touches[$0] == k }) { b.touche = touches[a] ?? ""; touches[b] = touches[a] }
        a.touche = k
        touches[a] = k
    }
}

private struct Donnees: View {
    @Environment(Bibliotheque.self) private var biblio

    var body: some View {
        let copies = Stockage.listeCopies()
        Form {
            Section {
                LabeledContent("Decisions saved") { Text(Format.nombre(biblio.decisions.count)) }
                LabeledContent("Backups") { Text(copies.isEmpty ? String(localized: "None yet") : Format.nombre(copies.count)) }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copies.first ?? Stockage.dossier]) }
                    Button("Back Up Now") {
                        let u = Stockage.copies.appendingPathComponent("photosort-\(Int(Date().timeIntervalSince1970)).db")
                        try? FileManager.default.createDirectory(at: Stockage.copies, withIntermediateDirectories: true)
                        do { try biblio.base.copier(vers: u); NSWorkspace.shared.activateFileViewerSelecting([u]) } catch { biblio.avis = error.localizedDescription }
                    }
                }
            } footer: { Text("Your decisions are backed up once a day, and the last 14 backups are kept. If the file is ever damaged, the latest backup is restored automatically. Photos themselves are never copied.").font(.caption).foregroundStyle(.secondary) }
            Section {
                Label("Your photos stay on this Mac. Nothing is sent anywhere.", systemImage: "lock")
                if biblio.autorisation == .limited {
                    Label("Photo Sort can only see some of your photos. Choose Full Access to sort everything.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("Open System Settings") { ouvrirReglages() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
