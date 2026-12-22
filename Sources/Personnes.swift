// Trier par personne : les visages trouvés, réunis par personne, et la page où l'on choisit une ou plusieurs personnes.
// Tout reste dans la base de l'app, sur ce Mac. On peut donner un nom, réunir deux groupes qui sont la même personne, ou cacher quelqu'un.
import Photos
import SwiftUI

/// Ce que le reste de l'app a besoin de savoir.
struct Gens {
    var photos: [String: Set<String>] = [:]     // personne → photos
    var nombre: [String: Int] = [:]             // photo → visages dessus (0 : regardée, personne)
    var noms: [String: String] = [:]
}

struct Personne: Identifiable, Equatable {
    let id: String
    var nom: String?
    var cachee = false
    var centres: [[Float]] = []
    var photos: Set<String> = []
    var couverture: (photo: String, place: Visage)?
    /// On y a touché : elle ne sera pas redessinée.
    var fixe: Bool { nom != nil || cachee || centres.count > 1 }
    static func == (a: Personne, b: Personne) -> Bool { a.id == b.id && a.nom == b.nom && a.cachee == b.cachee && a.photos == b.photos && a.couverture?.photo == b.couverture?.photo }
}

@MainActor
@Observable
final class Personnes {
    nonisolated static let cle = "personnes"
    /// Un visage plus petit que cela, c'est un passant au fond.
    nonisolated static let passant = 0.03

    private(set) var liste: [Personne] = []     // les plus présentes d'abord
    private(set) var enCours = false
    private(set) var fait = 0
    private(set) var total = 0
    private(set) var actif = true
    private(set) var lu = false
    @ObservationIgnored private var visages: [VisageVu] = []
    @ObservationIgnored private var vues: [String: String] = [:]        // photo → signature
    @ObservationIgnored private var tentees: Set<String> = []           // illisibles pour l'instant : pas avant le prochain lancement
    @ObservationIgnored private var tache: Task<Void, Never>?

    var visible: Bool { Reconnaissance.possible && actif }
    var aDesDonnees: Bool { !visages.isEmpty || liste.contains(where: \.fixe) }
    /// Celles que l'on propose d'abord : ni cachées, ni croisées une ou deux fois.
    var montrees: [Personne] { liste.filter { !$0.cachee && ($0.photos.count >= 5 || $0.nom != nil) } }
    func personne(_ id: String) -> Personne? { liste.first { $0.id == id } }

    /// À appeler quand la photothèque ou l'analyse a changé.
    func suivre(_ biblio: Bibliotheque, _ analyse: Analyse, actif a: Bool) async {
        actif = a
        guard Reconnaissance.possible, a else { tache?.cancel(); if !biblio.gens.photos.isEmpty { biblio.poser(Gens()) }; return }
        guard tache == nil, analyse.pret, !analyse.enCours else { return }
        let t = Task {
            if !lu { await relire(biblio) }
            await regarder(biblio, analyse)
            publier(biblio, analyse)
        }
        tache = t
        await t.value
        tache = nil
    }

    private func relire(_ biblio: Bibliotheque) async {
        let base = biblio.base
        let (v, s, p) = await Task.detached(priority: .userInitiated) { () -> ([VisageVu], [String: String], [Personne]) in
            var v: [VisageVu] = [], s: [String: String] = [:], p: [Personne] = []
            let m = Valeur.texte(Reconnaissance.modele)
            try? base.lire("SELECT photo, signature FROM visagesvus WHERE modele = ?", [m]) { s[$0.texte(0) ?? ""] = $0.texte(1) ?? "" }
            try? base.lire("SELECT photo, x, y, l, h, q, v, personne FROM visage ORDER BY photo, rang") { x in
                guard let id = x.texte(0), s[id] != nil, let d = x.blob(6), d.count == Reconnaissance.dimension * 4 else { return }
                v.append(VisageVu(photo: id, place: Visage(x: x.reel(1), y: x.reel(2), l: x.reel(3), h: x.reel(4), q: x.reel(5)), v: Analyse.flottants(d), personne: x.texte(7)))
            }
            try? base.lire("SELECT id, nom, cachee, centres FROM personne") { x in
                let f = Analyse.flottants(x.blob(3) ?? Data()), n = Reconnaissance.dimension
                p.append(Personne(id: x.texte(0) ?? "", nom: x.texte(1), cachee: x.entier(2) != 0, centres: stride(from: 0, to: f.count / n * n, by: n).map { Array(f[$0..<$0 + n]) }))
            }
            return (v, s, p)
        }.value
        visages = v; vues = s; liste = p
        lu = true
    }

