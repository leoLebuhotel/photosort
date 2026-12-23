// Analyzes the photos, in the background and on this Mac: it starts by itself, only looks at what is new or changed,
// stops when the Mac is in Low Power Mode or too hot, and keeps everything in the database.
// It prepares the similar photos, the duplicates and the suggestions. Nothing is downloaded from iCloud.
import Photos
import SwiftUI

/// What the analysis found, ready to show.
struct Findings {
    var groups: [PhotoGroup] = []
    var groupIndex: [String: Int] = [:]
    var duplicates: [PhotoGroup] = []
    var duplicateIndex: [String: Int] = [:]
    var suggestions: [Reason: [String]] = [:]
    var probabilities: [String: Double] = [:]
}

@MainActor
@Observable
final class Analysis {
    private(set) var done = 0
    private(set) var total = 0
    private(set) var isRunning = false
    private(set) var isComparing = false
    private(set) var remaining: TimeInterval?
    private(set) var isPaused = false                    // Low Power Mode, or the Mac is too hot
    private(set) var findings = Findings()
    private(set) var hasLearned = false                    // the model has enough choices to learn from
    @ObservationIgnored private(set) var measures: [String: Measures] = [:]
    @ObservationIgnored private var vectors: [String: [Float]] = [:]
    @ObservationIgnored private var smallPrints: Set<String> = []
    @ObservationIgnored private var signatures: [String: String] = [:]
    @ObservationIgnored private var unreadable: Set<String> = []
    @ObservationIgnored private var runningTask: Task<Void, Never>?
    @ObservationIgnored private var isRead = false
    @ObservationIgnored private var lastVersion = -1       // library version already handled

    var isReady: Bool { isRead && !isComparing }
    var similarCount: Int { findings.groups.count }

    /// Checked in advance? A letter, a slide or a blurry photo may matter: only if the model also thinks it would be deleted.
    func isPreselected(_ id: String, _ r: Reason) -> Bool { ![.handwriting, .slide, .blurry].contains(r) || (findings.probabilities[id] ?? 1) > Predictor.threshold }

    func score(_ id: String) -> Double? { measures[id]?.score }
    func faces(_ id: String) -> [FaceBox] { measures[id]?.faces ?? [] }

    /// Call it when the library has been read or has changed, and at launch.
    func update(_ library: Library, auto: Bool) {
        guard library.isLoaded, library.measuring == nil, runningTask == nil, lastVersion != library.version else { return }
        lastVersion = library.version
        runningTask = Task {
            defer { runningTask = nil }
            if !isRead { await loadSaved(library.database, Set(library.allIDs)) }
            let todo = pendingItems(library)
            if findings.groups.isEmpty && findings.suggestions.isEmpty && !measures.isEmpty && todo.count > 50 { await findAll(library) }   // show what is already known right away
            if auto && !todo.isEmpty { await analyze(todo, library) }
            if !Task.isCancelled { await findAll(library) }
        }
    }

    /// Starts again even if nothing changed (button, or a setting that was just switched).
    func restart(_ library: Library) { lastVersion = -1; update(library, auto: true) }
    func stop() { runningTask?.cancel() }

    func newCount(_ library: Library) -> Int { isRead ? pendingItems(library).count : 0 }

    private func pendingItems(_ b: Library) -> [PHAsset] {
        b.allIDs.compactMap { id in
            guard !unreadable.contains(id), let a = b.asset(id) else { return nil }
            guard let m = measures[id] else { return a }
            if m.isHandwritingUnsure && a.mediaType == .image { return a }                       // a few photos to read again, to settle the question
            let s = b.sizesByID[id]?.signature ?? ""
            if let known = signatures[id] { return known == s || s.isEmpty ? nil : a }     // edited since: do it again
            signatures[id] = s
            return nil
        }
    }

