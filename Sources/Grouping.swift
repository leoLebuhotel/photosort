// The math on featureprints, without any interface or access to Photos: so it can be tested (tests folder).
//  - similar: taken within 10 minutes at most, and looking like the WHOLE group on average (not just the neighbor);
//  - duplicates: the same picture, proven by laying one over the other;
//  - the best one: sharp faces, eyes, sharpness, aesthetic score.
import Accelerate
import CoreGraphics
import Foundation
import Vision

struct FaceBox: Codable, Hashable {
    var x: Double, y: Double, w: Double, h: Double    // center and size, from 0 to 1, origin at the bottom left
    var quality: Double                               // capture quality (Vision engine)
    private enum CodingKeys: String, CodingKey { case x, y, w = "l", h, quality = "q" }
}

/// What is known about a photo.
struct Measures: Codable {
    static let version = 3
    var sharpness: Double?
    var light: Double?                  // 0…1
    var contrast: Double?
    var aesthetics: Double?             // aesthetic score, -1…1 (macOS 15)
    var isUtility = false               // practical photo, with no aesthetic value (macOS 15)
    var letters = 0                     // number of letters read
    var barcodes = 0
    var textConfidence: Double?         // how sure the text reading is, 0…1: high on print, low on handwriting
    var faces: [FaceBox] = []
    var topics: [String: Double] = [:]  // recognized topics

    /// Short names in the database: there is one row per photo.
    private enum CodingKeys: String, CodingKey {
        case sharpness = "n", light = "l", contrast = "c", aesthetics = "e", isUtility = "u", letters = "t", barcodes = "b", textConfidence = "f", faces = "v", topics = "s"
    }

    /// Score to choose the best photo of a group.
    var score: Double {
        let q = faces.filter { $0.h >= 0.03 }.map(\.quality)
        return (aesthetics ?? 0) + 0.003 * min(sharpness ?? 0, 50) + (q.isEmpty ? 0 : q.min()! + 0.5 * q.reduce(0, +) / Double(q.count))
    }

    func topic(_ l: String...) -> Double { l.map { topics[$0] ?? 0 }.max() ?? 0 }
    /// Handwriting: clearly recognized, or slightly and with a text that is hard to read.
    var isHandwriting: Bool { let m = topic("handwriting"); return m > 0.3 || (m > 0.15 && letters > 0 && (textConfidence ?? 1) < 0.75) }
    /// The unsure case where the reading confidence is missing (analyzed before it was measured).
    var isHandwritingUnsure: Bool { let m = topic("handwriting"); return m > 0.15 && m <= 0.3 && letters > 0 && textConfidence == nil }
    /// A photo of a slide, a board or a screen, with text on it.
    var isSlide: Bool { letters > 20 && topic("whiteboard", "chalkboard", "flipchart", "computer_monitor", "television", "conference", "classroom", "auditorium", "chart", "diagram") > 0.3 }
    /// Blurry beyond doubt. A plain sky or wall can be too: it is shown, not checked in advance.
    var isVeryBlurry: Bool { (sharpness ?? 100) < 8 }

    var isText: Bool { topic("document", "printed_page", "screenshot", "chart", "receipt", "handwriting") > 0.5 || letters > 200 }
}

/// An item ready to be compared.
struct Point {
    var id: String
    var date: Double                    // seconds
    var vector: [Float]                 // featureprint, norm 1
    var score = 0.0
    var faces = 0
    var pixels = 0
    var bytes: Int64 = 0
    var isPreferred = false                 // favorite, protected or already kept
    var isSmall = false                  // featureprint taken from a picture that is too small: only comparable with others like it
    var aspect = 1.0                     // width / height
}

struct PhotoGroup: Identifiable, Hashable {
    var ids: [String]                   // in the order they were taken
    var best: String
    var removable: Set<String>            // close enough to the best one to be suggested for deletion
    var id: String { ids[0] }
}

