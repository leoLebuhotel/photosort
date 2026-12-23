// A small model, trained on this Mac with the person's choices (deleted / kept), estimates for each photo whether they
// would delete it. It decides nothing: it suggests, with a reason.
// Logistic regression on: sharpness, light, text, faces, aesthetic score, recognized topics and image featureprint.
import Accelerate
import Foundation

struct Predictor {
    static let threshold = 0.6, minimum = 60, axisCount = 20
    static let topics = ["document", "printed_page", "screenshot", "food", "people", "adult", "outdoor", "sky", "water", "snow", "mountain", "animal", "vehicle", "interior_room",
                         "consumer_electronics", "clothing", "night_sky", "sunset_sunrise", "plant", "material", "container", "machine", "furniture"]

    private var meanVector: [Float], axes: [[Float]]
    private var m: [Double], s: [Double], w: [Double]

    static func features(_ d: Measures) -> [Double] {
        let light = d.light ?? 0.5
        var r: [Double] = [d.aesthetics ?? 0, log1p(d.sharpness ?? 0), light, abs(light - 0.5), d.contrast ?? 0, d.isUtility ? 1 : 0]
        r += [log1p(Double(d.letters)), Double(min(d.barcodes, 1)), Double(min(d.faces.count, 5))]
        r += [d.faces.map(\.quality).max() ?? 0, d.faces.map(\.h).max() ?? 0]
        r += topics.map { d.topics[$0] ?? 0 }
        return r
    }

    /// Recognized for what it is, whatever the model thinks. It is only checked in advance if the model also thinks it would be deleted.
    static func contentKind(_ d: Measures) -> Reason? { d.isHandwriting ? .handwriting : d.isSlide ? .slide : d.isVeryBlurry && !d.isText ? .blurry : nil }

    static func reason(_ d: Measures) -> Reason {
        let light = d.light ?? 0.5
        if d.isText { return .paper }
        if (d.sharpness ?? 0) < 14 || light < 0.08 || light > 0.93 || (d.contrast ?? 0) < 0.05 || (d.aesthetics ?? 0) < 0 { return .blurry }
        if d.isUtility || !(!d.faces.isEmpty || d.topic("people") > 0.3 || d.topic("outdoor") > 0.4) { return .object }
        return .habit
    }

    /// nil if there aren't enough choices to learn from (at least 60 deleted and 60 kept).
    init?(_ ex: [(Measures, [Float], Bool)]) {
        let ex = ex.filter { $0.1.count == Grouping.dimension }
        let deletedCount = ex.reduce(0) { $0 + ($1.2 ? 1 : 0) }
        guard min(deletedCount, ex.count - deletedCount) >= Self.minimum else { return nil }
        (meanVector, axes) = Self.principalAxes(ex.map(\.1))
        m = []; s = []; w = []
        let X = ex.map { rawFeatures($0.0, $0.1) }, d = X[0].count, n = Double(X.count)
        m = (0..<d).map { k in X.reduce(0) { $0 + $1[k] } / n }
        s = (0..<d).map { k in sqrt(X.reduce(0) { $0 + pow($1[k] - m[k], 2) } / n) + 1e-6 }
        let Z = X.map { x in (0..<d).map { (x[$0] - m[$0]) / s[$0] } + [1] }
        let part = Double(deletedCount) / n, c = ex.map { $0.2 ? 0.5 / part : 0.5 / (1 - part) }
        w = [Double](repeating: 0, count: d + 1)
        for _ in 0..<30 {
            var H = [[Double]](repeating: [Double](repeating: 0, count: d + 1), count: d + 1), g = [Double](repeating: 0, count: d + 1)
            for (i, z) in Z.enumerated() {
                let p = Self.sigmoid(vDSP.dot(z, w)), a = c[i] * p * (1 - p) + 1e-6, e = c[i] * (p - (ex[i].2 ? 1 : 0))
                for j in 0...d {
                    g[j] += z[j] * e
                    let q = z[j] * a
                    for k in 0...j { H[j][k] += q * z[k] }
                }
            }
            for j in 0...d { H[j][j] += (j < d ? 10 : 0) + 1e-6; g[j] += (j < d ? 10 : 0) * w[j] }
            guard let step = Self.solve(H, g) else { return nil }
            for j in 0...d { w[j] -= step[j] }
            if step.map(abs).max()! < 1e-4 { break }
        }
    }

    func probability(_ d: Measures, _ v: [Float]) -> Double {
        let x = rawFeatures(d, v)
        var t = w.last!
        for k in x.indices { t += (x[k] - m[k]) / s[k] * w[k] }
        return Self.sigmoid(t)
    }

    private static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-min(30, max(-30, x)))) }

    private func rawFeatures(_ d: Measures, _ v: [Float]) -> [Double] {
        let e = vDSP.subtract(v, meanVector)
        return Self.features(d) + axes.map { Double(vDSP.dot(e, $0)) * 4 }
    }

    /// The 20 directions in which the featureprints vary the most (subspace iterations).
    private static func principalAxes(_ V: [[Float]]) -> ([Float], [[Float]]) {
        let d = Grouping.dimension
        var mu = [Float](repeating: 0, count: d)
        for v in V { vDSP.add(mu, v, result: &mu) }
        mu = vDSP.divide(mu, Float(V.count))
        var E = [Float](repeating: 0, count: V.count * d)
        for (i, v) in V.enumerated() { E.replaceSubrange(i * d..<(i + 1) * d, with: vDSP.subtract(v, mu)) }
        var C = [Float](repeating: 0, count: d * d)
        cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, .init(d), .init(d), .init(V.count), 1 / Float(V.count), E, .init(d), E, .init(d), 0, &C, .init(d))
        var g = SeededGenerator(7)
        var Q = (0..<axisCount).map { _ in (0..<d).map { _ in Float.random(in: -1...1, using: &g) } }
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

    /// H x = g, H symmetric (lower half filled in), by Cholesky.
    private static func solve(_ H: [[Double]], _ g: [Double]) -> [Double]? {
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

/// Reproducible randomness: the model is the same from one launch to the next.
struct SeededGenerator: RandomNumberGenerator {
    private var x: UInt64
    init(_ seed: UInt64) { x = seed }
    mutating func next() -> UInt64 {
        x &+= 0x9E3779B97F4A7C15
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
