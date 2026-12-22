// La photothèque et les choix. Rien ne quitte le Mac. Rien n'est supprimé sans la confirmation de macOS,
// et ce qui est supprimé reste 30 jours dans « Supprimés récemment ».
//
// Règle d'or : un choix n'est jamais effacé parce qu'une photo n'est pas visible (accès limité, autre photothèque,
// iCloud en retard). Il est marqué « absent », puis oublié seulement après 30 jours d'absence, accès complet.
import Photos
import SwiftUI

/// Quels choix absents peut-on oublier ? À part, pour pouvoir le vérifier (tests).
enum Presence {
    static let delai: TimeInterval = 30 * 86400
    static func aOublier(absents: [String: Date], total: Int, accesComplet: Bool, maintenant: Date = Date()) -> [String] {
        // beaucoup d'absents d'un coup : c'est une autre photothèque, pas des photos supprimées
        guard accesComplet, total > 0, absents.count * 4 <= total else { return [] }
        return absents.filter { maintenant.timeIntervalSince($0.value) > delai }.map(\.key)
    }
}

/// Ce que l'on vérifie juste avant de supprimer.
struct Controle {
    var ok: [PHAsset] = []
    /// L'exemplaire qui devait rester a disparu, ou part aussi : ceux-ci sont remis à trier.
    var retenus: [PHAsset] = []
}

/// Ce que les choix en attente libéreront.
struct Bilan: Equatable {
    var aSupprimer = 0, aCompresser = 0
    var octetsSupprimes: Int64 = 0, gain: Int64 = 0
    var place: Int64 { octetsSupprimes + gain }
    var nombre: Int { aSupprimer + aCompresser }
}

struct EntreeJournal: Identifiable {
    let id: Int64
    let date: Date
    let action: String          // supprimer | compresser
    let nom: String
    let avant: Int64
    let apres: Int64
    let nouveau: String?
    let note: String?
}

@MainActor
@Observable
final class Bibliotheque {
    var autorisation: PHAuthorizationStatus = Stockage.demo ? .authorized : PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var charge = false
    private(set) var decisions: [String: Decision] = [:]
    private(set) var version = 0                       // change à chaque choix ou lecture : sert aux compteurs
    private(set) var l = Lecture()
    private(set) var fiches: [String: Fiche] = [:]
    private(set) var mesure: (fait: Int, total: Int)?  // mesure des tailles en cours
    private(set) var favoris: [String: Bool] = [:]     // favoris changés ici, en attendant que Photos les relise
    private(set) var albumsRecents: [String] = []
    private(set) var peutAnnuler = false
    private(set) var peutRefaire = false
    /// Dernière annulation : l'écran de tri revient sur cette photo.
    private(set) var retour: (ids: [String], n: Int) = ([], 0)
    /// À dire à la personne : copie de secours reprise, base illisible…
    var avis: String?
    private(set) var triesSession = 0
    let config: Config
    let base: Base

    @ObservationIgnored private var absents: [String: Date] = [:]
    @ObservationIgnored private var annulables: [[String: Decision?]] = []
    @ObservationIgnored private var refaisables: [[String: Decision?]] = []
    @ObservationIgnored private var memo: [String: [String: Int]] = [:]
    @ObservationIgnored private var memoBilan: Bilan?
    @ObservationIgnored private var memoVersion = -1
    @ObservationIgnored private var observateur: Observateur?
    @ObservationIgnored private var lectureEnCours = false
    @ObservationIgnored private var relire = false
    @ObservationIgnored private var attente: Task<Void, Never>?
    @ObservationIgnored private var mesureEnCours = false
    @ObservationIgnored private var modifs: [String: Double] = [:]

    /// Qui est sur quelle photo, trouvé par `Personnes`.
    private(set) var gens = Gens()
    func poser(_ g: Gens) { gens = g; version += 1 }

    var tous: [String] { l.tous }
    var mois: [Mois] { l.mois }
    var albums: [Album] { l.albums }
    var types: [TypeMedia] { l.types }