enum Grouping {
    static let dimension = 768
    static let maxDistance: Float = 0.58, tightDistance: Float = 0.48     // 0 = identical, around 1 = two random photos
    static let minutes = 10.0
    static let maximum = 12

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        var d: Float = 0
        vDSP_distancesq(a, 1, b, 1, &d, vDSP_Length(min(a.count, b.count)))
        return sqrt(d)
    }

    /// `p`: oldest first. Each photo joins the group it looks most like on average.
    static func similar(_ p: [Point]) -> [PhotoGroup] {
        var all: [[Int]] = [], active: [Int] = []
        for i in p.indices {
            active.removeAll { p[i].date - p[all[$0][0]].date > minutes * 60 }
            var bestFit: (Float, Int)?
            for g in active where p[all[g][0]].isSmall == p[i].isSmall {
                let d = all[g].reduce(Float(0)) { $0 + distance(p[$1].vector, p[i].vector) } / Float(all[g].count)
                let x = d + (p[i].date - p[all[g].last!].date <= 300 ? 0 : maxDistance - tightDistance)
                if x < bestFit?.0 ?? maxDistance { bestFit = (x, g) }
            }
            if let m = bestFit { all[m.1].append(i) } else { all.append([i]); active.append(all.count - 1) }
        }
        return all.flatMap { split($0, p) }.filter { $0.count > 1 }.map { group($0, p) }
    }

    /// A group that is too large is discouraging: it is split in two around its two most different photos, down to 12 at most.
    static func split(_ g: [Int], _ p: [Point]) -> [[Int]] {
        guard g.count > maximum else { return [g] }
        var worst: (Float, Int, Int) = (-1, g[0], g[1])
        for (k, a) in g.enumerated() { for b in g[(k + 1)...] {
            let d = distance(p[a].vector, p[b].vector)
            if d > worst.0 { worst = (d, a, b) }
        } }
        var x: [Int] = [], y: [Int] = []
        for i in g { if distance(p[i].vector, p[worst.1].vector) <= distance(p[i].vector, p[worst.2].vector) { x.append(i) } else { y.append(i) } }
        // almost all alike: split in the order they were taken, so that none is left alone
        if min(x.count, y.count) < 3 { x = Array(g.prefix(g.count / 2)); y = Array(g.dropFirst(g.count / 2)) }
        return split(x, p) + split(y, p)
    }

    static func group(_ g: [Int], _ p: [Point]) -> PhotoGroup {
        let m = best(g, p)
        return PhotoGroup(ids: g.map { p[$0].id }, best: p[m].id, removable: Set(g.filter { $0 != m && distance(p[$0].vector, p[m].vector) < maxDistance }.map { p[$0].id }))
    }

    /// A favorite or an already kept one first; then never a photo where someone is missing; then the score.
    static func best(_ g: [Int], _ p: [Point]) -> Int {
        let peopleCount = Double(g.map { p[$0].faces }.max() ?? 0)
        func key(_ i: Int) -> (Int, Int, Double, Int, Int64) {
            (p[i].isPreferred ? 1 : 0, Double(p[i].faces) >= 0.7 * peopleCount ? 1 : 0, p[i].score, p[i].pixels, p[i].bytes)
        }
        return g.max { key($0) < key($1) }!
    }

    /// Every pair that is almost identical, whatever the date (matrix math, in blocks).
    static func closePairs(_ p: [Point], below threshold: Float = 0.35) -> [(Int, Int)] {
        let n = p.count, d = dimension, b = 1024
        guard n > 1 else { return [] }
        var m = [Float](repeating: 0, count: n * d)
        for (i, x) in p.enumerated() where x.vector.count == d { m.replaceSubrange(i * d..<(i + 1) * d, with: x.vector) }
        let mini = 1 - threshold * threshold / 2
        var r: [(Int, Int)] = [], c = [Float](repeating: 0, count: b * b)
        m.withUnsafeBufferPointer { q in
            for i0 in stride(from: 0, to: n, by: b) {
                let ni = min(b, n - i0)
                for j0 in stride(from: i0, to: n, by: b) {
                    let nj = min(b, n - j0)
                    c.withUnsafeMutableBufferPointer { cp in
                        vDSP_mmulTranspose(q.baseAddress! + i0 * d, ni, q.baseAddress! + j0 * d, nj, d, cp.baseAddress!)
                        for i in 0..<ni { for j in 0..<nj where cp[i * nj + j] > mini && j0 + j > i0 + i && p[i0 + i].isSmall == p[j0 + j].isSmall { r.append((i0 + i, j0 + j)) } }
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

    /// Merges pairs into groups.
    static func merge(_ pairs: [(String, String)]) -> [[String]] {
        var parent: [String: String] = [:]
        func root(_ x: String) -> String { var x = x; while let y = parent[x], y != x { x = y }; return x }
        for (a, b) in pairs {
            for x in [a, b] where parent[x] == nil { parent[x] = x }
            let ra = root(a), rb = root(b)
            if ra != rb { parent[ra] = rb }
        }
        return Dictionary(grouping: parent.keys.sorted(), by: root).values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    }
}

/// Grayscale image, for the measures.
struct GrayImage {
    var w: Int, h: Int
    var p: [Float]                      // the pixels, 0…255

    init(w: Int, h: Int, p: [Float]) { self.w = w; self.h = h; self.p = p }

    /// `maxSide`: the longest side; or an exact size.
    init?(_ im: CGImage, maxSide: Int? = nil, size: (Int, Int)? = nil) {
        var (w, h) = (im.width, im.height)
        if let size { (w, h) = size } else if let maxSide, max(w, h) > maxSide {
            let e = Double(maxSide) / Double(max(w, h))
            w = max(1, Int((Double(w) * e).rounded())); h = max(1, Int((Double(h) * e).rounded()))
        }
        var o = [UInt8](repeating: 0, count: w * h)
        let isDrawn = o.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard isDrawn else { return nil }
        self.w = w; self.h = h
        p = [Float](repeating: 0, count: w * h)
        vDSP_vfltu8(o, 1, &p, 1, vDSP_Length(w * h))
    }

    var mean: Float { var m: Float = 0; vDSP_meanv(p, 1, &m, vDSP_Length(p.count)); return m }
    var standardDeviation: Float { var m: Float = 0, s: Float = 0; vDSP_normalize(p, 1, nil, 1, &m, &s, vDSP_Length(p.count)); return s }

    /// Edges, average of the 6 sharpest areas out of 64: a photo that is sharp in one place is sharp.
    var sharpness: Double? {
        let L = w - 2, H = h - 2, n = H / 8, m = L / 8
        guard n >= 4, m >= 4 else { return nil }
        var z: [Double] = []
        p.withUnsafeBufferPointer { q in
            for r in 0..<8 { for c in 0..<8 {
                var s = 0.0, s2 = 0.0
                for y in (r * n + 1)..<(r * n + n + 1) { for x in (c * m + 1)..<(c * m + m + 1) {
                    let k = y * w + x
                    let v = Double(q[k - 1] + q[k + 1] + q[k - w] + q[k + w] - 4 * q[k])
                    s += v; s2 += v * v
                } }
                let t = Double(n * m)
                z.append(sqrt(max(0, s2 / t - s / t * s / t)))
            } }
        }
        return z.sorted().suffix(6).reduce(0, +) / 6
    }

    func blurred(_ sigma: Float) -> GrayImage {
        let r = max(1, Int((sigma * 4).rounded()))
        var k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let s = k.reduce(0, +)
        k = k.map { $0 / s }
        var src = p, tmp = [Float](repeating: 0, count: p.count), o = tmp
        src.withUnsafeMutableBytes { a in tmp.withUnsafeMutableBytes { b in o.withUnsafeMutableBytes { c in
            var A = vImage_Buffer(data: a.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            var B = vImage_Buffer(data: b.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            var C = vImage_Buffer(data: c.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            vImageConvolve_PlanarF(&A, &B, nil, 0, 0, k, 1, UInt32(k.count), 0, vImage_Flags(kvImageEdgeExtend))
            vImageConvolve_PlanarF(&B, &C, nil, 0, 0, k, UInt32(k.count), 1, 0, vImage_Flags(kvImageEdgeExtend))
        } } }
        return GrayImage(w: w, h: h, p: o)
    }

    static func - (a: GrayImage, b: GrayImage) -> GrayImage { GrayImage(w: a.w, h: a.h, p: vDSP.subtract(a.p, b.p)) }
    static func * (a: GrayImage, b: GrayImage) -> GrayImage { GrayImage(w: a.w, h: a.h, p: vDSP.multiply(a.p, b.p)) }

    /// Only the details, without the large areas of light.
    var detail: GrayImage { let g = blurred(1.2); return g - g.blurred(6) }
}

/// The proof that two pictures are the same: laid over each other, they match everywhere, even in the worst area.
/// Two photos of a burst look alike but don't overlap exactly.
enum DuplicateProof {
    static let score = 0.955, worst = 0.93
    static func isSure(_ r: (score: Double, worst: Double)) -> Bool { r.score >= score && r.worst >= worst }

    static func compare(_ a: CGImage, _ b: CGImage, maxSide: Int = 640) -> (score: Double, worst: Double) {
        let ra = Double(a.width) / Double(a.height), rb = Double(b.width) / Double(b.height)
        // same drawing but other colors: an edited or black and white version, not a duplicate
        guard zip(averageColor(a), averageColor(b)).allSatisfy({ abs($0 - $1) <= 14 }) else { return (0, 0) }
        guard abs(ra / rb - 1) < 0.02, let ga = GrayImage(a, maxSide: maxSide), let gb = GrayImage(b, size: (ga.w, ga.h)) else { return (0, 0) }
        return compare(ga, gb)
    }

    /// Red, green, blue and saturation, on average (0…255).
    static func averageColor(_ im: CGImage) -> [Double] {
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

    static func compare(_ ga: GrayImage, _ gb: GrayImage) -> (score: Double, worst: Double) {
        let a = ga.detail, b = gb.detail, w = a.w, h = a.h
        func correlation(_ ys: Range<Int>, _ xs: Range<Int>) -> (Double, Double, Double) {
            var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
            for y in ys { for x in xs {
                let u = Double(a.p[y * w + x]), v = Double(b.p[y * w + x])
                sa += u; sb += v; saa += u * u; sbb += v * v; sab += u * v
            } }
            let n = Double(ys.count * xs.count)
            let va = max(0, saa / n - sa / n * sa / n), vb = max(0, sbb / n - sb / n * sb / n)
            return ((sab / n - sa / n * sb / n) / max(1e-6, sqrt(va * vb)), sqrt(va), sqrt(vb))
        }
        guard w > 60, h > 60 else { return (0, 0) }
        let s = correlation(4..<(h - 4), 4..<(w - 4)).0
        var z: [Double] = []
        for r in 0..<6 { for c in 0..<6 {
            let (x, ea, eb) = correlation((r * h / 6)..<((r + 1) * h / 6), (c * w / 6)..<((c + 1) * w / 6))
            if ea > 3 && eb > 1 { z.append(x) }
        } }
        guard !z.isEmpty else { return (s, 0) }                // plain picture: nothing proves that it is the same
        z.sort()
        let k = 0.1 * Double(z.count - 1), i = Int(k)
        return (s, i + 1 < z.count ? z[i] + (z[i + 1] - z[i]) * (k - Double(i)) : z[i])
    }
}
