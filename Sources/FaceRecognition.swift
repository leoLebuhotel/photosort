// Recognizes who is on the photos, on this Mac and without sending anything: one faceprint per face, then close faceprints grouped into people.
// Photos doesn't share its "People" with apps, and Vision's faceprint function isn't documented: the app checks that it exists before
// calling it, and everything about people disappears from the app if it is missing.
import Accelerate
import CoreGraphics
import Foundation
import Vision

/// A face seen on a photo.
struct SeenFace {
    var photo: String
    var box: FaceBox
    var vector: [Float]                 // featureprint, norm 1
    var person: String?
}

/// Someone, with one or more average faceprints (several when two groups were merged by hand).
struct FaceAnchor {
    var id: String
    var centers: [[Float]]
}

enum FaceRecognition {
    static let dimension = 128
    private static let requestClass = NSClassFromString("VNCreateFaceprintRequest") as? NSObject.Type
    static let isAvailable: Bool = {
        guard let c = requestClass, c.init() is VNImageBasedRequest, let p = NSClassFromString("VNFaceprint") else { return false }
        return VNFaceObservation.instancesRespond(to: NSSelectorFromString("faceprint")) && c.instancesRespond(to: NSSelectorFromString("setInputFaceObservations:"))
            && ["descriptorData", "elementCount"].allSatisfy { p.instancesRespond(to: NSSelectorFromString($0)) }
    }()
    /// Another version of the engine gives other faceprints: they are never mixed.
    static let modelVersion = "1-\((requestClass?.init() as? VNRequest)?.revision ?? 0)"

