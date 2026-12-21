// L'analyse des photos, en tâche de fond et sur ce Mac : elle démarre seule, ne regarde que ce qui est nouveau ou modifié,
// s'arrête si le Mac est en économie d'énergie ou trop chaud, et garde tout dans la base.
// Elle prépare les photos semblables, les doublons et les suggestions. Rien n'est téléchargé d'iCloud.
import Photos
import SwiftUI

/// Ce que l'analyse a trouvé, prêt à afficher.
struct Trouvailles {
    var groupes: [Groupe] = []
    var groupeDe: [String: Int] = [:]
    var doublons: [Groupe] = []
    var doublonDe: [String: Int] = [:]
    var suggestions: [Raison: [String]] = [:]
    var probabilites: [String: Double] = [:]
}

@MainActor
@Observable
final class Analyse {
    private(set) var fait = 0
    private(set) var total = 0
    private(set) var enCours = false
    private(set) var comparaison = false
    private(set) var restant: TimeInterval?
    private(set) var enPause = false                    // économie d'énergie ou Mac trop chaud
    private(set) var t = Trouvailles()
    private(set) var apprend = false                    // le modèle a assez de choix
    @ObservationIgnored private(set) var mesures: [String: Mesures] = [:]
    @ObservationIgnored private var vecteurs: [String: [Float]] = [:]
    @ObservationIgnored private var petites: Set<String> = []
    @ObservationIgnored private var signatures: [String: String] = [:]
    @ObservationIgnored private var illisibles: Set<String> = []
    @ObservationIgnored private var tache: Task<Void, Never>?
    @ObservationIgnored private var lu = false
    @ObservationIgnored private var derniere = -1       // version de la photothèque déjà traitée

    var pret: Bool { lu && !comparaison }
    var nbSemblables: Int { t.groupes.count }

    /// À cocher d'avance ? Une lettre, une diapo ou une photo floue peut compter : seulement si le modèle pense aussi qu'on la jetterait.
    func cocher(_ id: String, _ r: Raison) -> Bool { ![.manuscrit, .diapo, .floue].contains(r) || (t.probabilites[id] ?? 1) > Predicteur.seuil }

    func note(_ id: String) -> Double? { mesures[id]?.note }
    func visages(_ id: String) -> [Visage] { mesures[id]?.v ?? [] }

    /// À appeler quand la photothèque a été lue ou a changé, et au démarrage.
    func suivre(_ biblio: Bibliotheque, auto: Bool) {
        guard biblio.charge, biblio.mesure == nil, tache == nil, derniere != biblio.version else { return }
        derniere = biblio.version
        tache = Task {
            defer { tache = nil }
            if !lu { await relire(biblio.base, Set(biblio.tous)) }
            let aFaire = manquants(biblio)
            if t.groupes.isEmpty && t.suggestions.isEmpty && !mesures.isEmpty && aFaire.count > 50 { await trouver(biblio) }   // montrer tout de suite ce que l'on sait déjà
            if auto && !aFaire.isEmpty { await analyser(aFaire, biblio) }
            if !Task.isCancelled { await trouver(biblio) }
        }
    }

    /// Relancer même sans changement (bouton, ou réglage qui vient de changer).
    func relancer(_ biblio: Bibliotheque) { derniere = -1; suivre(biblio, auto: true) }
    func arreter() { tache?.cancel() }

    func nouveaux(_ biblio: Bibliotheque) -> Int { lu ? manquants(biblio).count : 0 }

    private func manquants(_ b: Bibliotheque) -> [PHAsset] {
        b.tous.compactMap { id in
            guard !illisibles.contains(id), let a = b.asset(id) else { return nil }
            guard let m = mesures[id] else { return a }
            if m.manuscritDouteux && a.mediaType == .image { return a }                       // quelques photos à relire, pour trancher
            let s = b.fiches[id]?.signature ?? ""
            if let connue = signatures[id] { return connue == s || s.isEmpty ? nil : a }     // retouchée depuis : à refaire
            signatures[id] = s
            return nil
        }
    }

