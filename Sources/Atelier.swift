// L'atelier de compression : prend les éléments marqués « compresser », les télécharge si besoin, les encode
// un par un en tâche de fond (on peut continuer à trier), puis propose de remplacer les originaux en une fois.
// Le travail déjà fait est gardé sur le disque. Un élément retouché entre-temps, ou dont le réglage a changé, est refait :
// une version préparée avant la retouche ne prend jamais sa place.
import Photos
import SwiftUI

/// Un élément préparé, prêt à remplacer son original.
struct Pret: Identifiable, Codable {
    let id: String              // identifiant de l'original
    let fichier: URL
    let anime: URL?
    let nom: String
    let video: Bool
    let avant: Int64
    let apres: Int64
    let signature: String       // fichiers de l'original au moment du travail
    let reglage: Reglage
}

struct Remplacement { var gagne: Int64 = 0; var nombre = 0; var problemes: [String] = [] }

@MainActor
@Observable
final class Atelier {
    enum Etat: Equatable { case repos, enCours, remplacement }

    private(set) var etat: Etat = .repos
    private(set) var position = 0
    private(set) var total = 0
    private(set) var progression: Double = 0         // 0…1 pour tout le lot
    private(set) var enCours: String?
    private(set) var restant: TimeInterval?
    private(set) var prets: [Pret] = []
    private(set) var erreurs: [(nom: String, message: String)] = []
    @ObservationIgnored private var arretDemande = Verrou()
    @ObservationIgnored private var base: Base?

    /// À appeler quand la photothèque a été lue ou a changé : oublie ce qui n'est plus valable.
    func verifier(_ biblio: Bibliotheque) {
        if base == nil {
            base = biblio.base
            prets = (Stockage.deJson([Pret].self, biblio.base.meta("prets")) ?? []).filter { FileManager.default.fileExists(atPath: $0.fichier.path) }
            menage()
        }
        guard etat != .remplacement else { return }
        let avant = prets.count
        prets.removeAll { p in
            let ok = Self.valable(p, present: biblio.asset(p.id) != nil, decision: biblio.decisions[p.id], signature: biblio.fiches[p.id]?.signature)
            if !ok { effacer(p) }
            return !ok
        }
        if prets.count != avant { sauver() }
    }

    nonisolated static func valable(_ p: Pret, present: Bool, decision: Decision?, signature: String?) -> Bool {
        present && decision?.choix == .compresser && decision?.reglage ?? Reglage(qualite: 60, cote: 0) == p.reglage && (signature == nil || signature == p.signature)
    }

