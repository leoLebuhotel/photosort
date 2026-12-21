// Les calculs sur les empreintes, sans interface ni accès à Photos : on peut donc les vérifier (dossier tests).
//  - semblables : prises en 10 minutes au plus, et qui ressemblent en moyenne à TOUT le groupe (pas seulement à la voisine) ;
//  - doublons : la même image, prouvée en superposant les deux ;
//  - la meilleure : visages nets, regard, netteté, note esthétique.
import Accelerate
import CoreGraphics
import Foundation
import Vision

struct Visage: Codable, Hashable {
    var x: Double, y: Double, l: Double, h: Double    // centre et taille, de 0 à 1, origine en bas à gauche
    var q: Double                                     // qualité de la prise (moteur Vision)
}

/// Ce que l'on sait d'une photo.
struct Mesures: Codable {
    static let version = 3
    var n: Double?                      // netteté
    var l: Double?                      // lumière, 0…1
    var c: Double?                      // contraste
    var e: Double?                      // note esthétique, -1…1 (macOS 15)
    var u = false                       // photo pratique, sans intérêt esthétique (macOS 15)
    var t = 0                           // nombre de lettres lues
    var b = 0                           // codes-barres
    var f: Double?                      // confiance de lecture du texte, 0…1 : haute sur l'imprimé, basse sur l'écriture à la main
    var v: [Visage] = []
    var s: [String: Double] = [:]       // sujets reconnus

    /// Note pour choisir la meilleure d'un groupe.
    var note: Double {
        let q = v.filter { $0.h >= 0.03 }.map(\.q)
        return (e ?? 0) + 0.003 * min(n ?? 0, 50) + (q.isEmpty ? 0 : q.min()! + 0.5 * q.reduce(0, +) / Double(q.count))
    }

    func sujet(_ l: String...) -> Double { l.map { s[$0] ?? 0 }.max() ?? 0 }
    /// Écriture à la main : reconnue nettement, ou un peu et avec un texte difficile à lire.
    var manuscrit: Bool { let m = sujet("handwriting"); return m > 0.3 || (m > 0.15 && t > 0 && (f ?? 1) < 0.75) }
    /// Le cas douteux où la confiance de lecture manque (analyse d'avant cette mesure).
    var manuscritDouteux: Bool { let m = sujet("handwriting"); return m > 0.15 && m <= 0.3 && t > 0 && f == nil }
    /// Une diapo, un tableau ou un écran pris en photo, avec du texte dessus.
    var diapo: Bool { t > 20 && sujet("whiteboard", "chalkboard", "flipchart", "computer_monitor", "television", "conference", "classroom", "auditorium", "chart", "diagram") > 0.3 }
    /// Floue sans discussion. Un ciel ou un mur uni peut l'être aussi : on montre, on ne coche pas d'office.
    var tresFloue: Bool { (n ?? 100) < 8 }

    var texte: Bool { sujet("document", "printed_page", "screenshot", "chart", "receipt", "handwriting") > 0.5 || t > 200 }
}

/// Un élément prêt à être comparé.
struct Point {
    var id: String
    var date: Double                    // secondes
    var v: [Float]                      // empreinte, norme 1
    var note = 0.0
    var visages = 0
    var pixels = 0
    var octets: Int64 = 0
    var prefere = false                 // favorite, protégée ou déjà gardée
    var petite = false                  // empreinte tirée d'une trop petite image : comparable seulement à ses pareilles
    var forme = 1.0                     // largeur / hauteur
}

struct Groupe: Identifiable, Hashable {
    var ids: [String]                   // dans l'ordre des prises
    var meilleure: String
    var proches: Set<String>            // assez proches de la meilleure pour être proposées à la suppression
    var id: String { ids[0] }
}

