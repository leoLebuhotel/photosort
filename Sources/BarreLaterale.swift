// La barre latérale : ce qu'il y a à faire d'abord, puis la photothèque, puis la revue.
import SwiftUI

struct BarreLaterale: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Atelier.self) private var atelier
    @Environment(Personnes.self) private var personnes
    @Environment(Navigation.self) private var nav
    @AppStorage("ouvert.annees") private var annees = false
    @AppStorage("ouvert.types") private var types = false
    @AppStorage("ouvert.albums") private var albums = false
    @State private var anneesOuvertes: Set<Int> = []

    var body: some View {
        @Bindable var nav = nav
        let c = biblio.comptes, b = biblio.bilan
        List(selection: $nav.destination) {
            ligne("Home", "house", nil, .accueil)
            Section("Sort") {
                ligne("To Sort", "photo.on.rectangle", c["tout"], .trier(.tout))
                ligne("Suggestions", "sparkles.rectangle.stack", analyse.nombreSuggestions(biblio), .suggestions)
                ligne("Similar Photos", "square.stack", analyse.groupesAVoir(biblio, doublons: false).count, .semblables)
                if c["cejour"] != nil { ligne("On This Day", "calendar", c["cejour"], .trier(.ceJour)) }
                ligne("Free Up Space", "internaldrive", nil, .espace)
            }
            Section("Library") {
                if personnes.visible { ligne("People", "person.2", nil, .personnes) }
                DisclosureGroup(isExpanded: $annees) {
                    ForEach(listeAnnees, id: \.0) { an, mois in
                        DisclosureGroup(isExpanded: Binding(get: { anneesOuvertes.contains(an) }, set: { if $0 { anneesOuvertes.insert(an) } else { anneesOuvertes.remove(an) } })) {
                            ForEach(mois) { m in texte(m.annee == 0 ? String(localized: "No Date") : Format.nomMois(m.mois), c["m\(m.annee)-\(m.mois)"], .trier(.mois(m.annee, m.mois))) }
                        } label: { texte(an == 0 ? String(localized: "No Date") : String(an), c["a\(an)"], .trier(.annee(an))) }
                    }
                } label: { Label("Years", systemImage: "calendar.day.timeline.left") }
                DisclosureGroup(isExpanded: $types) {
                    ForEach(biblio.types.filter { !$0.ids.isEmpty }) { t in
                        Label(t.titre, systemImage: t.icone).badge(c["t\(t.id)"] ?? 0).tag(Destination.trier(.type(t.id)))
                    }
                } label: { Label("Media Types", systemImage: "square.grid.2x2") }
                DisclosureGroup(isExpanded: $albums) {
                    ForEach(biblio.albums.filter { !$0.ids.isEmpty }) { a in
                        Label(a.nom, systemImage: "rectangle.stack").badge(c["al" + a.id] ?? 0).tag(Destination.trier(.album(a.id))).help(a.titre)
                    }
                } label: { Label("Albums", systemImage: "rectangle.stack") }
                ligne("Already Kept", "checkmark.circle", nil, .trier(.gardees))
            }
            Section("Finish") {
                ligne("Review", "tray.full", b.nombre, .revue)
                ligne("History", "clock.arrow.circlepath", nil, .historique)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(alignment: .leading, spacing: 10) { etat; place }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar) }
    }

    private var listeAnnees: [(Int, [Mois])] { Dictionary(grouping: biblio.mois, by: \.annee).sorted { $0.key > $1.key }.map { ($0.key, $0.value) } }

    private func ligne(_ t: LocalizedStringKey, _ icone: String, _ n: Int?, _ d: Destination) -> some View {
        Label(t, systemImage: icone).badge(n ?? 0).tag(d)
    }

    private func texte(_ t: String, _ n: Int?, _ d: Destination) -> some View { Text(t).badge(n ?? 0).tag(d) }

    /// La taille de la photothèque et la part déjà triée : visible aussi pendant le tri.
    @ViewBuilder private var place: some View {
        if let p = biblio.place { avancement("Library: \(Format.taille(p.total))", Double(p.triee) / Double(p.total), String(localized: "\(Format.taille(p.triee)) sorted")) }
    }

    /// Ce que le Mac fait en ce moment, en une ligne.
    @ViewBuilder private var etat: some View {
        if atelier.etat == .enCours {
            avancement("Compressing \(atelier.position) of \(atelier.total)", atelier.progression, Format.reste(atelier.restant))
        } else if let m = biblio.mesure {
            avancement("Measuring sizes", Double(m.fait) / Double(max(1, m.total)), nil)
        } else if analyse.enCours && analyse.total > 0 {
            avancement("Analyzing photos", Double(analyse.fait) / Double(analyse.total),
                       analyse.enPause ? String(localized: "Paused to save energy") : Format.reste(analyse.restant))
        } else if personnes.enCours && personnes.total > 0 {
            avancement("Recognizing people", Double(personnes.fait) / Double(personnes.total), nil)
        } else if analyse.comparaison {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Comparing photos…").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func avancement(_ t: LocalizedStringKey, _ v: Double, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.caption)
            ProgressView(value: min(1, max(0, v))).controlSize(.small)
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Analyse {
    /// Les groupes où il reste quelque chose à décider.
    func groupesAVoir(_ b: Bibliotheque, doublons: Bool) -> [Groupe] {
        _ = b.version
        return (doublons ? t.doublons : t.groupes).filter { g in
            let l = g.ids.filter { b.asset($0) != nil && b.choix($0) != .jeter }
            return l.count > 1 && l.contains { b.choix($0) == nil }
        }
    }

    func suggestions(_ r: Raison, _ b: Bibliotheque) -> [String] { (t.suggestions[r] ?? []).filter { b.choix($0) == nil && b.asset($0) != nil } }

    func nombreSuggestions(_ b: Bibliotheque) -> Int {
        t.suggestions.keys.reduce(0) { $0 + suggestions($1, b).count } + groupesAVoir(b, doublons: true).reduce(0) { $0 + $1.proches.count }
    }
}