    /// Les photos où l'analyse a vu quelqu'un, et que l'on n'a pas encore regardées de près.
    private func regarder(_ biblio: Bibliotheque, _ analyse: Analyse) async {
        let l = biblio.tous.compactMap { id -> PHAsset? in
            guard !tentees.contains(id), let a = biblio.asset(id), a.mediaType == .image else { return nil }
            let s = biblio.fiches[id]?.signature ?? ""
            if let vue = vues[id], vue == s || s.isEmpty { return nil }        // retouchée depuis : à refaire
            if let d = a as? ElementDemo { return d.gens.isEmpty ? nil : a }
            return analyse.visages(id).contains { $0.h >= 0.02 } ? a : nil
        }
        guard !l.isEmpty else { return }
        enCours = true; fait = 0; total = l.count
        defer { enCours = false }
        var neufs = 0, palier = 400
        for k in stride(from: 0, to: l.count, by: 24) where !Task.isCancelled {
            while Analyse.doitAttendre && !Task.isCancelled { try? await Task.sleep(for: .seconds(20)) }
            let paquet = Array(l[k..<min(k + 24, l.count)])
            let res = await withTaskGroup(of: [(String, [VisageVu]?)].self) { g in
                for o in 0..<3 {
                    let part = stride(from: o, to: paquet.count, by: 3).map { paquet[$0] }
                    g.addTask(priority: .utility) {
                        part.map { a in
                            autoreleasepool {
                                if let d = a as? ElementDemo { return (d.localIdentifier, d.visages()) }
                                return (a.localIdentifier, Images.locale(a, cote: Regard.cote).flatMap { Reconnaissance.visages($0, photo: a.localIdentifier) })
                            }
                        }
                    }
                }
                return await g.reduce(into: []) { $0 += $1 }
            }
            var e: [(String, [Valeur])] = []
            for (id, v) in res {
                guard let v else { tentees.insert(id); continue }
                let s = biblio.fiches[id]?.signature ?? ""
                if vues[id] != nil { visages.removeAll { $0.photo == id } }
                vues[id] = s; visages += v; neufs += v.count
                e.append(("DELETE FROM visage WHERE photo = ?", [.texte(id)]))
                for (r, x) in v.enumerated() {
                    e.append(("INSERT INTO visage VALUES(?, ?, ?, ?, ?, ?, ?, ?, NULL)", [.texte(id), .entier(Int64(r)), .reel(x.place.x), .reel(x.place.y), .reel(x.place.l), .reel(x.place.h), .reel(x.place.q), .blob(Analyse.donnees(x.v))]))
                }
                e.append(("INSERT OR REPLACE INTO visagesvus VALUES(?, ?, ?)", [.texte(id), .texte(s), .texte(Reconnaissance.modele)]))
            }
            biblio.noter(e)
            fait = k + paquet.count
            // les premières personnes se montrent sans attendre la fin
            if fait >= palier && fait < l.count && neufs > 0 { palier *= 2; await ranger(biblio, tout: true); publier(biblio, analyse) }
        }
        guard neufs > 0, !Task.isCancelled else { return }
        await ranger(biblio, tout: Double(neufs) > 0.2 * Double(visages.count))
    }

