// The library and the choices. Nothing leaves the Mac. Nothing is deleted without the confirmation of macOS,
// and what is deleted stays 30 days in "Recently Deleted".
//
// Golden rule: a choice is never erased because a photo can't be seen (limited access, another library,
// iCloud running late). It is marked "absent", then forgotten only after 30 days of absence, with full access.
import Photos
import SwiftUI

/// Which absent choices can be forgotten? On its own, so that it can be tested.
enum Presence {
    static let delay: TimeInterval = 30 * 86400
    static func toForget(missing: [String: Date], total: Int, fullAccess: Bool, now: Date = Date()) -> [String] {
        // many absent at once: it's another library, not deleted photos
        guard fullAccess, total > 0, missing.count * 4 <= total else { return [] }
        return missing.filter { now.timeIntervalSince($0.value) > delay }.map(\.key)
    }
}

/// What is checked right before deleting.
struct DeletionCheck {
    var ok: [PHAsset] = []
    /// The copy that was meant to stay is gone, or is being deleted too: these go back to sorting.
    var heldBack: [PHAsset] = []
}

/// What the pending choices will free.
struct PendingTotals: Equatable {
    var toDelete = 0, toCompress = 0
    var deletedBytes: Int64 = 0, gain: Int64 = 0
    var space: Int64 { deletedBytes + gain }
    var count: Int { toDelete + toCompress }
}

struct HistoryEntry: Identifiable {
    let id: Int64
    let date: Date
    let action: String          // delete | compress
    let name: String
    let before: Int64
    let after: Int64
    let newID: String?
    let score: String?
}

@MainActor
@Observable
final class Library {
    var authorization: PHAuthorizationStatus = Storage.demo ? .authorized : PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var isLoaded = false
    private(set) var decisions: [String: Decision] = [:]
    private(set) var version = 0                       // changes with every choice or read: the counts rely on it
    private(set) var l = LibraryIndex()
    private(set) var sizesByID: [String: FileSizes] = [:]
    private(set) var measuring: (done: Int, total: Int)?  // sizes being measured
    private(set) var favorites: [String: Bool] = [:]     // favorites changed here, until Photos reports them
    private(set) var recentAlbums: [String] = []
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Last undo: the sorting page goes back to this photo.
    private(set) var undone: (ids: [String], n: Int) = ([], 0)
    /// Something to tell the person: backup restored, database unreadable…
    var notice: String?
    private(set) var sortedThisSession = 0
    let config: Config
    let database: Database

    @ObservationIgnored private var missing: [String: Date] = [:]
    @ObservationIgnored private var undoStack: [[String: Decision?]] = []
    @ObservationIgnored private var redoStack: [[String: Decision?]] = []
    @ObservationIgnored private var memo: [String: [String: Int]] = [:]
    @ObservationIgnored private var memoPending: PendingTotals?
    @ObservationIgnored private var memoVersion = -1
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var pendingReload: Task<Void, Never>?
    @ObservationIgnored private var isMeasuring = false
    @ObservationIgnored private var modifiedAt: [String: Double] = [:]
    /// Changes when every size has to be measured again, once. 2: Photos had given their motion back to photos made still, without saying they changed.
    private static let sizesVersion = "2"
    @ObservationIgnored private var measuresAgain = false

    /// Who is on which photo, found by `People`.
    private(set) var peopleIndex = PeopleIndex()
    func apply(_ g: PeopleIndex) { peopleIndex = g; version += 1 }

    /// Where each photo was taken, found by `Places`.
    private(set) var placeIndex = PlaceIndex()
    func apply(_ p: PlaceIndex) { placeIndex = p; version += 1 }

    var allIDs: [String] { l.allIDs }
    var months: [MonthGroup] { l.months }
    var albums: [Album] { l.albums }
    var types: [MediaKind] { l.types }

