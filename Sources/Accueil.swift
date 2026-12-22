// La page d'accueil : où l'on en est, puis quoi trier (photos ou vidéos), dans quel ordre, et d'où :
// tout, suggestions, semblables, types, albums, années. L'app s'ouvre ici, jamais directement sur une photo.
import Photos
import SwiftUI

struct Accueil: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Atelier.self) private var atelier
    @Environment(Personnes.self) private var personnes
    @Environment(Navigation.self) private var nav
    @AppStorage("accueil.albums") private var albumsOuverts = false
    @State private var recherche = ""

    var body: some View {
        let c = biblio.comptes(nav.filtre)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                entete(c)
                if biblio.bilan.nombre > 0 || atelier.etat != .repos || !atelier.prets.isEmpty { BandeauRevue { nav.destination = .revue } }
                reglages
                carteTout(c["tout"] ?? 0)
                raccourcis(c)
                if personnes.visible && !personnes.montrees.isEmpty { gens(c) }
                if biblio.types.contains(where: { !$0.ids.isEmpty }) { types(c) }
                if biblio.albums.contains(where: { !$0.ids.isEmpty }) { albums(c) }
                annees(c)
                ligne(String(localized: "Already Kept"), "heart", c["gardees"] ?? 0, aide: "Look again at what you kept", vide: "0") { trier(.gardees) }
                    .fondCarte()
                if biblio.autorisation == .limited {
                    HStack {
                        Label("Photo Sort can only see some of your photos. Choose Full Access to sort everything.", systemImage: "info.circle").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open System Settings") { ouvrirReglages() }
                    }
                    .font(.callout)
                }
            }
            .padding(24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
        .navigationSubtitle("")
        .onAppear { if nav.anneesOuvertes == nil { nav.anneesOuvertes = Set(biblio.mois.first.map { [$0.annee] } ?? []) } }
    }

    private func trier(_ s: Source) { nav.destination = .trier(s) }

    // MARK: - Où l'on en est

    private func entete(_ c: [String: Int]) -> some View {
        let total = c["total"] ?? 0, restants = c["tout"] ?? 0, libere = biblio.placeGagnee
        let mot: Mot = switch nav.filtre.media { case .tout: .element; case .photos: .photo; case .videos: .video }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Photo Sort").font(.largeTitle.bold())
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    if let t = biblio.place { Text("Library: \(Format.taille(t.total))").font(.callout.weight(.medium)).help("Edits, hidden originals and Live Photo videos included. Hidden and recently deleted items aren't counted.") }
                    if libere > 0 { Label("\(Format.taille(libere)) freed in total", systemImage: "sparkles").font(.callout.weight(.medium)).foregroundStyle(.green) }
                }
            }
            Text(total == 0 ? "Nothing Matches" : restants == 0 ? "Everything is sorted 🎉" : "\(Format.n(restants, mot)) to sort").font(.title3.weight(.medium))
            ProgressView(value: Double(total - restants), total: Double(max(total, 1)))
            HStack {
                Text("\(Format.nombre(total - restants)) of \(Format.nombre(total)) sorted")
                Spacer()
                if biblio.place != nil { Text("\(Format.taille(Int64(c["octetsTries"] ?? 0))) of \(Format.taille(Int64(c["octets"] ?? 0))) sorted") }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: - Quoi, et dans quel ordre

    private var reglages: some View {
        @Bindable var nav = nav
        var autres = nav.filtre
        autres.media = .tout
        autres.visages = nil
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text("Show").foregroundStyle(.secondary)
                Picker("Show", selection: $nav.filtre.media) { ForEach(Media.allCases) { Text($0.titre).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            }
            GridRow {
                Text("Order").foregroundStyle(.secondary)
                Picker("Order", selection: $nav.filtre.ordre) { ForEach(Ordre.allCases) { Text($0.court).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            }
            if personnes.visible && !biblio.gens.nombre.isEmpty {
                GridRow {
                    Text("Faces").foregroundStyle(.secondary)
                    Picker("Faces", selection: $nav.filtre.visages) {
                        Text("Any").tag(NombreVisages?.none)
                        ForEach(NombreVisages.allCases) { v in Text(v.court).accessibilityLabel(v.titre).tag(NombreVisages?.some(v)) }
                    }
                    .pickerStyle(.segmented).labelsHidden().help("How many people are in the photo")
                }
            }
            if autres.actif {       // réglé pendant le tri : on le dit, sinon les nombres surprennent
                GridRow {
                    Text("Filter").foregroundStyle(.secondary)
                    HStack {
                        Text("Some items are hidden by the filter.").font(.callout)
                        Spacer()
                        Button("Clear Filter") { nav.filtre = Filtre(media: nav.filtre.media, ordre: nav.filtre.ordre, visages: nav.filtre.visages) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .fondCarte()
    }

    private func carteTout(_ n: Int) -> some View {
        Button { trier(.tout) } label: {
            HStack(spacing: 16) {
                Image(systemName: nav.filtre.ordre.icone).font(.system(size: 30, weight: .semibold)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(nav.filtre.media == .tout ? "Sort everything" : nav.filtre.media == .photos ? "Sort all photos" : "Sort all videos").font(.title3.bold())
                    Text(n == 0 ? String(localized: "Nothing left to sort") : String(localized: "\(Format.nombre(n)) left") + " · " + nav.filtre.ordre.titre).font(.subheadline).opacity(0.9)
                }
                Spacer()
                Image(systemName: "play.fill").font(.title2).accessibilityHidden(true)
            }
            .padding(20)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(n == 0)
        .opacity(n == 0 ? 0.6 : 1)
    }

    // MARK: - Ce que l'app a préparé

    private func raccourcis(_ c: [String: Int]) -> some View {
        let sugg = analyse.nombreSuggestions(biblio), sembl = analyse.groupesAVoir(biblio, doublons: false).count, cherche = analyse.enCours || !analyse.pret
        let rien = cherche ? String(localized: "Searching…") : String(localized: "Nothing to Suggest")
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
            carte("Suggestions", "sparkles.rectangle.stack", .orange, sugg == 0 ? rien : Format.n(sugg, .element)) { nav.destination = .suggestions }
            carte("Similar Photos", "square.stack", .teal, sembl == 0 ? (cherche ? rien : String(localized: "No Similar Photos Left")) : Format.n(sembl, .groupe)) { nav.destination = .semblables }
            if let n = c["cejour"] { carte("On This Day", "calendar", .pink, Format.n(n, .element)) { trier(.ceJour) } }
            carte("Free Up Space", "internaldrive", .blue, String(localized: "Without deleting anything")) { nav.destination = .espace }
        }
    }

    private func carte(_ t: LocalizedStringKey, _ icone: String, _ couleur: Color, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icone).font(.title2).foregroundStyle(couleur).frame(width: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(14)
            .fondCarte()
        }
        .buttonStyle(.plain)
    }

    // MARK: - D'où

    /// Les personnes que l'on voit le plus : un clic, et l'on trie leurs photos. Pour en choisir plusieurs : la page complète.
    private func gens(_ c: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("People").font(.headline)
                Spacer()
                Button("Choose Several, See All") { nav.destination = .personnes }.buttonStyle(.link)
            }
            HStack(spacing: 6) {
                ForEach(personnes.montrees.prefix(7)) { p in
                    let n = c["p" + p.id] ?? 0
                    Button { trier(.personnes([p.id], .ensemble)) } label: {
                        VStack(spacing: 4) {
                            Portrait(personne: p, taille: 64)
                            Text(p.nom ?? " ").font(.caption.weight(.medium)).lineLimit(1)
                            Text(n == 0 ? "Nothing left" : "\(Format.nombre(n)) left").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(n == 0)
                    .opacity(n == 0 ? 0.5 : 1)
                    .help("Sort the photos of this person")
                }
            }
            .padding(12)
            .fondCarte()
        }
    }

    private func types(_ c: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Media Types").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                ForEach(biblio.types.filter { !$0.ids.isEmpty }) { t in
                    let n = c["t\(t.id)"] ?? 0
                    Button { trier(.type(t.id)) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: t.icone).font(.title3).foregroundStyle(.tint).frame(width: 26).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.titre).font(.subheadline.bold()).lineLimit(1)
                                Text(n == 0 ? "Nothing left" : "\(Format.nombre(n)) left").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .fondCarte()
                    }
                    .buttonStyle(.plain)
                    .disabled(n == 0)
                    .opacity(n == 0 ? 0.5 : 1)
                }
            }
        }
    }

    private func albums(_ c: [String: Int]) -> some View {
        let tous = biblio.albums.filter { !$0.ids.isEmpty }
        let liste = tous.filter { recherche.isEmpty || tous.count <= 12 || $0.titre.localizedCaseInsensitiveContains(recherche) }
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { albumsOuverts.toggle() } } label: {
                HStack {
                    Text("Albums").font(.headline)
                    Text(Format.nombre(tous.count)).foregroundStyle(.secondary)
                    Spacer()
                    Chevron(ouvert: albumsOuverts)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if albumsOuverts {
                if tous.count > 12 { TextField("Search albums", text: $recherche).textFieldStyle(.roundedBorder).padding(.horizontal, 14).padding(.bottom, 8) }
                LazyVStack(spacing: 0) {
                    ForEach(liste) { a in
                        Divider().padding(.leading, 14)
                        ligne(a.titre, "rectangle.stack", c["al" + a.id] ?? 0, miniature: a.ids.first) { trier(.album(a.id)) }
                    }
                }
            }
        }
        .fondCarte()
    }

    private func annees(_ c: [String: Int]) -> some View {
        let annees = Dictionary(grouping: biblio.mois, by: \.annee).sorted { $0.key > $1.key }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Years").font(.headline)
            ForEach(annees, id: \.key) { an, mois in
                let n = c["a\(an)"] ?? 0, ouverte = nav.anneesOuvertes?.contains(an) ?? false
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Button { trier(.annee(an)) } label: {
                            HStack {
                                Text(an == 0 ? String(localized: "No Date") : String(an)).font(.title3.bold())
                                Spacer()
                                if n == 0 { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Nothing left") }
                                else { Text("\(Format.nombre(n)) left").foregroundStyle(.secondary).monospacedDigit() }
                            }
                            .padding(.vertical, 14).padding(.leading, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(n == 0)
                        .help("Sort the whole year")
                        Button { withAnimation(.snappy) { basculer(an) } } label: { Chevron(ouvert: ouverte).frame(width: 44, height: 44).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .help(ouverte ? "Hide months" : "Show months")
                            .accessibilityLabel(ouverte ? "Hide months" : "Show months")
                    }
                    if ouverte {
                        ForEach(mois) { m in
                            Divider().padding(.leading, 14)
                            ligne(m.annee == 0 ? String(localized: "No Date") : Format.nomMois(m.mois), "calendar", c["m\(m.annee)-\(m.mois)"] ?? 0, miniature: m.ids.first) { trier(.mois(m.annee, m.mois)) }
                        }
                    }
                }
                .fondCarte()
            }
        }
    }

    private func basculer(_ an: Int) {
        var s = nav.anneesOuvertes ?? []
        if s.remove(an) == nil { s.insert(an) }
        nav.anneesOuvertes = s
    }

    private func ligne(_ titre: String, _ icone: String, _ n: Int, miniature: String? = nil, aide: LocalizedStringKey? = nil, vide: String = "✓", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let id = miniature, let a = biblio.asset(id) {
                    VueImage(asset: a, remplir: true, reseau: false).frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                } else {
                    Image(systemName: icone).foregroundStyle(.tint).frame(width: 36, height: 36).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(titre).font(.body.weight(.medium)).lineLimit(1)
                    if let aide { Text(aide).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(n == 0 ? vide : Format.nombre(n)).font(.callout.monospacedDigit()).foregroundStyle(n == 0 && vide == "✓" ? .green : .secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(n == 0)
    }
}

private struct Chevron: View {
    let ouvert: Bool
    var body: some View { Image(systemName: "chevron.right").rotationEffect(.degrees(ouvert ? 90 : 0)).foregroundStyle(.tertiary) }
}

private extension View {
    func fondCarte() -> some View {
        background(.background.secondary, in: RoundedRectangle(cornerRadius: 16)).contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// Ce qui attend dans la revue, ou la compression en cours.
private struct BandeauRevue: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Atelier.self) private var atelier
    let action: () -> Void

    var body: some View {
        let b = biblio.bilan
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: atelier.etat == .enCours ? "gearshape.2.fill" : "checklist").font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if atelier.etat == .enCours {
                        Text("Compressing \(atelier.position) of \(atelier.total)").font(.headline)
                        HStack(spacing: 8) {
                            ProgressView(value: min(1, max(0, atelier.progression))).tint(.white).frame(maxWidth: 200)
                            Text(Format.reste(atelier.restant)).font(.caption)
                        }
                    } else {
                        Text(titre(b)).font(.headline)
                        Text(b.place > 0 ? "\(Format.taille(b.place)) will be freed once you confirm" : "Check and confirm").font(.subheadline).opacity(0.9)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .padding(16)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [.red, .orange], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func titre(_ b: Bilan) -> String {
        var p: [String] = []
        if b.aSupprimer > 0 { p.append(String(localized: "\(Format.nombre(b.aSupprimer)) to delete")) }
        if b.aCompresser > 0 { p.append(String(localized: "\(Format.nombre(b.aCompresser)) to compress")) }
        return p.isEmpty ? String(localized: "Review") : p.joined(separator: " · ")
    }
}