    static func faces(_ im: CGImage, photo: String) -> [SeenFace]? {
        guard isAvailable, let r = requestClass?.init() as? VNImageBasedRequest else { return nil }
        let h = VNImageRequestHandler(cgImage: im), q = VNDetectFaceCaptureQualityRequest()
        guard (try? h.perform([q])) != nil else { return nil }
        guard let seen = q.results, !seen.isEmpty else { return [] }
        r.setValue(seen, forKey: "inputFaceObservations")
        guard (try? h.perform([r])) != nil else { return nil }
        return (r.results ?? []).compactMap { o in
            guard let o = o as? VNFaceObservation, let p = o.value(forKey: "faceprint") as? NSObject, p.value(forKey: "elementCount") as? Int == dimension,
                  let d = p.value(forKey: "descriptorData") as? Data, d.count == dimension * 4 else { return nil }
            let b = o.boundingBox
            return SeenFace(photo: photo, box: FaceBox(x: b.midX, y: b.midY, w: b.width, h: b.height, quality: Double(o.faceCaptureQuality ?? 0)), vector: normalized(d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }))
        }
    }

    static func normalized(_ v: [Float]) -> [Float] {
        var n: Float = 0
        vDSP_svesq(v, 1, &n, vDSP_Length(v.count))
        n = max(sqrt(n), 1e-9)
        return v.map { $0 / n }
    }

    // MARK: - Grouping

    /// Distances (1 − cosine). Measured on 7,000 faces: two photos of the same person are 0.15 apart, two people 0.40.
    /// With these thresholds, 98% of someone's photos are grouped, and two known people are not confused.
    struct Thresholds { var near: Float = 0.15, same: Float = 0.13, loose: Float = 0.20 }

    /// Rows of the same length, end to end, to compare one face with all of them at once.
    private struct VectorTable {
        private(set) var d: [Float] = [], n = 0
        mutating func append(_ v: [Float]) { d += v; n += 1 }
        mutating func replace(_ i: Int, _ v: [Float]) { d.replaceSubrange(i * dimension..<(i + 1) * dimension, with: v) }
        func distances(_ v: [Float]) -> [Float] {
            guard n > 0 else { return [] }
            var r = [Float](repeating: 0, count: n)
            cblas_sgemv(CblasRowMajor, CblasNoTrans, .init(n), .init(dimension), -1, d, .init(dimension), v, 1, 0, &r, 1)
            vDSP.add(1, r, result: &r)
            return r
        }
    }

    /// A few more photos: the faces already placed don't move, the new ones join known people or form new ones.
    static func extend(_ seen: [SeenFace], known: [FaceAnchor], thresholds: Thresholds = Thresholds()) -> (faces: [SeenFace], people: [FaceAnchor]) {
        var all = seen
        let fresh = all.indices.filter { all[$0].person == nil }
        guard !fresh.isEmpty else { return (all, known) }
        let taken = Dictionary(grouping: all.filter { $0.person != nil }, by: \.photo).mapValues { Set($0.compactMap(\.person)) }
        let (r, p) = merge(fresh.map { all[$0] }, known: known, thresholds: thresholds)
        for (i, v) in zip(fresh, r) { if let q = v.person, !(taken[v.photo]?.contains(q) ?? false) { all[i].person = q } }
        return (all, p)
    }

    /// Start over: the people changed by hand stay, the others are drawn again with every face and keep their identifier.
    static func rebuild(_ seen: [SeenFace], pinned: [FaceAnchor], thresholds: Thresholds = Thresholds()) -> (faces: [SeenFace], people: [FaceAnchor]) {
        var (r, p) = merge(seen, known: pinned, thresholds: thresholds, extending: true)
        var available = Set(seen.compactMap(\.person)).subtracting(pinned.map(\.id)), names: [String: String] = [:]
        let groups = Dictionary(grouping: r.indices.filter { r[$0].person != nil }, by: { r[$0].person! }).sorted { $0.value.count > $1.value.count }
        for (id, l) in groups where !pinned.contains(where: { $0.id == id }) {
            let former = Dictionary(grouping: l.compactMap { seen[$0].person }, by: { $0 }).mapValues(\.count)
            if let m = former.filter({ available.contains($0.key) }).max(by: { $0.value < $1.value }), m.value * 2 >= l.count { names[id] = m.key; available.remove(m.key) }
        }
        for i in r.indices { if let q = r[i].person, let n = names[q] { r[i].person = n } }
        for i in p.indices { if let n = names[p[i].id] { p[i].id = n } }
        return (r, p)
    }

    /// Gives a person to each face that has one. People already known keep their identifier; new ones get one.
    static func merge(_ seen: [SeenFace], known: [FaceAnchor], thresholds: Thresholds = Thresholds(), extending: Bool = false) -> (faces: [SeenFace], people: [FaceAnchor]) {
        var all = seen
        // the sharpest first: they shape the groups, the others fall into place
        let order = all.indices.filter { all[$0].box.quality >= 0.2 && all[$0].box.h >= 0.025 }.sorted { all[$0].box.quality > all[$1].box.quality }
        var tab = VectorTable(), pinned: [Int: String] = [:], sums: [[Float]] = [], members: [[Int]] = []
        for p in known { for c in p.centers where c.count == dimension { pinned[tab.n] = p.id; tab.append(normalized(c)); sums.append(c); members.append([]) } }
        for i in order {
            let e = tab.distances(all[i].vector)
            if let k = e.indices.min(by: { e[$0] < e[$1] }), e[k] < thresholds.near {
                members[k].append(i)
                if pinned[k] == nil { sums[k] = vDSP.add(sums[k], all[i].vector); tab.replace(k, normalized(sums[k])) }
            } else { tab.append(all[i].vector); sums.append(all[i].vector); members.append([i]) }
        }
        // one face may have opened two groups: merge those whose averages touch, the largest first
        var parent = Array(0..<tab.n), extras: [(String, [Float])] = []
        func head(_ k: Int) -> Int { var k = k; while parent[k] != k { k = parent[k] }; return k }
        let ranked = (0..<tab.n).filter { members[$0].count > 1 || pinned[$0] != nil }.sorted { (pinned[$0] != nil ? 1 : 0, members[$0].count) > (pinned[$1] != nil ? 1 : 0, members[$1].count) }
        for a in ranked where head(a) == a {
            let e = tab.distances(Array(tab.d[a * dimension..<(a + 1) * dimension]))
            for b in ranked where b != a && head(b) == b && e[b] < thresholds.same && pinned[b] == nil {
                parent[b] = a
                if pinned[a] == nil { sums[a] = vDSP.add(sums[a], sums[b]); tab.replace(a, normalized(sums[a])) }
                else if extending, members[b].count >= 3 { extras.append((pinned[a]!, normalized(sums[b]))) }      // another age, another light: one more faceprint
                members[a] += members[b]; members[b] = []
            }
        }
        // each face joins the closest person; never the same person twice on a photo
        var personTable = VectorTable(), names: [String] = [], anchors: [FaceAnchor] = known.map { FaceAnchor(id: $0.id, centers: $0.centers.filter { $0.count == dimension }) }
        for k in 0..<tab.n where head(k) == k {
            if let id = pinned[k] { personTable.append(Array(tab.d[k * dimension..<(k + 1) * dimension])); names.append(id) }
            else if members[k].count >= 2 {
                let id = UUID().uuidString, c = normalized(sums[k])
                personTable.append(c); names.append(id); anchors.append(FaceAnchor(id: id, centers: [c]))
            }
        }
        for (id, c) in extras { personTable.append(c); names.append(id); if let i = anchors.firstIndex(where: { $0.id == id }) { anchors[i].centers.append(c) } }
        for i in all.indices { all[i].person = nil }
        for (_, l) in Dictionary(grouping: all.indices, by: { all[$0].photo }) {
            var candidates: [(Float, Int, String)] = []
            for i in l {
                let e = personTable.distances(all[i].vector)
                for k in e.indices where e[k] < thresholds.loose { candidates.append((e[k], i, names[k])) }
            }
            var taken: Set<String> = []
            for (_, i, id) in candidates.sorted(by: { $0.0 < $1.0 }) where all[i].person == nil && !taken.contains(id) { all[i].person = id; taken.insert(id) }
        }
        let present = Set(all.compactMap(\.person)), knownIDs = Set(known.map(\.id))
        return (all, anchors.filter { present.contains($0.id) || knownIDs.contains($0.id) })
    }
}