    /// Réunit les visages par personne. Beaucoup de nouveaux : on redessine tout ; quelques-uns : ils rejoignent ce qui existe.
    private func ranger(_ biblio: Bibliotheque, tout: Bool) async {
        let v = visages, connues = liste.map { Repere(id: $0.id, centres: $0.centres) }, fixes = liste.filter(\.fixe).map { Repere(id: $0.id, centres: $0.centres) }
        let (r, p) = await Task.detached(priority: .utility) { tout ? Reconnaissance.refaire(v, fixes: fixes) : Reconnaissance.completer(v, connues: connues) }.value
        guard visages.count == r.count else { return }
        let avant = Dictionary(liste.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        visages = r
        liste = p.map { Personne(id: $0.id, nom: avant[$0.id]?.nom, cachee: avant[$0.id]?.cachee ?? false, centres: $0.centres) }
        enregistrer(biblio)
    }

    private var lignesPersonnes: [(String, [Valeur])] {
        [("DELETE FROM personne", [])] + liste.map { p in ("INSERT INTO personne VALUES(?, ?, ?, ?)", [.texte(p.id), Valeur(p.nom), .entier(p.cachee ? 1 : 0), .blob(Analyse.donnees(p.centres.flatMap { $0 }))]) }
    }

    private func enregistrer(_ biblio: Bibliotheque) {
        var e = lignesPersonnes + [("UPDATE visage SET personne = NULL", [])]
        var rang: [String: Int] = [:]
        for v in visages {
            let r = rang[v.photo, default: 0]
            rang[v.photo] = r + 1
            if let q = v.personne { e.append(("UPDATE visage SET personne = ? WHERE photo = ? AND rang = ?", [.texte(q), .texte(v.photo), .entier(Int64(r))])) }
        }
        biblio.noter(e)
    }

    /// Prépare l'affichage, et dit au reste de l'app qui est où.
    private func publier(_ biblio: Bibliotheque, _ analyse: Analyse? = nil) {
        guard lu, actif else { return }
        var g = Gens(), photos: [String: Set<String>] = [:], mieux: [String: (Double, String, Visage)] = [:]
        if let analyse { for id in biblio.tous { if let m = analyse.mesures[id], vues[id] == nil { g.nombre[id] = m.v.filter { $0.h >= Self.passant }.count } } } else { g.nombre = biblio.gens.nombre }
        for id in vues.keys { g.nombre[id] = 0 }
        for v in visages where biblio.asset(v.photo) != nil {
            if v.place.h >= Self.passant || v.personne != nil { g.nombre[v.photo, default: 0] += 1 }
            guard let q = v.personne else { continue }
            photos[q, default: []].insert(v.photo)
            let note = v.place.q * min(1, v.place.h / 0.15)
            if note > mieux[q]?.0 ?? -1 { mieux[q] = (note, v.photo, v.place) }
        }
        for i in liste.indices {
            let id = liste[i].id
            liste[i].photos = photos[id] ?? []
            liste[i].couverture = mieux[id].map { ($0.1, $0.2) }
            if let n = liste[i].nom { g.noms[id] = n }
        }
        liste.sort { ($0.photos.count, $0.id) > ($1.photos.count, $1.id) }
        g.photos = photos
        biblio.poser(g)
    }

    // MARK: - Ce que l'on corrige

    func nommer(_ id: String, _ nom: String, _ biblio: Bibliotheque) {
        guard let i = liste.firstIndex(where: { $0.id == id }) else { return }
        let n = nom.trimmingCharacters(in: .whitespacesAndNewlines)
        liste[i].nom = n.isEmpty ? nil : n
        biblio.noter(lignesPersonnes); publier(biblio)
    }

    func cacher(_ ids: [String], _ oui: Bool, _ biblio: Bibliotheque) {
        for i in liste.indices where ids.contains(liste[i].id) { liste[i].cachee = oui }
        biblio.noter(lignesPersonnes); publier(biblio)
    }

    /// C'est la même personne : la première reçoit les visages et les empreintes des autres. Rend celle qui reste.
    @discardableResult
    func reunir(_ ids: [String], _ biblio: Bibliotheque) -> String? {
        let l = ids.compactMap(personne)
        guard l.count > 1, let tete = l.first(where: { $0.nom != nil }) ?? l.max(by: { $0.photos.count < $1.photos.count }), let i = liste.firstIndex(where: { $0.id == tete.id }) else { return nil }
        let autres = Set(l.map(\.id)).subtracting([tete.id])
        liste[i].centres += l.filter { autres.contains($0.id) }.flatMap(\.centres)
        for k in visages.indices { if let q = visages[k].personne, autres.contains(q) { visages[k].personne = tete.id } }
        liste.removeAll { autres.contains($0.id) }
        biblio.noter(lignesPersonnes + autres.map { ("UPDATE visage SET personne = ? WHERE personne = ?", [.texte(tete.id), .texte($0)]) })
        publier(biblio)
        return tete.id
    }

    /// Oublie tous les visages et tous les noms, copies de secours comprises.
    func effacer(_ biblio: Bibliotheque) {
        tache?.cancel()
        visages = []; vues = [:]; liste = []; tentees = []
        biblio.poser(Gens())
        let vider = ["DELETE FROM visage", "DELETE FROM visagesvus", "DELETE FROM personne", "VACUUM"], base = biblio.base
        Task.detached(priority: .utility) {
            for s in vider { try? base.executer(s) }
            for u in Stockage.listeCopies() { if let b = try? Base(u) { for s in vider { try? b.executer(s) } } }
        }
    }
}

// MARK: - Affichage

/// Le visage de quelqu'un, dans un rond.
struct Portrait: View {
    let personne: Personne
    let taille: CGFloat
    @Environment(Bibliotheque.self) private var biblio
    @State private var image: CGImage?
    private static let cache = NSCache<NSString, CGImage>()

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
            else { Image(systemName: "person.fill").font(.system(size: taille * 0.4)).foregroundStyle(.tertiary) }
        }
        .frame(width: taille, height: taille)
        .clipShape(Circle())
        .accessibilityLabel(personne.nom ?? String(localized: "Unnamed person"))
        .task(id: personne.couverture?.photo) {
            guard let c = personne.couverture, let a = biblio.asset(c.photo) else { return }
            let cle = "\(c.photo)|\(c.place.x)" as NSString
            if let i = Self.cache.object(forKey: cle) { image = i; return }
            let v = c.place
            let im = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let i = Images.locale(a, cote: v.h > 0.12 ? 1024 : 2048) else { return nil }
                let L = Double(i.width), H = Double(i.height), k = min(max(v.l * L, v.h * H) * 1.7, L, H)
                let x = min(max(0, v.x * L - k / 2), L - k), y = min(max(0, (1 - v.y) * H - k / 2), H - k)
                return i.cropping(to: CGRect(x: x, y: y, width: k, height: k))
            }.value
            if let im { Self.cache.setObject(im, forKey: cle) }
            if !Task.isCancelled { image = im }
        }
    }
}

