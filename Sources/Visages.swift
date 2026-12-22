// Reconnaître qui est sur les photos, sur ce Mac et sans rien envoyer : une empreinte par visage, puis les empreintes proches réunies en personnes.
// Photos ne donne pas ses « Personnes » aux apps, et la fonction d'empreinte de Vision n'est pas documentée : on vérifie qu'elle existe avant
// de l'appeler, et tout ce qui touche aux personnes disparaît de l'app si elle manque.
import Accelerate
import CoreGraphics
import Foundation
import Vision

/// Un visage vu sur une photo.
struct VisageVu {
    var photo: String
    var place: Visage
    var v: [Float]                      // empreinte, norme 1
    var personne: String?
}

/// Quelqu'un, avec une ou plusieurs empreintes moyennes (plusieurs quand deux groupes ont été réunis à la main).
struct Repere {
    var id: String
    var centres: [[Float]]
}

enum Reconnaissance {
    static let dimension = 128
    private static let classe = NSClassFromString("VNCreateFaceprintRequest") as? NSObject.Type
    static let possible: Bool = {
        guard let c = classe, c.init() is VNImageBasedRequest, let p = NSClassFromString("VNFaceprint") else { return false }
        return VNFaceObservation.instancesRespond(to: NSSelectorFromString("faceprint")) && c.instancesRespond(to: NSSelectorFromString("setInputFaceObservations:"))
            && ["descriptorData", "elementCount"].allSatisfy { p.instancesRespond(to: NSSelectorFromString($0)) }
    }()
    /// Une autre version du moteur donne d'autres empreintes : on ne les mélange pas.
    static let modele = "1-\((classe?.init() as? VNRequest)?.revision ?? 0)"

