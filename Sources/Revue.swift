// La revue : tout ce qui attend, rangé par raison. On peut encore tout changer. Ensuite seulement, on demande à Photos.
import Photos
import SwiftUI

struct Revue: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Atelier.self) private var atelier
    @State private var onglet = 0
    @State private var choisis: Set<String> = []
    @State private var apercu: PHAsset?
    @State private var confirmer = false
    @State private var remplacer = false
    @State private var travail = false
    @State private var resultat: (titre: String, detail: String, problemes: [String])?
    @State private var erreur: String?

    var body: some View {
        let b = biblio.bilan
        VStack(spacing: 0) {
            if let r = resultat { bandeau(r) }
            if onglet == 0 { suppressions } else { compressions }
        }
        .navigationTitle("Review")
        .navigationSubtitle(b.nombre == 0 ? "" : String(localized: "\(Format.taille(b.place)) will be freed"))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $onglet) {
                    Text("To Delete (\(Format.nombre(b.aSupprimer)))").tag(0)
                    Text("To Compress (\(Format.nombre(b.aCompresser)))").tag(1)
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { biblio.annuler() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!biblio.peutAnnuler).help("Undo the last choice (⌘Z)")
            }
        }
        .onAppear { if b.aSupprimer == 0 && b.aCompresser > 0 { onglet = 1 } }
        .onChange(of: onglet) { choisis = [] }
        .alert("Photo Sort", isPresented: Binding(get: { erreur != nil }, set: { if !$0 { erreur = nil } })) { Button("OK") { erreur = nil } } message: { Text(erreur ?? "") }
    }

    private func bandeau(_ r: (titre: String, detail: String, problemes: [String])) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.problemes.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(r.problemes.isEmpty ? .green : .orange).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(r.titre).font(.headline)
                Text(r.detail).font(.callout).foregroundStyle(.secondary)
                ForEach(r.problemes.prefix(8), id: \.self) { Text($0).font(.callout) }
                if r.problemes.count > 8 { Text("And \(Format.nombre(r.problemes.count - 8)) more, listed in History.").font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Dismiss") { resultat = nil }
        }
        .padding(14).background(.background.secondary, in: RoundedRectangle(cornerRadius: 12)).padding([.horizontal, .top], 20)
    }

    // MARK: - À supprimer

    @ViewBuilder private var suppressions: some View {
        let l = biblio.aSupprimer
        if l.isEmpty {
            ContentUnavailableView("Nothing to Delete", systemImage: "trash.slash", description: Text("Photos you mark to delete wait here until you confirm."))
        } else {
            let groupes = Dictionary(grouping: l) { biblio.decisions[$0.id]?.raison }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach([Raison?.none] + Raison.allCases.map(Optional.some), id: \.self) { r in
                        if let x = groupes[r] {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(r?.titre ?? String(localized: "Chosen one by one")).font(.title3.weight(.semibold))
                                    Text("\(Format.n(x.count, .element)) · \(Format.taille(x.reduce(0) { $0 + biblio.taille($1) }))").foregroundStyle(.secondary)
                                }
                                Grille(elements: x, choisis: $choisis, apercu: $apercu) { a in Text(Format.taille(biblio.taille(a))) }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .apercu($apercu, l)
            HStack(spacing: 12) {
                if choisis.isEmpty { Text("Select photos to change your mind. Double-click to see one bigger.").foregroundStyle(.secondary) }
                else {
                    Button("Keep \(Format.n(choisis.count, .element))") { garder() }
                    Button("Preview") { apercu = l.first { choisis.contains($0.id) } }.keyboardShortcut(.space, modifiers: [])
                }
                Spacer()
                if travail { ProgressView().controlSize(.small) }
                Button(role: .destructive) { confirmer = true } label: { Text("Delete \(Format.n(l.count, .element))…") }.buttonStyle(.borderedProminent).tint(.red).disabled(travail)
            }
            .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            .confirmationDialog("Delete \(Format.n(l.count, .element))?", isPresented: $confirmer) {
                Button("Delete", role: .destructive) { supprimer(l) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They will also be removed from iCloud and your other devices, and for everyone if they are in a Shared Library. They stay in Recently Deleted for 30 days. \(Format.taille(l.reduce(0) { $0 + biblio.taille($1) })) will be freed once that album is emptied. Your Mac will ask you to confirm.")
            }
        }
    }

    private func garder() {
        biblio.decider(Dictionary(uniqueKeysWithValues: choisis.map { ($0, Decision?.some(Decision(choix: .garder))) }))
        choisis = []
    }

    private func supprimer(_ l: [PHAsset]) {
        travail = true
        choisis = []
        Task {
            defer { travail = false }
            do {
                guard let r = try await biblio.supprimer(l) else { return }
                resultat = (String(localized: "\(Format.n(r.nombre, .element)) moved to Recently Deleted"),
                            String(localized: "\(Format.taille(r.octets)) will be freed when Recently Deleted is emptied, within 30 days."),
                            r.retenus == 0 ? [] : [String(localized: "\(Format.n(r.retenus, .element)) held back: the copy you were keeping is no longer there. They are back in To Sort.")])
            } catch { erreur = error.localizedDescription }
        }
    }

    // MARK: - À compresser

    @ViewBuilder private var compressions: some View {
        let l = biblio.aCompresser
        if l.isEmpty && atelier.etat == .repos {
            ContentUnavailableView("Nothing to Compress", systemImage: "arrow.down.right.and.arrow.up.left", description: Text("Press ↓ while sorting, or open Free Up Space."))
        } else {
            List {
                if !atelier.erreurs.isEmpty {
                    Section("Left untouched") { ForEach(Array(atelier.erreurs.enumerated()), id: \.offset) { _, e in Label("\(e.nom): \(e.message)", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) } }
                }
                Section { ForEach(l) { LigneCompression(asset: $0) { a in apercu = a } } }
            }
            .listStyle(.inset)
            .apercu($apercu, l)
            HStack(spacing: 12) {
                if atelier.etat == .enCours {
                    ProgressView(value: atelier.progression).frame(maxWidth: 260)
                    Text("\(atelier.position) of \(atelier.total) · \(Format.reste(atelier.restant))").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Stop") { atelier.arreter() }.help("What is already done is kept")
                } else {
                    let aFaire = l.count - atelier.prets.count
                    Text(aFaire > 0 ? "Your Mac prepares the smaller versions first. You can keep sorting meanwhile." : "Everything is ready.").foregroundStyle(.secondary)
                    Spacer()
                    if atelier.etat == .remplacement { ProgressView().controlSize(.small) }
                    if aFaire > 0 { Button("Prepare \(Format.n(aFaire, .element))") { atelier.lancer(biblio) }.modifier(Principal(oui: atelier.prets.isEmpty)) }
                    if !atelier.prets.isEmpty {
                        Button("Replace \(Format.n(atelier.prets.count, .element))… · \(Format.taille(atelier.gainPret))") { remplacer = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar).disabled(atelier.etat == .remplacement)
            .sheet(isPresented: $remplacer) { ConfirmerRemplacement { lancerRemplacement() } }
        }
    }

    private func lancerRemplacement() {
        Task {
            do {
                guard let r = try await atelier.remplacer(biblio) else { return }
                resultat = (String(localized: "\(Format.n(r.nombre, .element)) replaced"), String(localized: "\(Format.taille(r.gagne)) will be freed when Recently Deleted is emptied, within 30 days."), r.problemes)
            } catch { erreur = error.localizedDescription }
        }
    }
}

private struct Principal: ViewModifier {
    let oui: Bool
    func body(content: Content) -> some View { if oui { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) } }
}

/// Ce qui ne suivra pas, dit clairement avant de remplacer.
private struct ConfirmerRemplacement: View {
    let action: () -> Void
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Atelier.self) private var atelier
    @Environment(\.dismiss) private var fermer

    var body: some View {
        let lignes = atelier.prets.compactMap { p in biblio.asset(p.id).map { (p, $0, Compresseur.pertes($0, p.reglage, biblio.fiche($0))) } }.filter { !$0.2.isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            Text("Replace \(Format.n(atelier.prets.count, .element)) in Photos?").font(.title2.bold())
            Text("Each smaller version takes the place of its original, with the same date, location, albums and favorite. The originals stay in Recently Deleted for 30 days.").fixedSize(horizontal: false, vertical: true)
            if !lignes.isEmpty {
                Text("What won't be kept").font(.headline)
                List(lignes, id: \.0.id) { p, _, l in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.nom).fontWeight(.medium)
                        ForEach(l, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                .listStyle(.bordered).frame(height: 240)
            }
            Text("If Photos had recognized people in them, it will have to recognize them again.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { fermer() }.keyboardShortcut(.cancelAction)
                Button("Replace") { fermer(); action() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 540)
    }
}

/// Un élément à compresser : réglage, gain prévu, état ; on peut encore changer d'avis.
private struct LigneCompression: View {
    let asset: PHAsset
    let voir: (PHAsset) -> Void
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Atelier.self) private var atelier

    var body: some View {
        let f = biblio.fiche(asset), r = biblio.decisions[asset.id]?.reglage ?? Reglage(qualite: 60, cote: 0), pret = atelier.pret(asset.id)
        let pertes = Compresseur.pertes(asset, r, f)
        HStack(spacing: 12) {
            Button { voir(asset) } label: { VueImage(asset: asset, remplir: true, reseau: false).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 6)) }.buttonStyle(.plain).help("Preview")
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.date(asset.creationDate)).fontWeight(.medium)
                Text(quoi(r)).font(.callout).foregroundStyle(.secondary)
                if !pertes.isEmpty { Label(pertes.joined(separator: " · "), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(2) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Format.taille(f.total)) → \(pret == nil ? "≈ " : "")\(Format.taille(pret?.apres ?? Compresseur.estimer(asset, r, f)))").monospacedDigit()
                if pret != nil { Label("Ready", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
            }
            Menu {
                Button("Keep the Original") { biblio.decider(asset.id, Decision(choix: .garder)) }
                Button("Delete Instead") { biblio.decider(asset.id, Decision(choix: .jeter)) }
                Button("Decide Later") { biblio.decider(asset.id, nil) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
        }
        .padding(.vertical, 4)
    }

    private func quoi(_ r: Reglage) -> String {
        if let g = r.garde { return g == .jpeg ? String(localized: "Keep the JPEG, untouched") : String(localized: "Keep the RAW, untouched") }
        if r.estIntact { return r.sansLive == true ? String(localized: "Turn into a still photo, picture unchanged") : String(localized: "Remove the hidden original, picture unchanged") }
        let q = String(localized: "Quality \(r.qualite)")
        return r.cote > 0 ? q + " · " + (asset.mediaType == .video ? (r.cote >= 1920 ? "1080p" : "720p") : String(localized: "\(r.cote) px at most")) : q
    }
}

/// Tout ce qui a été fait, avec la place gagnée.
struct Historique: View {
    @Environment(Bibliotheque.self) private var biblio
    @State private var l: [EntreeJournal] = []
    @State private var tri = [KeyPathComparator(\EntreeJournal.date, order: .reverse)]

    var body: some View {
        Group {
            if l.isEmpty { ContentUnavailableView("No History Yet", systemImage: "clock", description: Text("What you delete or compress is listed here.")) }
            else {
                Table(l, sortOrder: $tri) {
                    TableColumn("Date", value: \.date) { Text("\(Format.date($0.date)) \(Format.heure($0.date))") }.width(min: 150, ideal: 190)
                    TableColumn("Name", value: \.nom)
                    TableColumn("Action", value: \.action) { Text($0.action == "supprimer" ? "Deleted" : "Compressed") }.width(min: 80, ideal: 110)
                    TableColumn("Before", value: \.avant) { Text(Format.taille($0.avant)).monospacedDigit() }.width(min: 70, ideal: 90)
                    TableColumn("After", value: \.apres) { Text($0.apres == 0 ? "–" : Format.taille($0.apres)).monospacedDigit() }.width(min: 70, ideal: 90)
                }
                .onChange(of: tri) { l.sort(using: tri) }
            }
        }
        .navigationTitle("History")
        .navigationSubtitle(l.isEmpty ? "" : String(localized: "\(Format.taille(l.reduce(0) { $0 + $1.avant - $1.apres })) freed in total"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }.help("Deleted items stay in Recently Deleted for 30 days")
            }
        }
        .onAppear { l = biblio.journal() }
    }
}