    private func relire(_ base: Base, _ presents: Set<String>) async {
        typealias L = (String, Mesures, [Float]?, Int, String?)
        let l: [L] = await Task.detached(priority: .userInitiated) {
            var r: [L] = []
            let dec = JSONDecoder()
            try? base.lire("SELECT id, mesures, vecteur, cote, signature FROM analyse WHERE version = \(Mesures.version)") { x in
                guard let id = x.texte(0), presents.contains(id), let j = x.texte(1), let m = try? dec.decode(Mesures.self, from: Data(j.utf8)) else { return }
                r.append((id, m, x.blob(2).map(Self.flottants), Int(x.entier(3)), x.texte(4)))
            }
            return r
        }.value
        for (id, m, v, c, s) in l {
            mesures[id] = m
            vecteurs[id] = v
            if c < 900 { petites.insert(id) }
            signatures[id] = s
        }
        lu = true
    }

    nonisolated static func flottants(_ d: Data) -> [Float] { d.withUnsafeBytes { p in (0..<d.count / 4).map { p.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } } }
    nonisolated static func donnees(_ v: [Float]) -> Data { v.withUnsafeBytes { Data($0) } }

    nonisolated static var doitAttendre: Bool {
        let p = ProcessInfo.processInfo
        return p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
    }

    private func analyser(_ l: [PHAsset], _ biblio: Bibliotheque) async {
        enCours = true; fait = 0; total = l.count; restant = nil
        defer { enCours = false; enPause = false; restant = nil }
        let debut = Date()
        let ouvriers = 1        // le moteur Vision utilise déjà plusieurs cœurs : une photo à la fois suffit, et le Mac reste libre
        var k = 0
        while k < l.count && !Task.isCancelled {
            while Self.doitAttendre && !Task.isCancelled { enPause = true; try? await Task.sleep(for: .seconds(20)) }
            enPause = false
            let paquet = Array(l[k..<min(k + 12, l.count)])
            k += paquet.count
            let res = await withTaskGroup(of: [(String, Mesures, [Float], Int)].self) { g in
                for o in 0..<ouvriers {
                    let part = stride(from: o, to: paquet.count, by: ouvriers).map { paquet[$0] }
                    g.addTask(priority: .utility) {
                        await Task.detached(priority: .background) {
                            part.compactMap { a in
                                autoreleasepool {
                                    guard let im = Images.locale(a, cote: Regard.cote), let (m, v) = Regard.analyser(im, texte: a.mediaType == .image) else { return nil }
                                    return (a.localIdentifier, m, v, max(im.width, im.height))
                                }
                            }
                        }.value
                    }
                }
                return await g.reduce(into: []) { $0 += $1 }
            }
            let vus = Set(res.map(\.0))
            for a in paquet where !vus.contains(a.localIdentifier) { illisibles.insert(a.localIdentifier) }    // on ne s'acharne pas avant le prochain lancement
            biblio.noter(res.map { id, m, v, c in
                mesures[id] = m; vecteurs[id] = v
                let s = biblio.fiches[id]?.signature ?? ""
                signatures[id] = s
                if c < 900 && max(biblio.asset(id)?.pixelWidth ?? 0, biblio.asset(id)?.pixelHeight ?? 0) >= 900 { petites.insert(id) } else { petites.remove(id) }
                return ("INSERT OR REPLACE INTO analyse VALUES(?, ?, ?, ?, ?, ?)",
                        [.texte(id), .texte(s), .entier(Int64(Mesures.version)), .entier(Int64(c)), .texte(Stockage.json(m) ?? "{}"), .blob(Self.donnees(v))])
            })
            fait = k
            let d = Date().timeIntervalSince(debut)
            if d > 5 { restant = d / Double(k) * Double(l.count - k) }
        }
    }

    // MARK: - Semblables, doublons, suggestions