    private func loadSaved(_ database: Database, _ present: Set<String>) async {
        typealias L = (String, Measures, [Float]?, Int, String?)
        let l: [L] = await Task.detached(priority: .userInitiated) {
            var r: [L] = []
            let dec = JSONDecoder()
            try? database.read("SELECT id, measures, vector, side, signature FROM analysis WHERE version = \(Measures.version)") { x in
                guard let id = x.text(0), present.contains(id), let j = x.text(1), let m = try? dec.decode(Measures.self, from: Data(j.utf8)) else { return }
                r.append((id, m, x.blob(2).map(Self.floats), Int(x.int(3)), x.text(4)))
            }
            return r
        }.value
        for (id, m, v, c, s) in l {
            measures[id] = m
            vectors[id] = v
            if c < 900 { smallPrints.insert(id) }
            signatures[id] = s
        }
        isRead = true
    }

    nonisolated static func floats(_ d: Data) -> [Float] { d.withUnsafeBytes { p in (0..<d.count / 4).map { p.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } } }
    nonisolated static func data(_ v: [Float]) -> Data { v.withUnsafeBytes { Data($0) } }

    nonisolated static var shouldWait: Bool {
        let p = ProcessInfo.processInfo
        return p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
    }

    private func analyze(_ l: [PHAsset], _ library: Library) async {
        isRunning = true; done = 0; total = l.count; remaining = nil
        defer { isRunning = false; isPaused = false; remaining = nil }
        let start = Date()
        let workers = 1        // the Vision engine already uses several cores: one photo at a time is enough, and the Mac stays responsive
        var k = 0
        while k < l.count && !Task.isCancelled {
            while Self.shouldWait && !Task.isCancelled { isPaused = true; try? await Task.sleep(for: .seconds(20)) }
            isPaused = false
            let batch = Array(l[k..<min(k + 12, l.count)])
            k += batch.count
            let res = await withTaskGroup(of: [(String, Measures, [Float], Int)].self) { g in
                for o in 0..<workers {
                    let part = stride(from: o, to: batch.count, by: workers).map { batch[$0] }
                    g.addTask(priority: .utility) {
                        await Task.detached(priority: .background) {
                            part.compactMap { a in
                                autoreleasepool {
                                    guard let im = Images.local(a, maxSide: ImageAnalyzer.maxSide), let (m, v) = ImageAnalyzer.analyze(im, readsText: a.mediaType == .image) else { return nil }
                                    return (a.localIdentifier, m, v, max(im.width, im.height))
                                }
                            }
                        }.value
                    }
                }
                return await g.reduce(into: []) { $0 += $1 }
            }
            let seen = Set(res.map(\.0))
            for a in batch where !seen.contains(a.localIdentifier) { unreadable.insert(a.localIdentifier) }    // don't insist before the next launch
            library.record(res.map { id, m, v, c in
                measures[id] = m; vectors[id] = v
                let s = library.sizesByID[id]?.signature ?? ""
                signatures[id] = s
                if c < 900 && max(library.asset(id)?.pixelWidth ?? 0, library.asset(id)?.pixelHeight ?? 0) >= 900 { smallPrints.insert(id) } else { smallPrints.remove(id) }
                return ("INSERT OR REPLACE INTO analysis VALUES(?, ?, ?, ?, ?, ?)",
                        [.text(id), .text(s), .int(Int64(Measures.version)), .int(Int64(c)), .text(Storage.json(m) ?? "{}"), .blob(Self.data(v))])
            })
            done = k
            let d = Date().timeIntervalSince(start)
            if d > 5 { remaining = d / Double(k) * Double(l.count - k) }
        }
    }

    // MARK: - Similar photos, duplicates, suggestions