/// Choisir une ou plusieurs personnes, puis trier leurs photos.
struct PagePersonnes: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Personnes.self) private var personnes
    @Environment(Navigation.self) private var nav
    @State private var reunir = false
    @State private var toutes = false
    @State private var cachees = false
    @State private var renomme: Personne?
    @State private var nom = ""

    /// Gardées dans la navigation : on les retrouve en revenant du tri.
    private var choisies: [String] { nav.gensChoisis }

    var body: some View {
        let l = personnes.liste.filter { cachees ? $0.cachee : !$0.cachee && (toutes || $0.photos.count >= 5 || $0.nom != nil) && !$0.photos.isEmpty }
        let c = biblio.comptes(nav.filtre), rares = personnes.liste.filter { !$0.cachee && $0.photos.count < 5 && $0.nom == nil && !$0.photos.isEmpty }.count, nbCachees = personnes.liste.filter(\.cachee).count
        VStack(spacing: 0) {
            if l.isEmpty && !cachees {
                if personnes.enCours || !personnes.lu {
                    ContentUnavailableView { ProgressView() } description: { Text("Looking for the people in your photos…") }
                } else {
                    ContentUnavailableView("No People Yet", systemImage: "person.2", description: Text("People appear here once your photos have been analyzed."))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Click one or more people, then choose what to sort.").font(.callout).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 8)], spacing: 14) { ForEach(l) { carte($0, c["p" + $0.id] ?? 0) } }
                        HStack(spacing: 16) {
                            if rares > 0 && !cachees { Button(toutes ? "Hide People Seen Only a Few Times" : "Show \(Format.nombre(rares)) More, Seen Only a Few Times") { toutes.toggle() } }
                            if nbCachees > 0 || cachees { Button(cachees ? "Back to Everyone" : "Show Hidden (\(Format.nombre(nbCachees)))") { cachees.toggle(); nav.gensChoisis = [] } }
                        }
                        .buttonStyle(.link)
                    }
                    .padding(20)
                }
            }
            if !choisies.isEmpty { barre }
        }
        .navigationTitle("People")
        .navigationSubtitle("")
        .onChange(of: personnes.liste.map(\.id)) { let i = Set(personnes.liste.map(\.id)); nav.gensChoisis.removeAll { !i.contains($0) } }
        .confirmationDialog("Are these \(Format.nombre(choisies.count)) groups one person?", isPresented: $reunir) {
            Button("Put Them Together") { if let id = personnes.reunir(choisies, biblio) { nav.gensChoisis = [id] } }
        } message: { Text("Their photos will be under one face. This can't be undone.") }
        .alert("Name", isPresented: Binding(get: { renomme != nil }, set: { if !$0 { renomme = nil } })) {
            TextField("Name", text: $nom)
            Button("Save") { if let p = renomme { personnes.nommer(p.id, nom, biblio) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func carte(_ p: Personne, _ reste: Int) -> some View {
        let choisie = choisies.contains(p.id)
        return VStack(spacing: 5) {
            Button { if choisie { nav.gensChoisis.removeAll { $0 == p.id } } else { nav.gensChoisis.append(p.id) } } label: {
                Portrait(personne: p, taille: 92)
                    .padding(4)
                    .overlay { Circle().strokeBorder(choisie ? Color.accentColor : .clear, lineWidth: 4) }
                    .overlay(alignment: .bottomTrailing) {
                        if choisie { Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor) }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(choisie ? .isSelected : [])
            Button { nommer(p) } label: { Text(p.nom ?? String(localized: "Add Name")).font(.callout.weight(p.nom == nil ? .regular : .medium)).foregroundStyle(p.nom == nil ? Color.accentColor : .primary).lineLimit(1) }
                .buttonStyle(.plain).help("Give this person a name, on this Mac only")
            Text(reste == 0 ? "Nothing left" : "\(Format.nombre(reste)) left").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contextMenu {
            Button("Name…") { nommer(p) }
            Button(p.cachee ? "Show Again" : "Hide") { personnes.cacher([p.id], !p.cachee, biblio); nav.gensChoisis.removeAll { $0 == p.id } }
        }
    }

    private func nommer(_ p: Personne) { nom = p.nom ?? ""; renomme = p }

    /// Ce que l'on peut trier avec les personnes choisies, chaque fois avec le nombre de photos.
    private var barre: some View {
        let l = choisies.compactMap(personnes.personne), plusieurs = l.count > 1
        return HStack(spacing: 10) {
            HStack(spacing: -12) { ForEach(l.prefix(5)) { Portrait(personne: $0, taille: 34).overlay(Circle().strokeBorder(.background, lineWidth: 2)) } }
            Text(l.allSatisfy { $0.nom != nil } ? l.compactMap(\.nom).formatted(.list(type: .and).locale(Format.langue)) : plusieurs ? String(localized: "\(Format.nombre(l.count)) people chosen") : String(localized: "1 person chosen")).fontWeight(.medium).lineLimit(1)
            Button { nav.gensChoisis = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Deselect everyone").accessibilityLabel("Deselect everyone")
            if plusieurs { Button("Same Person…") { reunir = true }.help("These are photos of one person: put them together") }
            Spacer(minLength: 8)
            if plusieurs {
                aller("At Least One of Them", .uneAuMoins, "Photos with any of these people")
                aller("Only Them", .seules, "Photos with these people and nobody else")
                aller("All Together", .ensemble, "Photos with all of these people, and maybe others", fort: true)
            } else {
                aller("Alone", .seules, "Photos with this person and nobody else")
                aller("All Their Photos", .ensemble, "Photos with this person, alone or with others", fort: true)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    @ViewBuilder private func aller(_ t: LocalizedStringKey, _ r: Reunion, _ aide: LocalizedStringKey, fort: Bool = false) -> some View {
        let s = Source.personnes(choisies, r), n = biblio.reste(s, nav.filtre)
        let b = Button { nav.destination = .trier(s) } label: { HStack(spacing: 6) { Text(t); Text(Format.nombre(n)).opacity(0.7).monospacedDigit() } }.disabled(n == 0).help(aide)
        if fort { b.buttonStyle(.borderedProminent) } else { b }
    }
}