enum Regroupement {
    static let dimension = 768
    static let ecart: Float = 0.58, serre: Float = 0.48     // 0 = identique, 1 environ = deux photos au hasard
    static let minutes = 10.0
    static let maximum = 12

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        var d: Float = 0
        vDSP_distancesq(a, 1, b, 1, &d, vDSP_Length(min(a.count, b.count)))
        return sqrt(d)
    }

    /// `p` : du plus ancien au plus récent. Chaque photo rejoint le groupe auquel elle ressemble le plus en moyenne.
    static func semblables(_ p: [Point]) -> [Groupe] {
        var tous: [[Int]] = [], ouverts: [Int] = []
        for i in p.indices {
            ouverts.removeAll { p[i].date - p[tous[$0][0]].date > minutes * 60 }
            var mieux: (Float, Int)?
            for g in ouverts where p[tous[g][0]].petite == p[i].petite {
                let d = tous[g].reduce(Float(0)) { $0 + distance(p[$1].v, p[i].v) } / Float(tous[g].count)
                let x = d + (p[i].date - p[tous[g].last!].date <= 300 ? 0 : ecart - serre)
                if x < mieux?.0 ?? ecart { mieux = (x, g) }
            }
            if let m = mieux { tous[m.1].append(i) } else { tous.append([i]); ouverts.append(tous.count - 1) }
        }
        return tous.flatMap { scinder($0, p) }.filter { $0.count > 1 }.map { groupe($0, p) }
    }

    /// Un groupe trop grand décourage : on le coupe en deux autour de ses deux photos les plus différentes, jusqu'à 12 au plus.
    static func scinder(_ g: [Int], _ p: [Point]) -> [[Int]] {
        guard g.count > maximum else { return [g] }
        var pire: (Float, Int, Int) = (-1, g[0], g[1])
        for (k, a) in g.enumerated() { for b in g[(k + 1)...] {
            let d = distance(p[a].v, p[b].v)
            if d > pire.0 { pire = (d, a, b) }
        } }
        var x: [Int] = [], y: [Int] = []
        for i in g { if distance(p[i].v, p[pire.1].v) <= distance(p[i].v, p[pire.2].v) { x.append(i) } else { y.append(i) } }
        // presque toutes pareilles : on coupe dans l'ordre des prises, pour ne laisser personne seul
        if min(x.count, y.count) < 3 { x = Array(g.prefix(g.count / 2)); y = Array(g.dropFirst(g.count / 2)) }
        return scinder(x, p) + scinder(y, p)
    }

    static func groupe(_ g: [Int], _ p: [Point]) -> Groupe {
        let m = meilleure(g, p)
        return Groupe(ids: g.map { p[$0].id }, meilleure: p[m].id, proches: Set(g.filter { $0 != m && distance(p[$0].v, p[m].v) < ecart }.map { p[$0].id }))
    }

    /// Favorite ou déjà gardée d'abord ; puis jamais une photo où il manque quelqu'un ; puis la note.
    static func meilleure(_ g: [Int], _ p: [Point]) -> Int {
        let gens = Double(g.map { p[$0].visages }.max() ?? 0)
        func cle(_ i: Int) -> (Int, Int, Double, Int, Int64) {
            (p[i].prefere ? 1 : 0, Double(p[i].visages) >= 0.7 * gens ? 1 : 0, p[i].note, p[i].pixels, p[i].octets)
        }
        return g.max { cle($0) < cle($1) }!
    }

    /// Toutes les paires presque identiques, à n'importe quelle date (calcul matriciel, par blocs).
    static func pairesProches(_ p: [Point], sous seuil: Float = 0.35) -> [(Int, Int)] {
        let n = p.count, d = dimension, b = 1024
        guard n > 1 else { return [] }
        var m = [Float](repeating: 0, count: n * d)
        for (i, x) in p.enumerated() where x.v.count == d { m.replaceSubrange(i * d..<(i + 1) * d, with: x.v) }
        let mini = 1 - seuil * seuil / 2
        var r: [(Int, Int)] = [], c = [Float](repeating: 0, count: b * b)
        m.withUnsafeBufferPointer { q in
            for i0 in stride(from: 0, to: n, by: b) {
                let ni = min(b, n - i0)
                for j0 in stride(from: i0, to: n, by: b) {
                    let nj = min(b, n - j0)
                    c.withUnsafeMutableBufferPointer { cp in
                        vDSP_mmulTranspose(q.baseAddress! + i0 * d, ni, q.baseAddress! + j0 * d, nj, d, cp.baseAddress!)
                        for i in 0..<ni { for j in 0..<nj where cp[i * nj + j] > mini && j0 + j > i0 + i && p[i0 + i].petite == p[j0 + j].petite { r.append((i0 + i, j0 + j)) } }
                    }
                }
            }
        }
        return r
    }

    /// c = a × bᵀ
    private static func vDSP_mmulTranspose(_ a: UnsafePointer<Float>, _ ni: Int, _ b: UnsafePointer<Float>, _ nj: Int, _ d: Int, _ c: UnsafeMutablePointer<Float>) {
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, .init(ni), .init(nj), .init(d), 1, a, .init(d), b, .init(d), 0, c, .init(nj))
    }

    /// Réunit des paires en groupes.
    static func reunir(_ paires: [(String, String)]) -> [[String]] {
        var parent: [String: String] = [:]
        func racine(_ x: String) -> String { var x = x; while let y = parent[x], y != x { x = y }; return x }
        for (a, b) in paires {
            for x in [a, b] where parent[x] == nil { parent[x] = x }
            let ra = racine(a), rb = racine(b)
            if ra != rb { parent[ra] = rb }
        }
        return Dictionary(grouping: parent.keys.sorted(), by: racine).values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    }
}