    private func trouver(_ biblio: Bibliotheque) async {
        comparaison = true
        defer { comparaison = false }
        var points: [Point] = [], videos: [Point] = [], durees: [Double] = [], infos: [Suggestions.Info] = []
        for id in biblio.tous.reversed() {
            guard let a = biblio.asset(id), let m = mesures[id], let v = vecteurs[id] else { continue }
            let fav = biblio.estFavori(a), garde = biblio.choix(id) == .garder, protege = biblio.l.sansSuggestion.contains(id)
            let p = Point(id: id, date: a.creationDate?.timeIntervalSince1970 ?? 0, v: v, note: m.note, visages: m.v.count, pixels: a.pixelWidth * a.pixelHeight,
                          octets: biblio.taille(a), prefere: fav || garde || protege, petite: petites.contains(id), forme: Double(a.pixelWidth) / Double(max(1, a.pixelHeight)))
            if a.mediaType == .image { points.append(p) } else { videos.append(p); durees.append(a.duration) }
            infos.append(.init(id: id, m: m, v: v, video: a.mediaType == .video, duree: a.duration, date: a.creationDate ?? .distantPast,
                               capture: a.mediaSubtypes.contains(a.mediaType == .video ? .videoScreenRecording : .photoScreenshot), protege: fav || protege, garde: garde || fav))
        }
        let base = biblio.base
        // les paires à prouver : on garde le résultat, une paire n'est comparée qu'une fois
        var connues: [String: (Double, Double)] = [:]
        try? base.lire("SELECT a, b, score, pire FROM paire") { connues[($0.texte(0) ?? "") + "|" + ($0.texte(1) ?? "")] = ($0.reel(2), $0.reel(3)) }
        let (groupes, candidates) = await Task.detached(priority: .utility) { [points, videos, durees] in
            var c = Regroupement.pairesProches(points).filter { abs(points[$0].forme / points[$1].forme - 1) < 0.02 }.map { (points[$0].id, points[$1].id) }
            for (i, j) in Regroupement.pairesProches(videos) where abs(durees[i] - durees[j]) < 0.1 { c.append((videos[i].id, videos[j].id)) }
            return (Regroupement.semblables(points), c)
        }.value
        var sures: [(String, String)] = [], aProuver: [(PHAsset, PHAsset)] = []
        for (x, y) in candidates {
            let (a, b) = x < y ? (x, y) : (y, x)
            if let r = connues[a + "|" + b] { if Preuve.sure((r.0, r.1)) { sures.append((a, b)) } }
            else if let pa = biblio.asset(a), let pb = biblio.asset(b) { aProuver.append((pa, pb)) }
        }
        // on montre tout de suite ce que l'on sait ; les doublons à prouver s'ajoutent ensuite
        await assembler(points, videos, infos, groupes, sures, biblio)
        guard !aProuver.isEmpty else { return }
        comparaison = false
        let avant = sures.count
        for k in stride(from: 0, to: aProuver.count, by: 2) where !Task.isCancelled {
            let paquet = Array(aProuver[k..<min(k + 2, aProuver.count)])
            let r = await withTaskGroup(of: (String, String, Double, Double).self) { g in
                for (a, b) in paquet {
                    g.addTask(priority: .utility) {
                        autoreleasepool {
                            guard let x = Images.locale(a, cote: 1024), let y = Images.locale(b, cote: 1024) else { return (a.localIdentifier, b.localIdentifier, 0, 0) }
                            let s = Preuve.comparer(x, y)
                            return (a.localIdentifier, b.localIdentifier, s.score, s.pire)
                        }
                    }
                }
                return await g.reduce(into: []) { $0.append($1) }
            }
            sures += r.filter { Preuve.sure(($0.2, $0.3)) }.map { ($0.0, $0.1) }
            biblio.noter(r.map { ("INSERT OR REPLACE INTO paire(a, b, score, pire) VALUES(?, ?, ?, ?)", [.texte($0.0), .texte($0.1), .reel($0.2), .reel($0.3)]) })
        }

        if sures.count > avant { await assembler(points, videos, infos, groupes, sures, biblio) }
    }

