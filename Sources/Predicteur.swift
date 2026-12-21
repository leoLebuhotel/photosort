// Un petit modèle, entraîné sur ce Mac avec les choix de la personne (jetées / gardées), estime pour chaque photo si elle
// la jetterait. Il ne décide rien : il propose, avec une raison.
// Régression logistique sur : netteté, lumière, texte, visages, note esthétique, sujets reconnus et empreinte d'image.
import Accelerate
import Foundation

struct Predicteur {
    static let seuil = 0.6, minimum = 60, composantes = 20
    static let sujets = ["document", "printed_page", "screenshot", "food", "people", "adult", "outdoor", "sky", "water", "snow", "mountain", "animal", "vehicle", "interior_room",
                         "consumer_electronics", "clothing", "night_sky", "sunset_sunrise", "plant", "material", "container", "machine", "furniture"]

    private var moyenneV: [Float], axes: [[Float]]
    private var m: [Double], s: [Double], w: [Double]

    static func criteres(_ d: Mesures) -> [Double] {
        let lum = d.l ?? 0.5
        var r: [Double] = [d.e ?? 0, log1p(d.n ?? 0), lum, abs(lum - 0.5), d.c ?? 0, d.u ? 1 : 0]
        r += [log1p(Double(d.t)), Double(min(d.b, 1)), Double(min(d.v.count, 5))]
        r += [d.v.map(\.q).max() ?? 0, d.v.map(\.h).max() ?? 0]
        r += sujets.map { d.s[$0] ?? 0 }
        return r
    }

    /// Reconnue pour ce qu'elle est, quoi qu'en pense le modèle. Elle n'est cochée d'avance que s'il pense aussi qu'on la jetterait.
    static func nature(_ d: Mesures) -> Raison? { d.manuscrit ? .manuscrit : d.diapo ? .diapo : d.tresFloue && !d.texte ? .floue : nil }

    static func raison(_ d: Mesures) -> Raison {
        let lum = d.l ?? 0.5
        if d.texte { return .papier }
        if (d.n ?? 0) < 14 || lum < 0.08 || lum > 0.93 || (d.c ?? 0) < 0.05 || (d.e ?? 0) < 0 { return .floue }
        if d.u || !(!d.v.isEmpty || d.sujet("people") > 0.3 || d.sujet("outdoor") > 0.4) { return .objet }
        return .habitude
    }

    /// nil s'il n'y a pas assez de choix pour apprendre (au moins 60 jetées et 60 gardées).
    init?(_ ex: [(Mesures, [Float], Bool)]) {
        let ex = ex.filter { $0.1.count == Regroupement.dimension }
        let jetees = ex.reduce(0) { $0 + ($1.2 ? 1 : 0) }
        guard min(jetees, ex.count - jetees) >= Self.minimum else { return nil }
        (moyenneV, axes) = Self.principales(ex.map(\.1))
        m = []; s = []; w = []
        let X = ex.map { brut($0.0, $0.1) }, d = X[0].count, n = Double(X.count)
        m = (0..<d).map { k in X.reduce(0) { $0 + $1[k] } / n }
        s = (0..<d).map { k in sqrt(X.reduce(0) { $0 + pow($1[k] - m[k], 2) } / n) + 1e-6 }
        let Z = X.map { x in (0..<d).map { (x[$0] - m[$0]) / s[$0] } + [1] }
        let part = Double(jetees) / n, c = ex.map { $0.2 ? 0.5 / part : 0.5 / (1 - part) }
        w = [Double](repeating: 0, count: d + 1)
        for _ in 0..<30 {
            var H = [[Double]](repeating: [Double](repeating: 0, count: d + 1), count: d + 1), g = [Double](repeating: 0, count: d + 1)
            for (i, z) in Z.enumerated() {
                let p = Self.sigmoide(vDSP.dot(z, w)), a = c[i] * p * (1 - p) + 1e-6, e = c[i] * (p - (ex[i].2 ? 1 : 0))
                for j in 0...d {
                    g[j] += z[j] * e
                    let q = z[j] * a
                    for k in 0...j { H[j][k] += q * z[k] }
                }
            }
            for j in 0...d { H[j][j] += (j < d ? 10 : 0) + 1e-6; g[j] += (j < d ? 10 : 0) * w[j] }
            guard let pas = Self.resoudre(H, g) else { return nil }
            for j in 0...d { w[j] -= pas[j] }
            if pas.map(abs).max()! < 1e-4 { break }
        }
    }