    init() {
        let (b, how) = Storage.open()
        database = b
        config = Storage.read(Config.self, Storage.config) ?? Config()
        if how == .restored && !Storage.demo { notice = String(localized: "Photo Sort's file was damaged. Your most recent backup was restored.") }
        if how == .notConverted { notice = String(localized: "Photo Sort couldn't update its file, probably because the disk is full. Your decisions are safe. Quit, free up some space, then open Photo Sort again: what you decide now won't be saved.") }
        try? b.read("SELECT id, choice, setting, reason, reference, date, absent FROM decision") { r in
            guard let id = r.text(0), let c = r.text(1).flatMap(Choice.init(rawValue:)) else { return }
            decisions[id] = Decision(choice: c, setting: Storage.fromJSON(CompressionSetting.self, r.text(2)), reason: r.text(3).flatMap(Reason.init(rawValue:)),
                                     reference: r.text(4), date: Date(timeIntervalSince1970: r.real(5)))
            if let t = r.realOrNil(6) { missing[id] = Date(timeIntervalSince1970: t) }
        }
        try? b.read("SELECT id, modified, total, live, hidden_original, raw, jpeg, signature FROM sizes") { r in
            guard let id = r.text(0) else { return }
            modifiedAt[id] = r.real(1)
            sizesByID[id] = FileSizes(total: r.int(2), live: r.int(3), hiddenOriginal: r.int(4), raw: r.int(5), jpeg: r.int(6), signature: r.text(7) ?? "")
        }
        if b.meta("sizesVersion") != Self.sizesVersion { modifiedAt = [:]; measuresAgain = true }        // the old sizes are shown meanwhile
        recentAlbums = Storage.fromJSON([String].self, b.meta("recentAlbums")) ?? []
        if !Storage.demo { Task.detached(priority: .background) { Storage.backUp(b) } }
        if hasAccess { load() }
    }

    var hasAccess: Bool { authorization == .authorized || authorization == .limited }

    func requestAccess() async {
        authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if hasAccess { load() }
    }

    // MARK: - Reading

    func load() {
        if observer == nil && !Storage.demo {
            let o = LibraryObserver { [weak self] c in Task { @MainActor in self?.libraryChanged(c) } }
            PHPhotoLibrary.shared().register(o)
            observer = o
        }
        guard !isLoading else { reloadAgain = true; return }
        isLoading = true
        let c = config
        Task {
            let newIndex = await Task.detached(priority: .userInitiated) { LibraryIndex.read(c) }.value
            install(newIndex)
            isLoading = false
            if reloadAgain { reloadAgain = false; load() }
        }
    }