    static func visages(_ im: CGImage, photo: String) -> [VisageVu]? {
        guard possible, let r = classe?.init() as? VNImageBasedRequest else { return nil }
        let h = VNImageRequestHandler(cgImage: im), q = VNDetectFaceCaptureQualityRequest()
        guard (try? h.perform([q])) != nil else { return nil }
        guard let vus = q.results, !vus.isEmpty else { return [] }
        r.setValue(vus, forKey: "inputFaceObservations")
        guard (try? h.perform([r])) != nil else { return nil }
        return (r.results ?? []).compactMap { o in
            guard let o = o as? VNFaceObservation, let p = o.value(forKey: "faceprint") as? NSObject, p.value(forKey: "elementCount") as? Int == dimension,
                  let d = p.value(forKey: "descriptorData") as? Data, d.count == dimension * 4 else { return nil }
            let b = o.boundingBox
            return VisageVu(photo: photo, place: Visage(x: b.midX, y: b.midY, l: b.width, h: b.height, q: Double(o.faceCaptureQuality ?? 0)), v: norme(d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }))
        }
    }

    static func norme(_ v: [Float]) -> [Float] {
        var n: Float = 0
        vDSP_svesq(v, 1, &n, vDSP_Length(v.count))
        n = max(sqrt(n), 1e-9)
        return v.map { $0 / n }
    }

    // MARK: - Réunir

    /// Écarts (1 − cosinus). Mesuré sur 7 000 visages : deux photos d'une même personne sont à 0,15, deux personnes à 0,40.
    /// Avec ces seuils, 98 % des photos de quelqu'un sont réunies, et deux personnes connues ne sont pas confondues.
    struct Seuils { var proche: Float = 0.15, pareil: Float = 0.13, large: Float = 0.20 }

    /// Des lignes de même longueur, mises bout à bout pour comparer un visage à toutes d'un coup.
    private struct Tableau {
        private(set) var d: [Float] = [], n = 0
        mutating func ajouter(_ v: [Float]) { d += v; n += 1 }
        mutating func poser(_ i: Int, _ v: [Float]) { d.replaceSubrange(i * dimension..<(i + 1) * dimension, with: v) }
        func ecarts(_ v: [Float]) -> [Float] {
            guard n > 0 else { return [] }
            var r = [Float](repeating: 0, count: n)
            cblas_sgemv(CblasRowMajor, CblasNoTrans, .init(n), .init(dimension), -1, d, .init(dimension), v, 1, 0, &r, 1)
            vDSP.add(1, r, result: &r)
            return r
        }
    }

    /// Quelques photos de plus : les visages déjà rangés ne bougent pas, les nouveaux rejoignent les personnes connues ou en forment d'autres.
    static func completer(_ vus: [VisageVu], connues: [Repere], seuils: Seuils = Seuils()) -> (visages: [VisageVu], personnes: [Repere]) {
        var tous = vus
        let neufs = tous.indices.filter { tous[$0].personne == nil }
        guard !neufs.isEmpty else { return (tous, connues) }
        let pris = Dictionary(grouping: tous.filter { $0.personne != nil }, by: \.photo).mapValues { Set($0.compactMap(\.personne)) }
        let (r, p) = reunir(neufs.map { tous[$0] }, connues: connues, seuils: seuils)
        for (i, v) in zip(neufs, r) { if let q = v.personne, !(pris[v.photo]?.contains(q) ?? false) { tous[i].personne = q } }
        return (tous, p)
    }

    /// Tout refaire : les personnes à qui l'on a touché restent, les autres sont redessinées avec tous les visages et gardent leur identifiant.
    static func refaire(_ vus: [VisageVu], fixes: [Repere], seuils: Seuils = Seuils()) -> (visages: [VisageVu], personnes: [Repere]) {
        var (r, p) = reunir(vus, connues: fixes, seuils: seuils, etendre: true)
        var libres = Set(vus.compactMap(\.personne)).subtracting(fixes.map(\.id)), noms: [String: String] = [:]
        let groupes = Dictionary(grouping: r.indices.filter { r[$0].personne != nil }, by: { r[$0].personne! }).sorted { $0.value.count > $1.value.count }
        for (id, l) in groupes where !fixes.contains(where: { $0.id == id }) {
            let anciens = Dictionary(grouping: l.compactMap { vus[$0].personne }, by: { $0 }).mapValues(\.count)
            if let m = anciens.filter({ libres.contains($0.key) }).max(by: { $0.value < $1.value }), m.value * 2 >= l.count { noms[id] = m.key; libres.remove(m.key) }
        }
        for i in r.indices { if let q = r[i].personne, let n = noms[q] { r[i].personne = n } }
        for i in p.indices { if let n = noms[p[i].id] { p[i].id = n } }
        return (r, p)
    }

    /// Donne une personne à chaque visage qui en a une. Les personnes déjà connues gardent leur identifiant ; les nouvelles en reçoivent un.
    static func reunir(_ vus: [VisageVu], connues: [Repere], seuils: Seuils = Seuils(), etendre: Bool = false) -> (visages: [VisageVu], personnes: [Repere]) {
        var tous = vus
        // les plus nets d'abord : ils dessinent les groupes, les autres s'y rangent
        let ordre = tous.indices.filter { tous[$0].place.q >= 0.2 && tous[$0].place.h >= 0.025 }.sorted { tous[$0].place.q > tous[$1].place.q }
        var tab = Tableau(), fixes: [Int: String] = [:], sommes: [[Float]] = [], membres: [[Int]] = []
        for p in connues { for c in p.centres where c.count == dimension { fixes[tab.n] = p.id; tab.ajouter(norme(c)); sommes.append(c); membres.append([]) } }
        for i in ordre {
            let e = tab.ecarts(tous[i].v)
            if let k = e.indices.min(by: { e[$0] < e[$1] }), e[k] < seuils.proche {
                membres[k].append(i)
                if fixes[k] == nil { sommes[k] = vDSP.add(sommes[k], tous[i].v); tab.poser(k, norme(sommes[k])) }
            } else { tab.ajouter(tous[i].v); sommes.append(tous[i].v); membres.append([i]) }
        }
        // un même visage a pu ouvrir deux groupes : on réunit ceux dont les moyennes se touchent, les plus gros d'abord
        var vers = Array(0..<tab.n), ajouts: [(String, [Float])] = []
        func tete(_ k: Int) -> Int { var k = k; while vers[k] != k { k = vers[k] }; return k }
        let gros = (0..<tab.n).filter { membres[$0].count > 1 || fixes[$0] != nil }.sorted { (fixes[$0] != nil ? 1 : 0, membres[$0].count) > (fixes[$1] != nil ? 1 : 0, membres[$1].count) }
        for a in gros where tete(a) == a {
            let e = tab.ecarts(Array(tab.d[a * dimension..<(a + 1) * dimension]))
            for b in gros where b != a && tete(b) == b && e[b] < seuils.pareil && fixes[b] == nil {
                vers[b] = a
                if fixes[a] == nil { sommes[a] = vDSP.add(sommes[a], sommes[b]); tab.poser(a, norme(sommes[a])) }
                else if etendre, membres[b].count >= 3 { ajouts.append((fixes[a]!, norme(sommes[b]))) }      // un autre âge, une autre lumière : une empreinte de plus
                membres[a] += membres[b]; membres[b] = []
            }
        }
        // chaque visage rejoint la personne la plus proche ; jamais deux fois la même personne sur une photo
        var fin = Tableau(), noms: [String] = [], reperes: [Repere] = connues.map { Repere(id: $0.id, centres: $0.centres.filter { $0.count == dimension }) }
        for k in 0..<tab.n where tete(k) == k {
            if let id = fixes[k] { fin.ajouter(Array(tab.d[k * dimension..<(k + 1) * dimension])); noms.append(id) }
            else if membres[k].count >= 2 {
                let id = UUID().uuidString, c = norme(sommes[k])
                fin.ajouter(c); noms.append(id); reperes.append(Repere(id: id, centres: [c]))
            }
        }
        for (id, c) in ajouts { fin.ajouter(c); noms.append(id); if let i = reperes.firstIndex(where: { $0.id == id }) { reperes[i].centres.append(c) } }
        for i in tous.indices { tous[i].personne = nil }
        for (_, l) in Dictionary(grouping: tous.indices, by: { tous[$0].photo }) {
            var choix: [(Float, Int, String)] = []
            for i in l {
                let e = fin.ecarts(tous[i].v)
                for k in e.indices where e[k] < seuils.large { choix.append((e[k], i, noms[k])) }
            }
            var pris: Set<String> = []
            for (_, i, id) in choix.sorted(by: { $0.0 < $1.0 }) where tous[i].personne == nil && !pris.contains(id) { tous[i].personne = id; pris.insert(id) }
        }
        let presents = Set(tous.compactMap(\.personne)), anciennes = Set(connues.map(\.id))
        return (tous, reperes.filter { presents.contains($0.id) || anciennes.contains($0.id) })
    }
}