    init() {
        let (b, reprise) = Stockage.ouvrir()
        base = b
        config = Stockage.lire(Config.self, Stockage.config) ?? Config()
        if reprise && !Stockage.demo { avis = String(localized: "Photo Sort's file was damaged. Your most recent backup was restored.") }
        try? b.lire("SELECT id, choix, reglage, raison, reference, date, absent FROM decision") { r in
            guard let id = r.texte(0), let c = r.texte(1).flatMap(Choix.init(rawValue:)) else { return }
            decisions[id] = Decision(choix: c, reglage: Stockage.deJson(Reglage.self, r.texte(2)), raison: r.texte(3).flatMap(Raison.init(rawValue:)),
                                     reference: r.texte(4), date: Date(timeIntervalSince1970: r.reel(5)))
            if let t = r.reelOuNul(6) { absents[id] = Date(timeIntervalSince1970: t) }
        }
        try? b.lire("SELECT id, modif, total, live, cache, raw, jpeg, signature FROM fiche") { r in
            guard let id = r.texte(0) else { return }
            modifs[id] = r.reel(1)
            fiches[id] = Fiche(total: r.entier(2), live: r.entier(3), cache: r.entier(4), raw: r.entier(5), jpeg: r.entier(6), signature: r.texte(7) ?? "")
        }
        albumsRecents = Stockage.deJson([String].self, b.meta("albumsRecents")) ?? []
        if !Stockage.demo { Task.detached(priority: .background) { Stockage.sauvegarder(b) } }
        if acces { charger() }
    }

    var acces: Bool { autorisation == .authorized || autorisation == .limited }

    func demanderAcces() async {
        autorisation = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if acces { charger() }
    }

    // MARK: - Lecture

    func charger() {
        if observateur == nil && !Stockage.demo {
            let o = Observateur { [weak self] c in Task { @MainActor in self?.changement(c) } }
            PHPhotoLibrary.shared().register(o)
            observateur = o
        }
        guard !lectureEnCours else { relire = true; return }
        lectureEnCours = true
        let c = config
        Task {
            let lu = await Task.detached(priority: .userInitiated) { Lecture.lire(c) }.value
            installer(lu)
            lectureEnCours = false
            if relire { relire = false; charger() }
        }
    }