    private func findAll(_ library: Library) async {
        isComparing = true
        defer { isComparing = false }
        var points: [Point] = [], videos: [Point] = [], durations: [Double] = [], infos: [Suggestions.Info] = []
        for id in library.allIDs.reversed() {
            guard let a = library.asset(id), let m = measures[id], let v = vectors[id] else { continue }
            let fav = library.isFavorite(a), isKept = library.choice(id) == .keep, isProtected = library.l.neverSuggested.contains(id)
            let p = Point(id: id, date: a.creationDate?.timeIntervalSince1970 ?? 0, vector: v, score: m.score, faces: m.faces.count, pixels: a.pixelWidth * a.pixelHeight,
                          bytes: library.size(a), isPreferred: fav || isKept || isProtected, isSmall: smallPrints.contains(id), aspect: Double(a.pixelWidth) / Double(max(1, a.pixelHeight)))
            if a.mediaType == .image { points.append(p) } else { videos.append(p); durations.append(a.duration) }
            infos.append(.init(id: id, measures: m, vector: v, video: a.mediaType == .video, duration: a.duration, date: a.creationDate ?? .distantPast,
                               isScreenshot: a.mediaSubtypes.contains(a.mediaType == .video ? .videoScreenRecording : .photoScreenshot), isProtected: fav || isProtected, isKept: isKept || fav))
        }
        let database = library.database
        // pairs to prove: the result is kept, so a pair is only compared once
        var known: [String: (Double, Double)] = [:]
        try? database.read("SELECT a, b, score, worst FROM pair") { known[($0.text(0) ?? "") + "|" + ($0.text(1) ?? "")] = ($0.real(2), $0.real(3)) }
        let (groups, candidates) = await Task.detached(priority: .utility) { [points, videos, durations] in
            var c = Grouping.closePairs(points).filter { abs(points[$0].aspect / points[$1].aspect - 1) < 0.02 }.map { (points[$0].id, points[$1].id) }
            for (i, j) in Grouping.closePairs(videos) where abs(durations[i] - durations[j]) < 0.1 { c.append((videos[i].id, videos[j].id)) }
            return (Grouping.similar(points), c)
        }.value
        var proven: [(String, String)] = [], toProve: [(PHAsset, PHAsset)] = []
        for (x, y) in candidates {
            let (a, b) = x < y ? (x, y) : (y, x)
            if let r = known[a + "|" + b] { if DuplicateProof.isSure((r.0, r.1)) { proven.append((a, b)) } }
            else if let pa = library.asset(a), let pb = library.asset(b) { toProve.append((pa, pb)) }
        }
        // show what is known right away; the duplicates still to prove are added later
        await assemble(points, videos, infos, groups, proven, library)
        guard !toProve.isEmpty else { return }
        isComparing = false
        let before = proven.count
        for k in stride(from: 0, to: toProve.count, by: 2) where !Task.isCancelled {
            let batch = Array(toProve[k..<min(k + 2, toProve.count)])
            let r = await withTaskGroup(of: (String, String, Double, Double).self) { g in
                for (a, b) in batch {
                    g.addTask(priority: .utility) {
                        autoreleasepool {
                            guard let x = Images.local(a, maxSide: 1024), let y = Images.local(b, maxSide: 1024) else { return (a.localIdentifier, b.localIdentifier, 0, 0) }
                            let s = DuplicateProof.compare(x, y)
                            return (a.localIdentifier, b.localIdentifier, s.score, s.worst)
                        }
                    }
                }
                return await g.reduce(into: []) { $0.append($1) }
            }
            proven += r.filter { DuplicateProof.isSure(($0.2, $0.3)) }.map { ($0.0, $0.1) }
            library.record(r.map { ("INSERT OR REPLACE INTO pair(a, b, score, worst) VALUES(?, ?, ?, ?)", [.text($0.0), .text($0.1), .real($0.2), .real($0.3)]) })
        }

        if proven.count > before { await assemble(points, videos, infos, groups, proven, library) }
    }