/// Image en gris, pour les mesures.
struct Gris {
    var l: Int, h: Int
    var p: [Float]                      // 0…255

    init(l: Int, h: Int, p: [Float]) { self.l = l; self.h = h; self.p = p }

    /// `cote` : côté le plus long ; ou une taille exacte.
    init?(_ im: CGImage, cote: Int? = nil, taille: (Int, Int)? = nil) {
        var (l, h) = (im.width, im.height)
        if let taille { (l, h) = taille } else if let cote, max(l, h) > cote {
            let e = Double(cote) / Double(max(l, h))
            l = max(1, Int((Double(l) * e).rounded())); h = max(1, Int((Double(h) * e).rounded()))
        }
        var o = [UInt8](repeating: 0, count: l * h)
        let fait = o.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: l, height: h, bitsPerComponent: 8, bytesPerRow: l, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(im, in: CGRect(x: 0, y: 0, width: l, height: h))
            return true
        }
        guard fait else { return nil }
        self.l = l; self.h = h
        p = [Float](repeating: 0, count: l * h)
        vDSP_vfltu8(o, 1, &p, 1, vDSP_Length(l * h))
    }

    var moyenne: Float { var m: Float = 0; vDSP_meanv(p, 1, &m, vDSP_Length(p.count)); return m }
    var ecartType: Float { var m: Float = 0, s: Float = 0; vDSP_normalize(p, 1, nil, 1, &m, &s, vDSP_Length(p.count)); return s }

    /// Contours, moyenne des 6 zones les plus nettes sur 64 : une photo nette à un seul endroit est nette.
    var nettete: Double? {
        let L = l - 2, H = h - 2, n = H / 8, m = L / 8
        guard n >= 4, m >= 4 else { return nil }
        var z: [Double] = []
        p.withUnsafeBufferPointer { q in
            for r in 0..<8 { for c in 0..<8 {
                var s = 0.0, s2 = 0.0
                for y in (r * n + 1)..<(r * n + n + 1) { for x in (c * m + 1)..<(c * m + m + 1) {
                    let k = y * l + x
                    let v = Double(q[k - 1] + q[k + 1] + q[k - l] + q[k + l] - 4 * q[k])
                    s += v; s2 += v * v
                } }
                let t = Double(n * m)
                z.append(sqrt(max(0, s2 / t - s / t * s / t)))
            } }
        }
        return z.sorted().suffix(6).reduce(0, +) / 6
    }

    func flou(_ sigma: Float) -> Gris {
        let r = max(1, Int((sigma * 4).rounded()))
        var k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let s = k.reduce(0, +)
        k = k.map { $0 / s }
        var src = p, tmp = [Float](repeating: 0, count: p.count), o = tmp
        src.withUnsafeMutableBytes { a in tmp.withUnsafeMutableBytes { b in o.withUnsafeMutableBytes { c in
            var A = vImage_Buffer(data: a.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(l), rowBytes: l * 4)
            var B = vImage_Buffer(data: b.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(l), rowBytes: l * 4)
            var C = vImage_Buffer(data: c.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(l), rowBytes: l * 4)
            vImageConvolve_PlanarF(&A, &B, nil, 0, 0, k, 1, UInt32(k.count), 0, vImage_Flags(kvImageEdgeExtend))
            vImageConvolve_PlanarF(&B, &C, nil, 0, 0, k, UInt32(k.count), 1, 0, vImage_Flags(kvImageEdgeExtend))
        } } }
        return Gris(l: l, h: h, p: o)
    }

    static func - (a: Gris, b: Gris) -> Gris { Gris(l: a.l, h: a.h, p: vDSP.subtract(a.p, b.p)) }
    static func * (a: Gris, b: Gris) -> Gris { Gris(l: a.l, h: a.h, p: vDSP.multiply(a.p, b.p)) }

    /// Seulement les détails, sans les grandes masses de lumière.
    var detail: Gris { let g = flou(1.2); return g - g.flou(6) }
}