    /// Photos a changé : on ne relit que ce qu'il faut.
    private func changement(_ c: PHChange) {
        guard charge, !lectureEnCours else { relire = true; return }
        switch l.appliquer(c, config) {
        case .rien: return
        case .faite:
            favoris = favoris.filter { id, f in l.parId[id].map { $0.isFavorite != f } ?? false }
            version += 1
            mesurer()
        case .toutRelire:
            attente?.cancel()
            attente = Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { charger() }
            }
        }
    }

    func relireMaintenant() async {
        while lectureEnCours { try? await Task.sleep(for: .milliseconds(50)) }
        lectureEnCours = true
        let c = config
        installer(await Task.detached(priority: .userInitiated) { Lecture.lire(c) }.value)
        lectureEnCours = false
        if relire { relire = false; charger() }
    }

    private func installer(_ lu: Lecture) {
        l = lu
        var e: [(String, [Valeur])] = []
        let maintenant = Date()
        for id in decisions.keys {
            if lu.parId[id] == nil {
                if absents[id] == nil {
                    absents[id] = maintenant
                    e.append(("UPDATE decision SET absent = ? WHERE id = ?", [.reel(maintenant.timeIntervalSince1970), .texte(id)]))
                }
            } else if absents.removeValue(forKey: id) != nil {
                e.append(("UPDATE decision SET absent = NULL WHERE id = ?", [.texte(id)]))
            }
        }
        for id in Presence.aOublier(absents: absents, total: decisions.count, accesComplet: autorisation == .authorized) {
            decisions[id] = nil
            absents[id] = nil
            e.append(("DELETE FROM decision WHERE id = ?", [.texte(id)]))
        }
        ecrire(e)
        favoris = favoris.filter { id, f in lu.parId[id].map { $0.isFavorite != f } ?? false }
        version += 1
        charge = true
        mesurer()
    }

    private func ecrire(_ e: [(String, [Valeur])]) {
        do { try base.lot(e) } catch { avis = String(localized: "Your last choices couldn't be saved: \(error.localizedDescription)") }
    }

    // MARK: - Éléments

    func asset(_ id: String) -> PHAsset? { l.parId[id] }
    func protegee(_ id: String) -> Bool { l.protegees.contains(id) }
    func choix(_ id: String) -> Choix? { decisions[id]?.choix }
    func choix(_ a: PHAsset) -> Choix? { decisions[a.localIdentifier]?.choix }
    func fiche(_ a: PHAsset) -> Fiche { fiches[a.localIdentifier] ?? Fiche() }
    func taille(_ a: PHAsset) -> Int64 { fiches[a.localIdentifier]?.total ?? 0 }
    func albums(de a: PHAsset) -> [Album] { l.dansAlbum.contains(a.localIdentifier) ? l.albums.filter { $0.ids.contains(a.localIdentifier) } : [] }

    func correspond(_ id: String, _ f: Filtre) -> Bool {
        guard let a = l.parId[id] else { return false }
        if f.media != .tout && (f.media == .videos) != (a.mediaType == .video) { return false }
        if f.horsAlbum && l.dansAlbum.contains(id) { return false }
        if f.sansFavoris && estFavori(a) { return false }
        if f.tailleMin > 0 && (fiches[id]?.total ?? 0) < f.tailleMin { return false }
        if let v = f.visages, !(gens.nombre[id].map(v.accepte) ?? false) { return false }
        if let an = f.annee, let r = l.rang[id], Int(l.annees[r]) != an { return false }
        return true
    }

    /// Tous les éléments d'une source, du plus récent au plus ancien.
    func ids(_ s: Source) -> [String] {
        switch s {
        case .tout, .gardees: return l.tous
        case .ceJour:
            let (md, an) = Self.aujourdhui
            return l.tous.indices.filter { l.jours[$0] == md && l.annees[$0] < an }.map { l.tous[$0] }
        case let .annee(a): return l.mois.filter { $0.annee == a }.flatMap(\.ids)
        case let .mois(a, m): return l.mois.first { $0.annee == a && $0.mois == m }?.ids ?? []
        case let .album(id): return l.albums.first { $0.id == id }?.ids ?? []
        case let .type(t): return l.types.first { $0.id == t }?.ids ?? []
        case let .personnes(p, r):
            let e = p.map { gens.photos[$0] ?? [] }
            return l.tous.filter { id in
                switch r {
                case .ensemble: e.allSatisfy { $0.contains(id) }
                case .seules: gens.nombre[id] == p.count && e.allSatisfy { $0.contains(id) }
                case .uneAuMoins: e.contains { $0.contains(id) }
                }
            }
        case .suggestion: return []                    // c'est l'analyse qui les connaît
        }
    }

    func titre(_ s: Source) -> String {
        switch s {
        case .tout: return String(localized: "All Photos")
        case let .annee(a): return a == 0 ? String(localized: "No Date") : String(a)
        case let .mois(a, m): return Format.mois(a, m)
        case let .album(id): return l.albums.first { $0.id == id }?.nom ?? String(localized: "Album")
        case let .type(t): return l.types.first { $0.id == t }?.titre ?? ""
        case let .suggestion(r): return r.titre
        case .gardees: return String(localized: "Already Kept")
        case .ceJour: return String(localized: "On This Day")
        case let .personnes(p, r):
            let noms = p.compactMap { gens.noms[$0] }
            guard noms.count == p.count else { return p.count == 1 ? String(localized: "One Person") : String(localized: "\(Format.nombre(p.count)) People") }
            return noms.joined(separator: r == .uneAuMoins ? " / " : " + ")
        }
    }

    /// Ce qu'il reste à trier dans une source, avec le filtre.
    func reste(_ s: Source, _ f: Filtre) -> Int { ids(s).reduce(0) { $0 + (choix($1) == nil && correspond($1, f) ? 1 : 0) } }

    /// La file à trier : ce qui n'a pas encore de choix, filtré et dans l'ordre demandé.
    func file(_ s: Source, _ f: Filtre) -> [String] {
        let voulu: Choix? = s == .gardees ? .garder : nil
        var r = ids(s).filter { choix($0) == voulu && correspond($0, f) }
        switch f.ordre {
        case .recents: break
        case .anciens: r.reverse()
        case .hasard: r.shuffle()
        case .lourds:
            r = r.enumerated().sorted { a, b in
                let ta = fiches[a.element]?.total ?? -1, tb = fiches[b.element]?.total ?? -1
                return ta != tb ? ta > tb : a.offset < b.offset
            }.map(\.element)
        }
        return r
    }

    /// Ce qui reste à trier, par source. Recalculé seulement si un choix ou la photothèque a changé.
    var comptes: [String: Int] { comptes(Filtre()) }

    /// Les mêmes, parmi ce que le filtre laisse passer : pour l'accueil. « total » compte aussi ce qui est déjà trié.
    /// « octets » : la place prise par ce total ; « octetsTries » : par ce qui est trié.
    func comptes(_ f: Filtre) -> [String: Int] {
        if memoVersion != version { memo = [:]; memoBilan = nil; memoVersion = version }
        let cle = f.actif ? Stockage.json(Filtre(media: f.media, horsAlbum: f.horsAlbum, sansFavoris: f.sansFavoris, tailleMin: f.tailleMin, annee: f.annee, visages: f.visages)) ?? "?" : "c"
        if let c = memo[cle] { return c }
        let passe = { (id: String) in !f.actif || self.correspond(id, f) }
        var c: [String: Int] = [:]
        var octets = 0, tries = 0
        let (md, an) = Self.aujourdhui
        for (i, id) in l.tous.enumerated() where passe(id) {
            let o = Int(fiches[id]?.total ?? 0), ch = choix(id)
            c["total", default: 0] += 1
            octets += o
            if ch != nil { tries += o }
            switch ch {
            case nil:
                c["tout", default: 0] += 1
                if l.jours[i] == md && l.annees[i] < an { c["cejour", default: 0] += 1 }
                if let k = l.moisDe[id] { c["m" + k, default: 0] += 1 }
                c["a\(l.annees[i])", default: 0] += 1
            case .garder: c["gardees", default: 0] += 1
            default: break
            }
        }
        c["octets"] = octets; c["octetsTries"] = tries
        for a in l.albums { c["al" + a.id] = a.ids.reduce(0) { $0 + (choix($1) == nil && passe($1) ? 1 : 0) } }
        for (id, p) in gens.photos { c["p" + id] = p.reduce(0) { $0 + (l.parId[$1] != nil && choix($1) == nil && passe($1) ? 1 : 0) } }
        for t in l.types { c["t\(t.id)"] = t.ids.reduce(0) { $0 + (choix($1) == nil && passe($1) ? 1 : 0) } }
        memo[cle] = c
        return c
    }

    /// La place prise par toute la photothèque, et par ce qui est déjà trié. nil tant que les tailles ne sont pas toutes mesurées.
    var place: (total: Int64, triee: Int64)? {
        guard charge, mesure == nil else { return nil }
        let c = comptes
        guard let t = c["octets"], t > 0 else { return nil }
        return (Int64(t), Int64(c["octetsTries"] ?? 0))
    }

    /// Aujourd'hui (mois × 100 + jour) et l'année en cours : pour « On This Day ».
    nonisolated static var aujourdhui: (Int32, Int32) {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return (Int32((c.month ?? 1) * 100 + (c.day ?? 1)), Int32(c.year ?? 0))
    }

    // MARK: - Choix

    func decider(_ id: String, _ d: Decision?) { decider([id: d]) }

    /// Plusieurs choix en une fois : une seule annulation les défait tous.
    func decider(_ m: [String: Decision?]) {
        let avant = poser(m)
        guard !avant.isEmpty else { return }
        annulables.append(avant)
        if annulables.count > 500 { annulables.removeFirst() }
        refaisables = []
        peutAnnuler = true
        peutRefaire = false
        triesSession += m.values.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
    }

    /// Enregistre et rend l'état d'avant.
    @discardableResult
    private func poser(_ m: [String: Decision?]) -> [String: Decision?] {
        var avant: [String: Decision?] = [:], e: [(String, [Valeur])] = []
        for (id, d) in m {
            let a = decisions[id]
            if a == nil && d == nil { continue }
            avant[id] = .some(a)
            decisions[id] = d
            if let d {
                e.append(("INSERT OR REPLACE INTO decision(id, choix, reglage, raison, reference, date) VALUES(?, ?, ?, ?, ?, ?)",
                          [.texte(id), .texte(d.choix.rawValue), Valeur(Stockage.json(d.reglage)), Valeur(d.raison?.rawValue), Valeur(d.reference), .reel(d.date.timeIntervalSince1970)]))
            } else {
                e.append(("DELETE FROM decision WHERE id = ?", [.texte(id)]))
            }
        }
        if !e.isEmpty { version += 1; ecrire(e) }
        return avant
    }

    func annuler() { if let m = annulables.popLast(), let r = rejouer(m) { refaisables.append(r) }; actualiser() }
    func refaire() { if let m = refaisables.popLast(), let r = rejouer(m) { annulables.append(r) }; actualiser() }

    /// Remet un état, et rend celui qu'il remplace.
    private func rejouer(_ m: [String: Decision?]) -> [String: Decision?]? {
        let m = m.filter { l.parId[$0.key] != nil }       // supprimé entre-temps : plus rien à annuler
        guard !m.isEmpty else { return nil }
        let avant = poser(m)
        retour = (m.keys.sorted { (l.rang[$0] ?? 0) < (l.rang[$1] ?? 0) }, retour.n + 1)
        return avant
    }

    private func actualiser() {
        peutAnnuler = !annulables.isEmpty
        peutRefaire = !refaisables.isEmpty
    }

    var aSupprimer: [PHAsset] { l.tous.filter { choix($0) == .jeter }.compactMap { l.parId[$0] } }
    var aCompresser: [PHAsset] { l.tous.filter { choix($0) == .compresser }.compactMap { l.parId[$0] } }

    /// La place que ce choix libère : tout l'élément s'il est supprimé, une estimation s'il est compressé.
    func gain(_ a: PHAsset, _ d: Decision) -> Int64 {
        switch d.choix {
        case .garder: return 0
        case .jeter: return taille(a)
        case .compresser: return max(0, taille(a) - Compresseur.estimer(a, d.reglage ?? Reglage(qualite: 60, cote: 0), fiche(a)))
        }
    }

    var bilan: Bilan {
        _ = comptes                                    // remet les mémos à jour si besoin
        if let b = memoBilan { return b }
        var b = Bilan()
        for (id, d) in decisions where d.choix != .garder {
            guard let a = l.parId[id] else { continue }
            if d.choix == .jeter { b.aSupprimer += 1; b.octetsSupprimes += gain(a, d) } else { b.aCompresser += 1; b.gain += gain(a, d) }
        }
        memoBilan = b
        return b
    }

    // MARK: - Favoris et albums, pendant le tri

    func estFavori(_ a: PHAsset) -> Bool { favoris[a.localIdentifier] ?? a.isFavorite }

    /// Met ou enlève le cœur dans Photos (pas de confirmation de macOS pour ça).
    func basculerFavori(_ a: PHAsset) async throws {
        let id = a.localIdentifier, nouveau = !estFavori(a)
        favoris[id] = nouveau
        if a is ElementDemo { return }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest(for: a).isFavorite = nouveau }
        } catch {
            favoris[id] = !nouveau
            throw error
        }
    }

    /// Albums où l'on peut ajouter : les récents d'abord, puis par ordre alphabétique.
    var albumsModifiables: [Album] {
        let tous = l.albums.filter(\.modifiable)
        return albumsRecents.compactMap { r in tous.first { $0.id == r } } + tous.filter { !albumsRecents.contains($0.id) }
    }

    func estDans(_ albumId: String, _ a: PHAsset) -> Bool { l.albums.first { $0.id == albumId }?.ids.contains(a.localIdentifier) ?? false }

    func ajouter(_ a: PHAsset, album albumId: String) async throws {
        if !(a is ElementDemo) && !estDans(albumId, a) {
            guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject else {
                throw ErreurCompression.message(String(localized: "This album no longer exists."))
            }
            try await PHPhotoLibrary.shared().performChanges { PHAssetCollectionChangeRequest(for: c)?.addAssets([a] as NSArray) }
        }
        retenir(albumId)
    }

    /// Crée un album (en haut de la liste des albums de Photos) et y met la photo.
    func creerAlbum(_ nom: String, avec a: PHAsset) async throws {
        guard !(a is ElementDemo) else { return }
        var nouvel: String?
        try await PHPhotoLibrary.shared().performChanges {
            let r = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: nom)
            r.addAssets([a] as NSArray)
            nouvel = r.placeholderForCreatedAssetCollection.localIdentifier
        }
        if let nouvel { retenir(nouvel) }
        await relireMaintenant()
    }

    private func retenir(_ albumId: String) {
        albumsRecents = [albumId] + albumsRecents.filter { $0 != albumId }.prefix(7)
        base.poserMeta("albumsRecents", Stockage.json(albumsRecents))
    }

    // MARK: - Tailles

    /// Mesure une fois la taille de chaque élément, en tâche de fond. Un élément modifié est remesuré.
    private func mesurer() {
        guard !mesureEnCours else { return }
        let manquants = l.tous.compactMap { id -> PHAsset? in
            guard let a = l.parId[id] else { return nil }
            return modifs[id] == (a.modificationDate?.timeIntervalSince1970 ?? 0) ? nil : a
        }
        guard !manquants.isEmpty else { mesure = nil; return }
        mesureEnCours = true
        mesure = manquants.count > 200 ? (0, manquants.count) : nil
        Task {
            var fait = 0
            for k in stride(from: 0, to: manquants.count, by: 200) {
                let paquet = Array(manquants[k..<min(k + 200, manquants.count)])
                let res = await Task.detached(priority: .utility) {
                    paquet.map { ($0.localIdentifier, Fiche($0), $0.modificationDate?.timeIntervalSince1970 ?? 0) }
                }.value
                for (id, f, d) in res { fiches[id] = f; modifs[id] = d }
                ecrire(res.map { id, f, d in
                    ("INSERT OR REPLACE INTO fiche VALUES(?, ?, ?, ?, ?, ?, ?, ?)",
                     [.texte(id), .reel(d), .entier(f.total), .entier(f.live), .entier(f.cache), .entier(f.raw), .entier(f.jpeg), .texte(f.signature)])
                })
                fait += paquet.count
                if mesure != nil { mesure = (fait, manquants.count) }
            }
            mesure = nil
            mesureEnCours = false
            version += 1
            mesurer()                                  // ce qui a changé pendant ce temps
        }
    }

    // MARK: - Suppression

    /// L'exemplaire gardé est-il encore là, maintenant, dans Photos ? Demandé à Photos, pas à notre liste.
    func controler(_ liste: [PHAsset]) -> Controle {
        let partants = Set(liste.map(\.localIdentifier))
        let refs = Set(liste.compactMap { decisions[$0.localIdentifier]?.reference })
        var presents: Set<String> = []
        if Stockage.demo { presents = refs.filter { l.parId[$0] != nil } }
        else if !refs.isEmpty {
            let o = PHFetchOptions()
            o.includeHiddenAssets = false
            PHAsset.fetchAssets(withLocalIdentifiers: Array(refs), options: o).enumerateObjects { a, _, _ in presents.insert(a.localIdentifier) }
        }
        return Self.controler(liste, reference: { self.decisions[$0]?.reference }, presents: presents, partants: partants, choix: { self.choix($0) })
    }

    nonisolated static func controler(_ liste: [PHAsset], reference: (String) -> String?, presents: Set<String>, partants: Set<String>, choix: (String) -> Choix?) -> Controle {
        var c = Controle()
        for a in liste {
            if let r = reference(a.localIdentifier), !presents.contains(r) || partants.contains(r) || choix(r) == .jeter { c.retenus.append(a) } else { c.ok.append(a) }
        }
        return c
    }

    struct Suppression { var nombre = 0; var octets: Int64 = 0; var retenus = 0 }

    /// Supprime pour de vrai. macOS demande toujours confirmation. nil si annulé.
    func supprimer(_ demandes: [PHAsset]) async throws -> Suppression? {
        let c = controler(demandes)
        if !c.retenus.isEmpty { poser(Dictionary(uniqueKeysWithValues: c.retenus.map { ($0.localIdentifier, Decision?.none) })) }
        var r = Suppression(retenus: c.retenus.count)
        guard !c.ok.isEmpty else { return r }
        let liste = c.ok
        // la photo gardée reprend les albums de son double, dans la même opération : si l'on refuse, rien ne change
        var reports: [String: [PHAsset]] = [:]
        for a in liste {
            guard let d = decisions[a.localIdentifier], d.raison == .doublon, let g = d.reference.flatMap({ asset($0) }) else { continue }
            for al in albums(de: a) where al.modifiable && !al.ids.contains(g.localIdentifier) { reports[al.id, default: []].append(g) }
        }
        if !Stockage.demo {
            let cibles = reports.compactMap { id, l in PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject.map { ($0, l) } }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for (col, l) in cibles { PHAssetCollectionChangeRequest(for: col)?.addAssets(l as NSArray) }
                    PHAssetChangeRequest.deleteAssets(liste as NSArray)
                }
            } catch let e as NSError where e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue {
                return nil
            }
        }
        r.nombre = liste.count
        r.octets = liste.reduce(0) { $0 + taille($1) }
        let noms = await Task.detached { liste.map { Compresseur.nom($0) } }.value
        var e: [(String, [Valeur])] = []
        for (a, nom) in zip(liste, noms) {
            let id = a.localIdentifier, d = decisions[id]
            e.append(("INSERT INTO journal(date, action, id, nom, avant, apres, note) VALUES(?, 'supprimer', ?, ?, ?, 0, ?)",
                      [.reel(Date().timeIntervalSince1970), .texte(id), .texte(nom), .entier(taille(a)), Valeur(d?.raison?.rawValue)]))
            // une photo jetée pour elle-même apprend au modèle ; un double ou une semblable était bonne, elle ne compte pas
            if a.mediaType == .image, d?.raison != .doublon, d?.raison != .semblable, d?.reference == nil {
                e.append(("INSERT OR REPLACE INTO exemple(id, jetee, mesures, vecteur) SELECT id, 1, mesures, vecteur FROM analyse WHERE id = ? AND vecteur IS NOT NULL", [.texte(id)]))
            }
            e.append(("DELETE FROM decision WHERE id = ?", [.texte(id)]))
            decisions[id] = nil
        }
        ecrire(e)
        version += 1
        if Stockage.demo { l = Demo.sans(Set(liste.map(\.localIdentifier)), l) } else { await relireMaintenant() }
        return r
    }

    // MARK: - Journal

    func noter(_ e: [(String, [Valeur])]) { ecrire(e) }

    func journal(limite: Int = 2000) -> [EntreeJournal] {
        var r: [EntreeJournal] = []
        try? base.lire("SELECT n, date, action, nom, avant, apres, nouveau, note FROM journal ORDER BY date DESC, n DESC LIMIT ?", [.entier(Int64(limite))]) {
            r.append(EntreeJournal(id: $0.entier(0), date: Date(timeIntervalSince1970: $0.reel(1)), action: $0.texte(2) ?? "", nom: $0.texte(3) ?? "",
                                   avant: $0.entier(4), apres: $0.entier(5), nouveau: $0.texte(6), note: $0.texte(7)))
        }
        return r
    }

    /// Place gagnée depuis le début (elle revient quand « Supprimés récemment » est vidé).
    var placeGagnee: Int64 {
        _ = version
        var n: Int64 = 0
        try? base.lire("SELECT COALESCE(SUM(avant - apres), 0) FROM journal") { n = $0.entier(0) }
        return n
    }

    /// Un nouvel élément remplace l'ancien : le choix « gardé » le suit, et les photos supprimées à son profit comptent désormais sur lui.
    func remplace(_ ancien: String, par nouveau: String) {
        var m: [String: Decision?] = [ancien: Decision?.none, nouveau: Decision(choix: .garder)]
        for (id, var d) in decisions where d.reference == ancien && id != ancien { d.reference = nouveau; m[id] = d }
        poser(m)
    }
}

/// Transmet les changements de Photos (nouvelles photos, retouches, suppressions ailleurs).
private final class Observateur: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    let action: @Sendable (PHChange) -> Void
    init(_ action: @escaping @Sendable (PHChange) -> Void) { self.action = action }
    func photoLibraryDidChange(_ c: PHChange) { action(c) }
}