    private func assemble(_ points: [Point], _ videos: [Point], _ infos: [Suggestions.Info], _ groups: [PhotoGroup], _ proven: [(String, String)], _ library: Library) async {
        let database = library.database
        // duplicates: the favorite stays, then the largest, then the one with a RAW, then the heaviest
        var found = Findings()
        let byID = Dictionary((points + videos).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for g in Grouping.merge(proven) {
            let l = g.compactMap { byID[$0] }
            guard l.count > 1 else { continue }
            let largest = Double(l.map(\.pixels).max()!)
            func key(_ p: Point) -> (Int, Int, Int, Int64) { (p.isPreferred ? 1 : 0, Double(p.pixels) >= 0.9 * largest ? 1 : 0, (library.sizesByID[p.id]?.raw ?? 0) > 0 ? 1 : 0, p.bytes) }
            let m = l.max { key($0) < key($1) }!
            for p in l { found.duplicateIndex[p.id] = found.duplicates.count }
            found.duplicates.append(PhotoGroup(ids: l.sorted { $0.date < $1.date }.map(\.id), best: m.id, removable: Set(l.map(\.id)).subtracting([m.id])))
        }
        // a duplicate doesn't belong in a group of similar photos too: only the copy that stays is in it
        let extraCopies = Set(found.duplicates.flatMap(\.removable))
        let indexByID = Dictionary(uniqueKeysWithValues: points.indices.map { (points[$0].id, $0) })
        for g in groups {
            let ids = g.ids.filter { !extraCopies.contains($0) }
            guard ids.count > 1 else { continue }
            let indices = ids.compactMap { indexByID[$0] }
            for id in ids { found.groupIndex[id] = found.groups.count }
            found.groups.append(g.ids.count == ids.count ? g : Grouping.group(indices, points))
        }
        let excluded = Set(found.groupIndex.keys).union(found.duplicateIndex.keys)
        let (suggestions, probabilities, learned) = await Task.detached(priority: .utility) { [infos] in Suggestions.compute(infos, excluded: excluded, database: database) }.value
        found.suggestions = suggestions
        found.probabilities = probabilities
        hasLearned = learned
        findings = found
    }
}

/// Photos that are probably not worth keeping, by reason.
enum Suggestions {
    struct Info: Sendable {
        var id: String, measures: Measures, vector: [Float], video: Bool, duration: Double, date: Date
        var isScreenshot: Bool, isProtected: Bool, isKept: Bool
    }

    static func compute(_ l: [Info], excluded: Set<String>, database: Database, now: Date = Date()) -> ([Reason: [String]], [String: Double], Bool) {
        var ex: [(Measures, [Float], Bool)] = [], seen: Set<String> = []
        for i in l where !i.video && i.isKept { ex.append((i.measures, i.vector, false)); seen.insert(i.id) }
        let dec = JSONDecoder()
        try? database.read("SELECT id, deleted, measures, vector FROM example") { r in
            guard let id = r.text(0), !seen.contains(id), let m = try? dec.decode(Measures.self, from: Data((r.text(2) ?? "").utf8)), let v = r.blob(3) else { return }
            ex.append((m, Analysis.floats(v), r.int(1) == 1))
        }
        let model = Predictor(ex)
        var s: [Reason: [(String, Double)]] = [:], p: [String: Double] = [:]
        for i in l where !i.isProtected && !i.isKept {
            if i.video {
                if excluded.contains(i.id) { continue }
                if i.isScreenshot { s[.screenRecording, default: []].append((i.id, i.date.timeIntervalSince1970)) }
                else if i.duration < 2.5 { s[.tooShort, default: []].append((i.id, i.date.timeIntervalSince1970)) }
                else if (i.measures.light ?? 0.5) < 0.05 { s[.blurry, default: []].append((i.id, 0)) }
                continue
            }
            let q = model?.probability(i.measures, i.vector) ?? rule(i.measures)
            p[i.id] = q
            guard !excluded.contains(i.id) else { continue }
            let isRecent = now.timeIntervalSince(i.date) < 30 * 86400
            if i.isScreenshot { if !isRecent && i.measures.barcodes == 0 { s[.screenshot, default: []].append((i.id, q)) } }
            else if let r = Predictor.contentKind(i.measures) {
                if r != .blurry && (isRecent || i.measures.barcodes > 0) { continue }
                s[r, default: []].append((i.id, q))
            } else if q > Predictor.threshold {
                let r = Predictor.reason(i.measures)
                if r == .paper && (isRecent || i.measures.barcodes > 0) { continue }       // a recent ticket or paper may still be useful
                s[r, default: []].append((i.id, q))
            }
        }
        return (s.mapValues { $0.sorted { $0.1 > $1.1 }.map(\.0) }, p, model != nil)
    }

    /// Without a model (not enough choices yet): only the clear cases.
    static func rule(_ m: Measures) -> Double {
        let hasPeople = !m.faces.isEmpty || m.topic("people") > 0.3, sharp = m.sharpness ?? 0, light = m.light ?? 0.5
        if hasPeople { return sharp < 12 && (m.faces.map(\.quality).max() ?? 0) < 0.3 ? 0.7 : 0.2 }
        if m.isText || sharp < 11 || light < 0.06 || light > 0.94 || (m.contrast ?? 1) < 0.045 { return 0.8 }
        return m.isUtility ? 0.65 : 0.2
    }
}