    private func assembler(_ points: [Point], _ videos: [Point], _ infos: [Suggestions.Info], _ groupes: [Groupe], _ sures: [(String, String)], _ biblio: Bibliotheque) async {
        let base = biblio.base
        // doublons : reste la favorite, puis la plus grande, puis celle qui a un RAW, puis la plus lourde
        var trouve = Trouvailles()
        let parId = Dictionary((points + videos).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for g in Regroupement.reunir(sures) {
            let l = g.compactMap { parId[$0] }
            guard l.count > 1 else { continue }
            let grand = Double(l.map(\.pixels).max()!)
            func cle(_ p: Point) -> (Int, Int, Int, Int64) { (p.prefere ? 1 : 0, Double(p.pixels) >= 0.9 * grand ? 1 : 0, (biblio.fiches[p.id]?.raw ?? 0) > 0 ? 1 : 0, p.octets) }
            let m = l.max { cle($0) < cle($1) }!
            for p in l { trouve.doublonDe[p.id] = trouve.doublons.count }
            trouve.doublons.append(Groupe(ids: l.sorted { $0.date < $1.date }.map(\.id), meilleure: m.id, proches: Set(l.map(\.id)).subtracting([m.id])))
        }
        // un double n'a pas à être aussi dans un groupe de semblables : seul l'exemplaire qui reste y figure
        let enTrop = Set(trouve.doublons.flatMap(\.proches))
        let place = Dictionary(uniqueKeysWithValues: points.indices.map { (points[$0].id, $0) })
        for g in groupes {
            let ids = g.ids.filter { !enTrop.contains($0) }
            guard ids.count > 1 else { continue }
            let indices = ids.compactMap { place[$0] }
            for id in ids { trouve.groupeDe[id] = trouve.groupes.count }
            trouve.groupes.append(g.ids.count == ids.count ? g : Regroupement.groupe(indices, points))
        }
        let exclus = Set(trouve.groupeDe.keys).union(trouve.doublonDe.keys)
        let (sugg, probas, appris) = await Task.detached(priority: .utility) { [infos] in Suggestions.calculer(infos, exclus: exclus, base: base) }.value
        trouve.suggestions = sugg
        trouve.probabilites = probas
        apprend = appris
        t = trouve
    }
}

/// Les photos que l'on n'a sans doute pas besoin de garder, rangées par raison.
enum Suggestions {
    struct Info: Sendable {
        var id: String, m: Mesures, v: [Float], video: Bool, duree: Double, date: Date
        var capture: Bool, protege: Bool, garde: Bool
    }

    static func calculer(_ l: [Info], exclus: Set<String>, base: Base, maintenant: Date = Date()) -> ([Raison: [String]], [String: Double], Bool) {
        var ex: [(Mesures, [Float], Bool)] = [], vus: Set<String> = []
        for i in l where !i.video && i.garde { ex.append((i.m, i.v, false)); vus.insert(i.id) }
        let dec = JSONDecoder()
        try? base.lire("SELECT id, jetee, mesures, vecteur FROM exemple") { r in
            guard let id = r.texte(0), !vus.contains(id), let m = try? dec.decode(Mesures.self, from: Data((r.texte(2) ?? "").utf8)), let v = r.blob(3) else { return }
            ex.append((m, Analyse.flottants(v), r.entier(1) == 1))
        }
        let modele = Predicteur(ex)
        var s: [Raison: [(String, Double)]] = [:], p: [String: Double] = [:]
        for i in l where !i.protege && !i.garde {
            if i.video {
                if exclus.contains(i.id) { continue }
                if i.capture { s[.ecran, default: []].append((i.id, i.date.timeIntervalSince1970)) }
                else if i.duree < 2.5 { s[.courte, default: []].append((i.id, i.date.timeIntervalSince1970)) }
                else if (i.m.l ?? 0.5) < 0.05 { s[.floue, default: []].append((i.id, 0)) }
                continue
            }
            let q = modele?.probabilite(i.m, i.v) ?? regle(i.m)
            p[i.id] = q
            guard !exclus.contains(i.id) else { continue }
            let recente = maintenant.timeIntervalSince(i.date) < 30 * 86400
            if i.capture { if !recente && i.m.b == 0 { s[.capture, default: []].append((i.id, q)) } }
            else if let r = Predicteur.nature(i.m) {
                if r != .floue && (recente || i.m.b > 0) { continue }
                s[r, default: []].append((i.id, q))
            } else if q > Predicteur.seuil {
                let r = Predicteur.raison(i.m)
                if r == .papier && (recente || i.m.b > 0) { continue }       // un billet ou un papier récent peut encore servir
                s[r, default: []].append((i.id, q))
            }
        }
        return (s.mapValues { $0.sorted { $0.1 > $1.1 }.map(\.0) }, p, modele != nil)
    }

    /// Sans modèle (pas encore assez de choix) : seulement les cas nets.
    static func regle(_ m: Mesures) -> Double {
        let gens = !m.v.isEmpty || m.sujet("people") > 0.3, net = m.n ?? 0, lum = m.l ?? 0.5
        if gens { return net < 12 && (m.v.map(\.q).max() ?? 0) < 0.3 ? 0.7 : 0.2 }
        if m.texte || net < 11 || lum < 0.06 || lum > 0.94 || (m.c ?? 1) < 0.045 { return 0.8 }
        return m.u ? 0.65 : 0.2
    }
}