    /// Fichiers laissés par un arrêt brutal.
    private func menage() {
        let gardes = Set(prets.flatMap { [$0.fichier.lastPathComponent, $0.anime?.lastPathComponent].compactMap { $0 } })
        for f in (try? FileManager.default.contentsOfDirectory(at: Compresseur.dossier, includingPropertiesForKeys: nil)) ?? [] where !gardes.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func effacer(_ p: Pret) {
        try? FileManager.default.removeItem(at: p.fichier)
        if let a = p.anime { try? FileManager.default.removeItem(at: a) }
    }

    var gainPret: Int64 { prets.reduce(0) { $0 + $1.avant - $1.apres } }
    func pret(_ id: String) -> Pret? { prets.first { $0.id == id } }

    func lancer(_ biblio: Bibliotheque) {
        guard etat == .repos else { return }
        let ids = biblio.aCompresser.map(\.localIdentifier).filter { pret($0) == nil }
        guard !ids.isEmpty else { return }
        etat = .enCours
        erreurs = []
        total = ids.count
        position = 0
        progression = 0
        restant = nil
        arretDemande = Verrou()
        let arret = arretDemande
        // le Mac ne s'endort pas pendant le travail
        let activite = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Compressing photos and videos")
        Task {
            defer { ProcessInfo.processInfo.endActivity(activite) }
            let poids = ids.map { id in biblio.asset(id).map { Double(max(1, biblio.taille($0))) } ?? 1 }
            let somme = max(1, poids.reduce(0, +))
            var fait = 0.0
            let debut = Date()
            for (k, id) in ids.enumerated() {
                if arret.actif { break }
                position = k + 1
                let p = poids[k]
                defer { fait += p; progression = min(1, fait / somme) }
                guard let a = biblio.asset(id), let d = biblio.decisions[id], d.choix == .compresser else { continue }
                let r = d.reglage ?? Reglage(qualite: 60, cote: 0), avantCet = fait
                let nom = await Task.detached { Compresseur.nom(a) }.value
                enCours = nom
                let avance: @Sendable (Double) -> Void = { x in
                    Task { @MainActor in
                        self.progression = max(self.progression, min(1, (avantCet + p * x) / somme))
                        let duree = Date().timeIntervalSince(debut)
                        if self.progression > 0.02, duree > 5 { self.restant = duree / self.progression * (1 - self.progression) }
                    }
                }
                do {
                    if biblio.protegee(id) { throw ErreurCompression.message(String(localized: "Protected: never compressed.")) }
                    let pret = try await Self.preparer(a, r, nom: nom, avance: avance, arret: { arret.actif })
                    // le choix ou la photo ont pu changer pendant ce temps
                    if Self.valable(pret, present: biblio.asset(id) != nil, decision: biblio.decisions[id], signature: biblio.fiches[id]?.signature) {
                        prets.append(pret)
                        sauver()
                    } else { effacer(pret) }
                } catch is CancellationError {
                    break
                } catch {
                    erreurs.append((nom, error.localizedDescription))
                }
            }
            enCours = nil
            restant = nil
            etat = .repos
        }
    }

    func arreter() { arretDemande.actif = true }

    nonisolated static func octets(_ f: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: f.path)[.size]) as? Int64) ?? 0 }

    nonisolated static func placeLibre() -> Int64 {
        (try? Stockage.dossier.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// Télécharge, encode et contrôle un élément ; ne touche pas encore à Photos.
    nonisolated static func preparer(_ a: PHAsset, _ r: Reglage, nom: String,
                                     avance: @escaping @Sendable (Double) -> Void, arret: @escaping @Sendable () -> Bool) async throws -> Pret {
        let fiche = Fiche(a), uuid = String(a.localIdentifier.prefix(36))
        if a is ElementDemo {
            for k in 1...8 { try await Task.sleep(for: .milliseconds(80)); avance(Double(k) / 8); if arret() { throw CancellationError() } }
            let f = Compresseur.dossier.appendingPathComponent("\(uuid).demo")
            try Data("demo".utf8).write(to: f)
            return Pret(id: a.localIdentifier, fichier: f, anime: nil, nom: nom, video: a.mediaType == .video, avant: fiche.total, apres: Compresseur.estimer(a, r, fiche), signature: fiche.signature, reglage: r)
        }
        // de quoi télécharger l'original, écrire le résultat, et laisser 3 Go au Mac
        guard placeLibre() > 3_000_000_000 + 2 * fiche.total else { throw ErreurCompression.message(String(localized: "Not enough free space on this Mac.")) }
        if a.mediaSubtypes.contains(.videoCinematic) && !r.estIntact { throw ErreurCompression.message(String(localized: "Cinematic video: its focus could no longer be changed, so it was left untouched.")) }
        func pret(_ f: URL, _ anime: URL?, _ nom: String) throws -> Pret {
            let apres = octets(f) + (anime.map(octets) ?? 0)
            guard apres > 0, apres < fiche.total - fiche.total / 20 else {
                try? FileManager.default.removeItem(at: f)
                if let anime { try? FileManager.default.removeItem(at: anime) }
                throw ErreurCompression.message(String(localized: "Already small: it would barely shrink."))
            }
            avance(1)
            return Pret(id: a.localIdentifier, fichier: f, anime: anime, nom: nom, video: a.mediaType == .video, avant: fiche.total, apres: apres, signature: fiche.signature, reglage: r)
        }
        // RAW + JPEG : un seul des deux fichiers, recopié tel quel
        if let g = r.garde {
            let (f, nomGarde) = try await Compresseur.extraire(a, g) { avance($0 * 0.95) }
            return try pret(f, nil, nomGarde)
        }
        let s = try await Compresseur.telecharger(a) { avance($0 * 0.3) }
        defer { Compresseur.nettoyer(s) }
        if arret() { throw CancellationError() }
        let base = (nom as NSString).deletingPathExtension, ext = s.principal.pathExtension
        // image ou vidéo inchangée : on retire seulement ce qu'il y a autour (animation, original caché)
        if r.estIntact {
            let f = Compresseur.dossier.appendingPathComponent("\(uuid).\(ext)")
            try? FileManager.default.removeItem(at: f)
            try FileManager.default.copyItem(at: s.principal, to: f)
            let anime = r.sansLive == true ? nil : try copierAnime(s, uuid, avec: f)
            return try pret(f, anime, base + "." + ext.uppercased())
        }
        if a.mediaType == .video {
            let f = Compresseur.dossier.appendingPathComponent("\(uuid).mov")
            do {
                try await Compresseur.encoderVideo(s.principal, q: r.qualite, cote: r.cote, sortie: f, avance: { avance(0.3 + 0.7 * $0) }, arret: arret)
            } catch { try? FileManager.default.removeItem(at: f); throw error }
            return try pret(f, nil, base + ".MOV")
        }
        let f = Compresseur.dossier.appendingPathComponent("\(uuid).heic")
        do {
            _ = try await Task.detached(priority: .utility) { try Compresseur.encoderPhoto(s.principal, q: r.qualite, cote: r.cote, octets: s.octets, sortie: f) }.value
            try Compresseur.verifier(photo: f, original: s.principal, cote: r.cote)
            avance(0.9)
            let anime = r.sansLive == true ? nil : try copierAnime(s, uuid, avec: f)
            return try pret(f, anime, base + ".HEIC")
        } catch { try? FileManager.default.removeItem(at: f); throw error }
    }

    nonisolated private static func copierAnime(_ s: Compresseur.Sources, _ uuid: String, avec photo: URL) throws -> URL? {
        guard let v = s.anime else { return nil }
        guard let i = Compresseur.identifiantLive(s.principal), i == Compresseur.identifiantLive(photo) else {
            throw ErreurCompression.message(String(localized: "The Live Photo's motion couldn't be kept, so it was left untouched."))
        }
        let u = Compresseur.dossier.appendingPathComponent("\(uuid)-live.mov")
        try? FileManager.default.removeItem(at: u)
        try FileManager.default.copyItem(at: v, to: u)
        return u
    }

    /// Remplace dans Photos tout ce qui est prêt. nil si annulé.
    func remplacer(_ biblio: Bibliotheque) async throws -> Remplacement? {
        guard etat == .repos, !prets.isEmpty else { return nil }
        etat = .remplacement
        defer { etat = .repos }
        // dernière vérification, sur les fichiers tels qu'ils sont maintenant dans Photos
        let actuels = prets.compactMap { p in biblio.asset(p.id).map { (p, $0) } }
        let signatures = await Task.detached { actuels.map { Fiche($0.1).signature } }.value
        var liste: [Pret] = [], r = Remplacement()
        for ((p, _), s) in zip(actuels, signatures) {
            if Self.valable(p, present: true, decision: biblio.decisions[p.id], signature: s) { liste.append(p) }
            else { r.problemes.append(String(localized: "\(p.nom): changed in Photos since, so it wasn't replaced. Compress it again.")); effacer(p) }
        }
        let ids = Set(liste.map(\.id))
        prets.removeAll { !ids.contains($0.id) }
        sauver()
        guard !liste.isEmpty else { return r }
        guard let x = try await biblio.remplacer(liste) else { return nil }
        for p in liste { effacer(p) }
        prets = []
        sauver()
        return Remplacement(gagne: x.gagne, nombre: x.nombre, problemes: r.problemes + x.problemes)
    }

    private func sauver() { base?.poserMeta("prets", Stockage.json(prets)) }
}

extension Bibliotheque {
    /// Remplace les originaux par leur version préparée, en une seule opération (macOS demande confirmation), puis relit tout.
    func remplacer(_ prets: [Pret]) async throws -> Remplacement? {
        let originaux = prets.compactMap { asset($0.id) }
        guard originaux.count == prets.count else { throw ErreurCompression.message(String(localized: "Some originals are gone. Nothing was changed.")) }
        var neufs: [String: String] = [:], r = Remplacement()
        let favoris = Dictionary(originaux.map { ($0.localIdentifier, estFavori($0)) }, uniquingKeysWith: { a, _ in a })
        if Stockage.demo {
            r.nombre = prets.count
            for p in prets { r.gagne += p.avant - p.apres; decider(p.id, Decision(choix: .garder)) }
            return r
        }
        var albums: [String: (PHAssetCollection, [String])] = [:]
        for a in originaux {
            PHAssetCollection.fetchAssetCollectionsContaining(a, with: .album, options: nil).enumerateObjects { c, _, _ in
                if c.canPerform(.addContent) && c.assetCollectionSubtype != .albumCloudShared { albums[c.localIdentifier, default: (c, [])].1.append(a.localIdentifier) }
            }
        }
        let textes = await Task.detached { originaux.map { PhotosRecent.textes($0) } }.value
        do {
            try await PHPhotoLibrary.shared().performChanges {
                var places: [String: PHObjectPlaceholder] = [:]
                for (k, (p, a)) in zip(prets, originaux).enumerated() {
                    let q = PHAssetCreationRequest.forAsset(), o = PHAssetResourceCreationOptions()
                    o.originalFilename = p.nom
                    q.addResource(with: p.video ? .video : .photo, fileURL: p.fichier, options: o)
                    if let v = p.anime { q.addResource(with: .pairedVideo, fileURL: v, options: nil) }
                    q.creationDate = a.creationDate
                    q.location = a.location
                    q.isFavorite = favoris[a.localIdentifier] ?? a.isFavorite
                    if let t = textes[k] { PhotosRecent.poser(t, sur: q) }
                    if let ph = q.placeholderForCreatedAsset { places[a.localIdentifier] = ph; neufs[a.localIdentifier] = ph.localIdentifier }
                }
                for (_, (c, ids)) in albums { PHAssetCollectionChangeRequest(for: c)?.addAssets(ids.compactMap { places[$0] } as NSArray) }
                PHAssetChangeRequest.deleteAssets(originaux as NSArray)
            }
        } catch let e as NSError where e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue {
            return nil
        }

        // relecture : tout ce qui devait suivre a-t-il suivi ?
        var parId: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: Array(neufs.values), options: nil).enumerateObjects { a, _, _ in parId[a.localIdentifier] = a }
        let nouveaux = parId
        let relus = await Task.detached { nouveaux.mapValues { PhotosRecent.textes($0) } }.value
        for (k, (p, a)) in zip(prets, originaux).enumerated() {
            guard let nid = neufs[p.id], let n = parId[nid] else { r.problemes.append(String(localized: "\(p.nom): not found after replacing.")); continue }
            var s: [String] = []
            if let d1 = a.creationDate, abs(d1.timeIntervalSince(n.creationDate ?? .distantPast)) > 1 { s.append(String(localized: "date")) }
            if let l1 = a.location, l1.distance(from: n.location ?? .init(latitude: 0, longitude: 0)) > 5 { s.append(String(localized: "location")) }
            if (favoris[a.localIdentifier] ?? a.isFavorite) != n.isFavorite { s.append(String(localized: "favorite")) }
            let nb = albums.values.filter { $0.1.contains(p.id) }.count
            var nbNeuf = 0
            PHAssetCollection.fetchAssetCollectionsContaining(n, with: .album, options: nil).enumerateObjects { c, _, _ in if c.assetCollectionSubtype != .albumCloudShared { nbNeuf += 1 } }
            if nbNeuf < nb { s.append(String(localized: "albums")) }
            if p.anime != nil, !n.mediaSubtypes.contains(.photoLive) { s.append(String(localized: "Live Photo motion")) }
            if let t = textes[k], !t.vide, let u = relus[nid] ?? nil, t.description != u.description || !Set(t.keywords).isSubset(of: u.keywords) { s.append(String(localized: "caption or keywords")) }
            if !s.isEmpty { r.problemes.append(String(localized: "\(p.nom): check \(s.joined(separator: ", ")).")) }
            r.gagne += p.avant - p.apres
            r.nombre += 1
            noter([("INSERT INTO journal(date, action, id, nouveau, nom, avant, apres, note) VALUES(?, 'compresser', ?, ?, ?, ?, ?, ?)",
                    [.reel(Date().timeIntervalSince1970), .texte(p.id), .texte(nid), .texte(p.nom), .entier(p.avant), .entier(p.apres), Valeur(s.isEmpty ? nil : s.joined(separator: ", "))])])
            remplace(p.id, par: nid)
        }
        await relireMaintenant()
        return r
    }
}