    /// Photos changed something: only what is needed is read again.
    private func libraryChanged(_ c: PHChange) {
        guard isLoaded, !isLoading else { reloadAgain = true; return }
        switch l.apply(c, config) {
        case .nothing: return
        case .applied:
            favorites = favorites.filter { id, f in l.byID[id].map { $0.isFavorite != f } ?? false }
            version += 1
            measure()
        case .reloadAll:
            pendingReload?.cancel()
            pendingReload = Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { load() }
            }
        }
    }

    func reloadNow() async {
        while isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        isLoading = true
        let c = config
        install(await Task.detached(priority: .userInitiated) { LibraryIndex.read(c) }.value)
        isLoading = false
        if reloadAgain { reloadAgain = false; load() }
    }

    private func install(_ newIndex: LibraryIndex) {
        l = newIndex
        var e: [(String, [SQLValue])] = []
        let now = Date()
        for id in decisions.keys {
            if newIndex.byID[id] == nil {
                if missing[id] == nil {
                    missing[id] = now
                    e.append(("UPDATE decision SET absent = ? WHERE id = ?", [.real(now.timeIntervalSince1970), .text(id)]))
                }
            } else if missing.removeValue(forKey: id) != nil {
                e.append(("UPDATE decision SET absent = NULL WHERE id = ?", [.text(id)]))
            }
        }
        for id in Presence.toForget(missing: missing, total: decisions.count, fullAccess: authorization == .authorized) {
            decisions[id] = nil
            missing[id] = nil
            e.append(("DELETE FROM decision WHERE id = ?", [.text(id)]))
        }
        // version 3.2 could also trim the motion of a Live Photo: what was still waiting keeps all of it
        for (id, d) in decisions where d.setting?.trim != nil && newIndex.byID[id]?.mediaType == .image {
            let r = d.setting.flatMap { $0.isOnlyTrimmed ? nil : $0.with(trim: nil) }
            decisions[id]?.choice = r == nil ? .keep : d.choice; decisions[id]?.setting = r
            e.append(("UPDATE decision SET choice = ?, setting = ? WHERE id = ?", [.text((r == nil ? .keep : d.choice).rawValue), SQLValue(Storage.json(r)), .text(id)]))
        }
        write(e)
        favorites = favorites.filter { id, f in newIndex.byID[id].map { $0.isFavorite != f } ?? false }
        version += 1
        isLoaded = true
        measure()
    }

    private func write(_ e: [(String, [SQLValue])]) {
        do { try database.batch(e) } catch { notice = String(localized: "Your last choices couldn't be saved: \(error.localizedDescription)") }
    }

    // MARK: - Items

    func asset(_ id: String) -> PHAsset? { l.byID[id] }
    func isProtected(_ id: String) -> Bool { l.protected.contains(id) }
    func choice(_ id: String) -> Choice? { decisions[id]?.choice }
    func choice(_ a: PHAsset) -> Choice? { decisions[a.localIdentifier]?.choice }
    func sizes(_ a: PHAsset) -> FileSizes { sizesByID[a.localIdentifier] ?? FileSizes() }
    func size(_ a: PHAsset) -> Int64 { sizesByID[a.localIdentifier]?.total ?? 0 }
    func albums(of a: PHAsset) -> [Album] { l.inAlbum.contains(a.localIdentifier) ? l.albums.filter { $0.ids.contains(a.localIdentifier) } : [] }

    func matches(_ id: String, _ f: Filter) -> Bool {
        guard let a = l.byID[id] else { return false }
        if f.media != .all && (f.media == .videos) != (a.mediaType == .video) { return false }
        if f.notInAlbum && l.inAlbum.contains(id) { return false }
        if f.hidesFavorites && isFavorite(a) { return false }
        if f.minSize > 0 && (sizesByID[id]?.total ?? 0) < f.minSize { return false }
        if let v = f.faces, !(peopleIndex.faceCounts[id].map(v.accepts) ?? false) { return false }
        if let yr = f.year, let r = l.rank[id], Int(l.years[r]) != yr { return false }
        return true
    }

    /// For the grids: the filter, the people and the order. `gain`: what each one frees, for the largest first.
    func filtered(_ list: [PHAsset], _ g: GridFilter, gain: (PHAsset) -> Int64) -> [PHAsset] {
        let who = g.people.isEmpty ? nil : Set(ids(.people(g.people, g.match)))
        let r = list.filter { a in (!g.filter.isActive || matches(a.localIdentifier, g.filter)) && who?.contains(a.localIdentifier) ?? true }
        let rank = { (a: PHAsset) in self.l.rank[a.localIdentifier] ?? .max }
        switch g.filter.order {
        case .largest: return r.map { ($0, gain($0)) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.localIdentifier < $1.0.localIdentifier }.map(\.0)
        case .oldest: return r.sorted { rank($0) > rank($1) }
        default: return r.sorted { rank($0) < rank($1) }
        }
    }

    /// Every item of a source, newest first.
    func ids(_ s: Source) -> [String] {
        switch s {
        case .all, .kept: return l.allIDs
        case .onThisDay:
            let (md, yr) = Self.today
            return l.allIDs.indices.filter { l.days[$0] == md && l.years[$0] < yr }.map { l.allIDs[$0] }
        case let .year(a): return l.months.filter { $0.year == a }.flatMap(\.ids)
        case let .month(a, m): return l.months.first { $0.year == a && $0.month == m }?.ids ?? []
        case let .album(id): return l.albums.first { $0.id == id }?.ids ?? []
        case let .type(t): return l.types.first { $0.id == t }?.ids ?? []
        case let .people(p, r):
            let e = p.map { peopleIndex.photos[$0] ?? [] }
            return l.allIDs.filter { id in
                switch r {
                case .together: e.allSatisfy { $0.contains(id) }
                case .onlyThem: peopleIndex.faceCounts[id] == p.count && e.allSatisfy { $0.contains(id) }
                case .anyOfThem: e.contains { $0.contains(id) }
                }
            }
        case let .place(.group(g)): return l.allIDs.filter { g.ids.contains($0) }
        case let .place(p): return l.allIDs.filter { p.accepts(placeIndex.spots[$0]) }
        case .suggestion: return []                    // the analysis knows them
        }
    }

    func title(_ s: Source) -> String {
        switch s {
        case .all: return String(localized: "All Photos")
        case let .year(a): return a == 0 ? String(localized: "No Date") : String(a)
        case let .month(a, m): return Format.month(a, m)
        case let .album(id): return l.albums.first { $0.id == id }?.name ?? String(localized: "Album")
        case let .type(t): return l.types.first { $0.id == t }?.title ?? ""
        case let .suggestion(r): return r.title
        case .kept: return String(localized: "Already Kept")
        case .onThisDay: return String(localized: "On This Day")
        case let .place(p):
            switch p {
            case let .country(c): return PlaceName.countryName(c)
            case let .city(c, v): return PlaceName(city: v, country: c).title
            case .unnamed: return String(localized: "Place Without a Name")
            case .nowhere: return String(localized: "No Location")
            case let .group(g): return g.title
            }
        case let .people(p, r):
            let names = p.compactMap { peopleIndex.names[$0] }
            guard names.count == p.count else { return p.count == 1 ? String(localized: "One Person") : String(localized: "\(Format.number(p.count)) People") }
            return names.joined(separator: r == .anyOfThem ? " / " : " + ")
        }
    }

    /// What is left to sort in a source, with the filter.
    func remaining(_ s: Source, _ f: Filter) -> Int { let f = f.applied(to: s); return ids(s).reduce(0) { $0 + (choice($1) == nil && matches($1, f) ? 1 : 0) } }

    /// The queue to sort: what has no choice yet, filtered and in the requested order.
    func queue(_ s: Source, _ f: Filter) -> [String] {
        let wanted: Choice? = s == .kept ? .keep : nil, f = f.applied(to: s)
        var r = ids(s).filter { choice($0) == wanted && matches($0, f) }
        switch f.order {
        case .newest: break
        case .oldest: r.reverse()
        case .shuffled: r.shuffle()
        case .largest:
            r = r.enumerated().sorted { a, b in
                let ta = sizesByID[a.element]?.total ?? -1, tb = sizesByID[b.element]?.total ?? -1
                return ta != tb ? ta > tb : a.offset < b.offset
            }.map(\.element)
        }
        return r
    }

    /// What is left to sort, by source. Only computed again when a choice or the library has changed.
    var counts: [String: Int] { counts(Filter()) }

    /// The same, among what the filter lets through: for the home page. "total" also counts what is already sorted.
    /// "bytes": the space taken by that total; "sortedBytes": by what is sorted.
    func counts(_ f: Filter) -> [String: Int] {
        if memoVersion != version { memo = [:]; memoPending = nil; memoVersion = version }
        let key = f.isActive ? Storage.json(Filter(media: f.media, notInAlbum: f.notInAlbum, hidesFavorites: f.hidesFavorites, minSize: f.minSize, year: f.year, faces: f.faces)) ?? "?" : "c"
        if let c = memo[key] { return c }
        let passes = { (id: String) in !f.isActive || self.matches(id, f) }
        var c: [String: Int] = [:]
        var bytes = 0, sortedBytes = 0
        let (md, yr) = Self.today
        for (i, id) in l.allIDs.enumerated() where passes(id) {
            let o = Int(sizesByID[id]?.total ?? 0), ch = choice(id)
            c["total", default: 0] += 1
            bytes += o
            if ch != nil { sortedBytes += o }
            switch ch {
            case nil:
                c["all", default: 0] += 1
                if l.days[i] == md && l.years[i] < yr { c["onThisDay", default: 0] += 1 }
                if let k = l.monthKey[id] { c["m" + k, default: 0] += 1 }
                c["y\(l.years[i])", default: 0] += 1
                if placeIndex.isReady {
                    if let s = placeIndex.spots[id] {
                        c["g" + (s.name?.country ?? "?"), default: 0] += 1
                        if let n = s.name, let v = n.city { c["g\(n.country)|\(v)", default: 0] += 1 }
                    } else { c["g-", default: 0] += 1 }
                }
            case .keep: c["kept", default: 0] += 1
            default: break
            }
        }
        c["bytes"] = bytes; c["sortedBytes"] = sortedBytes
        for a in l.albums { c["al" + a.id] = a.ids.reduce(0) { $0 + (choice($1) == nil && passes($1) ? 1 : 0) } }
        let ofPeople = f.forPeople, passesForPeople = { (id: String) in !ofPeople.isActive || self.matches(id, ofPeople) }
        for (id, p) in peopleIndex.photos { c["p" + id] = p.reduce(0) { $0 + (l.byID[$1] != nil && choice($1) == nil && passesForPeople($1) ? 1 : 0) } }
        for t in l.types { c["t\(t.id)"] = t.ids.reduce(0) { $0 + (choice($1) == nil && passes($1) ? 1 : 0) } }
        memo[key] = c
        return c
    }

    /// The space taken by the whole library, and by what is already sorted. nil until every size has been measured.
    var librarySize: (total: Int64, sorted: Int64)? {
        guard isLoaded, measuring == nil else { return nil }
        let c = counts
        guard let t = c["bytes"], t > 0 else { return nil }
        return (Int64(t), Int64(c["sortedBytes"] ?? 0))
    }

    /// Today (month × 100 + day) and the current year: for "On This Day".
    nonisolated static var today: (Int32, Int32) {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return (Int32((c.month ?? 1) * 100 + (c.day ?? 1)), Int32(c.year ?? 0))
    }

    // MARK: - Choices

    func decide(_ id: String, _ d: Decision?) { decide([id: d]) }

    /// Several choices at once: a single undo reverts them all.
    func decide(_ m: [String: Decision?]) {
        let before = apply(m)
        guard !before.isEmpty else { return }
        undoStack.append(before)
        if undoStack.count > 500 { undoStack.removeFirst() }
        redoStack = []
        canUndo = true
        canRedo = false
        sortedThisSession += m.values.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
    }

    /// Saves, and returns the state from before.
    @discardableResult
    private func apply(_ m: [String: Decision?]) -> [String: Decision?] {
        var before: [String: Decision?] = [:], e: [(String, [SQLValue])] = []
        for (id, d) in m {
            let a = decisions[id]
            if a == nil && d == nil { continue }
            before[id] = .some(a)
            decisions[id] = d
            if let d {
                e.append(("INSERT OR REPLACE INTO decision(id, choice, setting, reason, reference, date) VALUES(?, ?, ?, ?, ?, ?)",
                          [.text(id), .text(d.choice.rawValue), SQLValue(Storage.json(d.setting)), SQLValue(d.reason?.rawValue), SQLValue(d.reference), .real(d.date.timeIntervalSince1970)]))
            } else {
                e.append(("DELETE FROM decision WHERE id = ?", [.text(id)]))
            }
        }
        if !e.isEmpty { version += 1; write(e) }
        return before
    }

    func undo() { if let m = undoStack.popLast(), let r = replay(m) { redoStack.append(r) }; refreshUndoState() }
    func redo() { if let m = redoStack.popLast(), let r = replay(m) { undoStack.append(r) }; refreshUndoState() }

    /// Puts a state back, and returns the one it replaces.
    private func replay(_ m: [String: Decision?]) -> [String: Decision?]? {
        let m = m.filter { l.byID[$0.key] != nil }       // deleted in the meantime: nothing left to undo
        guard !m.isEmpty else { return nil }
        let before = apply(m)
        undone = (m.keys.sorted { (l.rank[$0] ?? 0) < (l.rank[$1] ?? 0) }, undone.n + 1)
        return before
    }

    private func refreshUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    var toDelete: [PHAsset] { l.allIDs.filter { choice($0) == .delete }.compactMap { l.byID[$0] } }
    var toCompress: [PHAsset] { l.allIDs.filter { choice($0) == .compress }.compactMap { l.byID[$0] } }

    /// The space this choice frees: the whole item if it is deleted, an estimate if it is compressed.
    func gain(_ a: PHAsset, _ d: Decision) -> Int64 {
        switch d.choice {
        case .keep: return 0
        case .delete: return size(a)
        case .compress: return max(0, size(a) - Compressor.estimate(a, d.setting ?? CompressionSetting(quality: 60, maxSide: 0), sizes(a)))
        }
    }

    var pending: PendingTotals {
        _ = counts                                    // refreshes the memos if needed
        if let b = memoPending { return b }
        var b = PendingTotals()
        for (id, d) in decisions where d.choice != .keep {
            guard let a = l.byID[id] else { continue }
            if d.choice == .delete { b.toDelete += 1; b.deletedBytes += gain(a, d) } else { b.toCompress += 1; b.gain += gain(a, d) }
        }
        memoPending = b
        return b
    }

    // MARK: - Favorites and albums, while sorting

    func isFavorite(_ a: PHAsset) -> Bool { favorites[a.localIdentifier] ?? a.isFavorite }

    func toggleFavorite(_ a: PHAsset) async throws { try await setFavorite([a], !isFavorite(a)) }

    /// Adds or removes the heart in Photos (macOS doesn't ask to confirm this).
    func setFavorite(_ l: [PHAsset], _ wanted: Bool) async throws {
        let l = l.filter { isFavorite($0) != wanted }
        for a in l { favorites[a.localIdentifier] = wanted }
        let real = l.filter { !($0 is DemoAsset) }
        guard !real.isEmpty else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges { for a in real { PHAssetChangeRequest(for: a).isFavorite = wanted } }
        } catch {
            for a in l { favorites[a.localIdentifier] = !wanted }
            throw error
        }
    }

    /// Albums that accept new photos: the recent ones first, then in alphabetical order.
    var editableAlbums: [Album] {
        let allIDs = l.albums.filter(\.isEditable)
        return recentAlbums.compactMap { r in allIDs.first { $0.id == r } } + allIDs.filter { !recentAlbums.contains($0.id) }
    }

    func isIn(_ albumId: String, _ a: PHAsset) -> Bool { l.albums.first { $0.id == albumId }?.ids.contains(a.localIdentifier) ?? false }

    func add(_ l: [PHAsset], album albumId: String) async throws {
        let l = l.filter { !($0 is DemoAsset) && !isIn(albumId, $0) }
        if !l.isEmpty {
            guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject else {
                throw CompressionError.message(String(localized: "This album no longer exists."))
            }
            try await PHPhotoLibrary.shared().performChanges { PHAssetCollectionChangeRequest(for: c)?.addAssets(l as NSArray) }
        }
        rememberAlbum(albumId)
    }

    /// Creates an album (at the top of the album list in Photos) and puts the photos in it.
    func createAlbum(_ name: String, with l: [PHAsset]) async throws {
        guard !l.isEmpty, !l.contains(where: { $0 is DemoAsset }) else { return }
        var createdID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let r = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
            r.addAssets(l as NSArray)
            createdID = r.placeholderForCreatedAssetCollection.localIdentifier
        }
        if let createdID { rememberAlbum(createdID) }
        await reloadNow()
    }

    private func rememberAlbum(_ albumId: String) {
        recentAlbums = [albumId] + recentAlbums.filter { $0 != albumId }.prefix(7)
        database.setMeta("recentAlbums", Storage.json(recentAlbums))
    }

    // MARK: - Sizes

    /// Measures the size of each item once, in the background. An item that changed is measured again.
    private func measure() {
        guard !isMeasuring else { return }
        let unmeasured = l.allIDs.compactMap { id -> PHAsset? in
            guard let a = l.byID[id] else { return nil }
            return modifiedAt[id] == (a.modificationDate?.timeIntervalSince1970 ?? 0) ? nil : a
        }
        guard !unmeasured.isEmpty else {
            measuring = nil
            // only once it is all done: if the app quits halfway, it starts over
            if measuresAgain { measuresAgain = false; database.setMeta("sizesVersion", Self.sizesVersion) }
            return
        }
        isMeasuring = true
        measuring = unmeasured.count > 200 ? (0, unmeasured.count) : nil
        Task {
            var done = 0
            for k in stride(from: 0, to: unmeasured.count, by: 200) {
                let batch = Array(unmeasured[k..<min(k + 200, unmeasured.count)])
                let res = await Task.detached(priority: .utility) {
                    batch.map { ($0.localIdentifier, FileSizes($0), $0.modificationDate?.timeIntervalSince1970 ?? 0) }
                }.value
                for (id, f, d) in res { sizesByID[id] = f; modifiedAt[id] = d }
                write(res.map { id, f, d in
                    ("INSERT OR REPLACE INTO sizes VALUES(?, ?, ?, ?, ?, ?, ?, ?)",
                     [.text(id), .real(d), .int(f.total), .int(f.live), .int(f.hiddenOriginal), .int(f.raw), .int(f.jpeg), .text(f.signature)])
                })
                done += batch.count
                if measuring != nil { measuring = (done, unmeasured.count) }
            }
            measuring = nil
            isMeasuring = false
            version += 1
            measure()                                  // what changed in the meantime
        }
    }

    // MARK: - Hidden motions

    /// A photo that isn't shown as a Live Photo, but whose motion is still in Photos and takes up space.
    func hidesMotion(_ a: PHAsset) -> Bool { a.mediaType == .image && !a.mediaSubtypes.contains(.photoLive) && sizes(a).live > 0 }

    /// Among these, the ones Photo Sort made still itself: Photos brought their motion back. The others may be Live Photos turned off on purpose.
    func leftBehind(_ l: [PHAsset]) -> [PHAsset] {
        let l = l.filter(hidesMotion)
        guard !l.isEmpty else { return [] }
        var made: Set<String> = []
        try? database.read("SELECT new_id FROM history WHERE action = 'compress' AND new_id IS NOT NULL") { if let id = $0.text(0) { made.insert(id) } }
        return l.filter { made.contains($0.localIdentifier) }
    }

    // MARK: - Deleting

    /// Is the copy that stays still there, right now, in Photos? Photos is asked, not our own list.
    func check(_ list: [PHAsset]) -> DeletionCheck {
        let leaving = Set(list.map(\.localIdentifier))
        let refs = Set(list.compactMap { decisions[$0.localIdentifier]?.reference })
        var present: Set<String> = []
        if Storage.demo { present = refs.filter { l.byID[$0] != nil } }
        else if !refs.isEmpty {
            let o = PHFetchOptions()
            o.includeHiddenAssets = false
            PHAsset.fetchAssets(withLocalIdentifiers: Array(refs), options: o).enumerateObjects { a, _, _ in present.insert(a.localIdentifier) }
        }
        return Self.check(list, reference: { self.decisions[$0]?.reference }, present: present, leaving: leaving, choice: { self.choice($0) })
    }

    nonisolated static func check(_ list: [PHAsset], reference: (String) -> String?, present: Set<String>, leaving: Set<String>, choice: (String) -> Choice?) -> DeletionCheck {
        var c = DeletionCheck()
        for a in list {
            if let r = reference(a.localIdentifier), !present.contains(r) || leaving.contains(r) || choice(r) == .delete { c.heldBack.append(a) } else { c.ok.append(a) }
        }
        return c
    }

    struct DeletionResult { var count = 0; var bytes: Int64 = 0; var heldBack = 0 }

    /// Deletes for real. macOS always asks to confirm. nil if cancelled.
    func delete(_ requested: [PHAsset]) async throws -> DeletionResult? {
        let c = check(requested)
        if !c.heldBack.isEmpty { apply(Dictionary(uniqueKeysWithValues: c.heldBack.map { ($0.localIdentifier, Decision?.none) })) }
        var r = DeletionResult(heldBack: c.heldBack.count)
        guard !c.ok.isEmpty else { return r }
        let list = c.ok
        // the photo that stays takes over the albums of its duplicate, in the same operation: if it is refused, nothing changes
        var albumAdditions: [String: [PHAsset]] = [:]
        for a in list {
            guard let d = decisions[a.localIdentifier], d.reason == .duplicate, let g = d.reference.flatMap({ asset($0) }) else { continue }
            for al in albums(of: a) where al.isEditable && !al.ids.contains(g.localIdentifier) { albumAdditions[al.id, default: []].append(g) }
        }
        if !Storage.demo {
            let targets = albumAdditions.compactMap { id, l in PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject.map { ($0, l) } }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for (col, l) in targets { PHAssetCollectionChangeRequest(for: col)?.addAssets(l as NSArray) }
                    PHAssetChangeRequest.deleteAssets(list as NSArray)
                }
            } catch let e as NSError where e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue {
                return nil
            }
        }
        r.count = list.count
        r.bytes = list.reduce(0) { $0 + size($1) }
        let names = await Task.detached { list.map { Compressor.name($0) } }.value
        var e: [(String, [SQLValue])] = []
        for (a, name) in zip(list, names) {
            let id = a.localIdentifier, d = decisions[id]
            e.append(("INSERT INTO history(date, action, id, name, bytes_before, bytes_after, note) VALUES(?, 'delete', ?, ?, ?, 0, ?)",
                      [.real(Date().timeIntervalSince1970), .text(id), .text(name), .int(size(a)), SQLValue(d?.reason?.rawValue)]))
            // a photo deleted for its own sake teaches the model; a duplicate or a similar shot was good, so it doesn't count
            if a.mediaType == .image, d?.reason != .duplicate, d?.reason != .similar, d?.reference == nil {
                e.append(("INSERT OR REPLACE INTO example(id, deleted, measures, vector) SELECT id, 1, measures, vector FROM analysis WHERE id = ? AND vector IS NOT NULL", [.text(id)]))
            }
            e.append(("DELETE FROM decision WHERE id = ?", [.text(id)]))
            decisions[id] = nil
        }
        write(e)
        version += 1
        if Storage.demo { l = Demo.without(Set(list.map(\.localIdentifier)), l) } else { await reloadNow() }
        return r
    }

    // MARK: - History

    func record(_ e: [(String, [SQLValue])]) { write(e) }

    func history(limit: Int = 2000) -> [HistoryEntry] {
        var r: [HistoryEntry] = []
        try? database.read("SELECT n, date, action, name, bytes_before, bytes_after, new_id, note FROM history ORDER BY date DESC, n DESC LIMIT ?", [.int(Int64(limit))]) {
            r.append(HistoryEntry(id: $0.int(0), date: Date(timeIntervalSince1970: $0.real(1)), action: $0.text(2) ?? "", name: $0.text(3) ?? "",
                                   before: $0.int(4), after: $0.int(5), newID: $0.text(6), score: $0.text(7)))
        }
        return r
    }

    /// Space saved since the beginning (it comes back when "Recently Deleted" is emptied).
    var freedSpace: Int64 {
        _ = version
        var n: Int64 = 0
        try? database.read("SELECT COALESCE(SUM(bytes_before - bytes_after), 0) FROM history") { n = $0.int(0) }
        return n
    }

    /// A new item replaces the old one: the "keep" choice follows it, and the photos deleted in its favor now rely on it.
    func transferChoice(_ oldID: String, to newID: String) {
        var m: [String: Decision?] = [oldID: Decision?.none, newID: Decision(choice: .keep)]
        for (id, var d) in decisions where d.reference == oldID && id != oldID { d.reference = newID; m[id] = d }
        apply(m)
    }
}

/// Passes on the changes made in Photos (new photos, edits, deletions elsewhere).
private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    let action: @Sendable (PHChange) -> Void
    init(_ action: @escaping @Sendable (PHChange) -> Void) { self.action = action }
    func photoLibraryDidChange(_ c: PHChange) { action(c) }
}