    func probabilite(_ d: Mesures, _ v: [Float]) -> Double {
        let x = brut(d, v)
        var t = w.last!
        for k in x.indices { t += (x[k] - m[k]) / s[k] * w[k] }
        return Self.sigmoide(t)
    }

    private static func sigmoide(_ x: Double) -> Double { 1 / (1 + exp(-min(30, max(-30, x)))) }

    private func brut(_ d: Mesures, _ v: [Float]) -> [Double] {
        let e = vDSP.subtract(v, moyenneV)
        return Self.criteres(d) + axes.map { Double(vDSP.dot(e, $0)) * 4 }
    }

    /// Les 20 directions où les empreintes varient le plus (itérations de sous-espace).
    private static func principales(_ V: [[Float]]) -> ([Float], [[Float]]) {
        let d = Regroupement.dimension
        var mu = [Float](repeating: 0, count: d)
        for v in V { vDSP.add(mu, v, result: &mu) }
        mu = vDSP.divide(mu, Float(V.count))
        var E = [Float](repeating: 0, count: V.count * d)
        for (i, v) in V.enumerated() { E.replaceSubrange(i * d..<(i + 1) * d, with: vDSP.subtract(v, mu)) }
        var C = [Float](repeating: 0, count: d * d)
        cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, .init(d), .init(d), .init(V.count), 1 / Float(V.count), E, .init(d), E, .init(d), 0, &C, .init(d))
        var g = SystemeFixe(7)
        var Q = (0..<composantes).map { _ in (0..<d).map { _ in Float.random(in: -1...1, using: &g) } }
        for _ in 0..<40 {
            for k in Q.indices {
                var y = [Float](repeating: 0, count: d)
                cblas_sgemv(CblasRowMajor, CblasNoTrans, .init(d), .init(d), 1, C, .init(d), Q[k], 1, 0, &y, 1)
                for j in 0..<k { let p = vDSP.dot(y, Q[j]); y = vDSP.subtract(y, vDSP.multiply(p, Q[j])) }
                let n = sqrt(vDSP.sumOfSquares(y))
                Q[k] = n > 1e-9 ? vDSP.divide(y, n) : y
            }
        }
        return (mu, Q)
    }

    /// H x = g, H symétrique (moitié basse remplie), par Cholesky.
    private static func resoudre(_ H: [[Double]], _ g: [Double]) -> [Double]? {
        let n = g.count
        var L = H, y = g
        for j in 0..<n {
            for k in 0..<j { L[j][j] -= L[j][k] * L[j][k] }
            guard L[j][j] > 0 else { return nil }
            L[j][j] = sqrt(L[j][j])
            for i in (j + 1)..<max(n, j + 1) {
                for k in 0..<j { L[i][j] -= L[i][k] * L[j][k] }
                L[i][j] /= L[j][j]
            }
        }
        for i in 0..<n { for k in 0..<i { y[i] -= L[i][k] * y[k] }; y[i] /= L[i][i] }
        for i in stride(from: n - 1, through: 0, by: -1) { for k in (i + 1)..<max(n, i + 1) { y[i] -= L[k][i] * y[k] }; y[i] /= L[i][i] }
        return y
    }
}

/// Hasard reproductible : le modèle est le même d'un lancement à l'autre.
struct SystemeFixe: RandomNumberGenerator {
    private var x: UInt64
    init(_ graine: UInt64) { x = graine }
    mutating func next() -> UInt64 {
        x &+= 0x9E3779B97F4A7C15
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