/// La preuve que deux images sont la même : superposées, elles coïncident partout, même dans la pire zone.
/// Deux photos d'une rafale se ressemblent mais ne se superposent pas.
enum Preuve {
    static let score = 0.955, pire = 0.93
    static func sure(_ r: (score: Double, pire: Double)) -> Bool { r.score >= score && r.pire >= pire }

    static func comparer(_ a: CGImage, _ b: CGImage, cote: Int = 640) -> (score: Double, pire: Double) {
        let ra = Double(a.width) / Double(a.height), rb = Double(b.width) / Double(b.height)
        // même dessin mais autres couleurs : une version retouchée ou en noir et blanc, pas un double
        guard zip(couleur(a), couleur(b)).allSatisfy({ abs($0 - $1) <= 14 }) else { return (0, 0) }
        guard abs(ra / rb - 1) < 0.02, let ga = Gris(a, cote: cote), let gb = Gris(b, taille: (ga.l, ga.h)) else { return (0, 0) }
        return comparer(ga, gb)
    }

    /// Rouge, vert, bleu et saturation, en moyenne (0…255).
    static func couleur(_ im: CGImage) -> [Double] {
        var o = [UInt8](repeating: 0, count: 32 * 32 * 4)
        o.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.interpolationQuality = .medium
            c.draw(im, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        var r = [0.0, 0, 0, 0]
        for k in stride(from: 0, to: o.count, by: 4) {
            let p = [Double(o[k]), Double(o[k + 1]), Double(o[k + 2])]
            for i in 0..<3 { r[i] += p[i] / 1024 }
            r[3] += (p.max()! - p.min()!) / 1024
        }
        return r
    }

    static func comparer(_ ga: Gris, _ gb: Gris) -> (score: Double, pire: Double) {
        let a = ga.detail, b = gb.detail, l = a.l, h = a.h
        func correlation(_ ys: Range<Int>, _ xs: Range<Int>) -> (Double, Double, Double) {
            var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
            for y in ys { for x in xs {
                let u = Double(a.p[y * l + x]), v = Double(b.p[y * l + x])
                sa += u; sb += v; saa += u * u; sbb += v * v; sab += u * v
            } }
            let n = Double(ys.count * xs.count)
            let va = max(0, saa / n - sa / n * sa / n), vb = max(0, sbb / n - sb / n * sb / n)
            return ((sab / n - sa / n * sb / n) / max(1e-6, sqrt(va * vb)), sqrt(va), sqrt(vb))
        }
        guard l > 60, h > 60 else { return (0, 0) }
        let s = correlation(4..<(h - 4), 4..<(l - 4)).0
        var z: [Double] = []
        for r in 0..<6 { for c in 0..<6 {
            let (x, ea, eb) = correlation((r * h / 6)..<((r + 1) * h / 6), (c * l / 6)..<((c + 1) * l / 6))
            if ea > 3 && eb > 1 { z.append(x) }
        } }
        guard !z.isEmpty else { return (s, 0) }                // image unie : rien ne prouve que c'est la même
        z.sort()
        let k = 0.1 * Double(z.count - 1), i = Int(k)
        return (s, i + 1 < z.count ? z[i] + (z[i + 1] - z[i]) * (k - Double(i)) : z[i])
    }
}
