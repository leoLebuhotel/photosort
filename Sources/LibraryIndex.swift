// Reads the library off the main thread, and updates it piece by piece when Photos changes.
import Photos

/// Optional settings (config.json, in the app's folder): photos and albums to protect.
struct Config: Codable {
    var neverCompress: [String]?            // identifiers (uuid) to never compress
    var neverCompressFolders: [String]?     // album folders whose photos are never compressed
    var neverSuggestAlbums: [String]?       // albums whose photos are never suggested for deletion
}

/// Space taken by an item, file by file, without downloading anything.
struct FileSizes: Equatable {
    var total: Int64 = 0
    var live: Int64 = 0         // motion of a Live Photo
    var hiddenOriginal: Int64 = 0        // hidden original of an edited item
    var raw: Int64 = 0
    var jpeg: Int64 = 0         // the file next to the RAW
    var signature = ""          // changes if the picture or the video changes, not when a favorite or an album is added

    init() {}

    init(_ a: PHAsset) {
        if let d = a as? DemoAsset { self = d.sizes; return }
        self.init(PHAssetResource.assetResources(for: a).map { ($0.type.rawValue, PhotosMetadata.bytes($0), Compressor.isRaw($0)) }, video: a.mediaType == .video)
    }

    /// `r`: kind of file (PHAssetResourceType), size, RAW or not.
    init(_ r: [(kind: Int, bytes: Int64, raw: Bool)], video: Bool) {
        func o(_ g: PHAssetResourceType) -> Int64? { r.first { $0.kind == g.rawValue }?.bytes }
        total = r.reduce(0) { $0 + $1.bytes }
        live = video ? 0 : o(.fullSizePairedVideo) ?? o(.pairedVideo) ?? 0
        let pair = r.filter { $0.kind == PHAssetResourceType.photo.rawValue || $0.kind == PHAssetResourceType.alternatePhoto.rawValue }
        raw = pair.first { $0.raw || $0.kind == PHAssetResourceType.alternatePhoto.rawValue }?.bytes ?? 0
        if pair.count == 2, raw > 0 { jpeg = pair.reduce(0) { $0 + $1.bytes } - raw }
        let displayed = video ? o(.fullSizeVideo) : o(.fullSizePhoto)
        if let displayed, displayed > 0, raw == 0 { hiddenOriginal = max(0, total - displayed - live) }
        signature = r.map { "\($0.kind):\($0.bytes)" }.sorted().joined(separator: "|")
    }

    /// Space taken by some of the files, read from the signature ("kind:bytes").
    func bytes(_ kinds: PHAssetResourceType...) -> Int64 {
        let g = Set(kinds.map { String($0.rawValue) })
        return signature.split(separator: "|").reduce(0) { s, x in
            let p = x.split(separator: ":")
            return p.count == 2 && g.contains(String(p[0])) ? s + (Int64(p[1]) ?? 0) : s
        }
    }

    /// Every video of a Live Photo: an edited Live Photo has two, the original one and the edited one.
    var motions: Int64 { max(live, bytes(.pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo)) }

    init(total: Int64, live: Int64, hiddenOriginal: Int64, raw: Int64, jpeg: Int64, signature: String) {
        self.total = total; self.live = live; self.hiddenOriginal = hiddenOriginal; self.raw = raw; self.jpeg = jpeg; self.signature = signature
    }
}

/// What was read. A value: prepared in the background, then installed in one go.
struct LibraryIndex {
    var allIDs: [String] = []                 // newest first
    var byID: [String: PHAsset] = [:]
    var rank: [String: Int] = [:]
    var days: [Int32] = []                 // month × 100 + day (0: no date), in the order of `allIDs`
    var years: [Int32] = []
    var months: [MonthGroup] = []
    var monthKey: [String: String] = [:]
    var albums: [Album] = []
    var types: [MediaKind] = []
    var inAlbum: Set<String> = []
    var protected: Set<String> = []         // never compressed
    var neverSuggested: Set<String> = []    // never suggested for deletion
    fileprivate(set) var fetchResult: PHFetchResult<PHAsset>?
    fileprivate(set) var contentResults: [String: PHFetchResult<PHAsset>] = [:]
    fileprivate(set) var collectionLists: [PHFetchResult<PHCollection>] = []

    static func read(_ config: Config) -> LibraryIndex {
        if Storage.demo { return Demo.library() }
        var l = LibraryIndex()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = [.typeUserLibrary]   // never the shared albums
        options.includeHiddenAssets = false
        let r = PHAsset.fetchAssets(with: options)
        l.fetchResult = r
        l.readItems(r)
        l.readAlbums()
        l.protect(config)
        return l
    }

    mutating func readItems(_ r: PHFetchResult<PHAsset>) {
        var l: [PHAsset] = []
        l.reserveCapacity(r.count)
        r.enumerateObjects { a, _, _ in if a.mediaType == .image || a.mediaType == .video { l.append(a) } }
        readItems(l)
    }

    mutating func readItems(_ l: [PHAsset]) {
        allIDs = []; byID = [:]; rank = [:]; days = []; years = []; monthKey = [:]
        var groups: [String: MonthGroup] = [:], order: [String] = []
        let cal = Calendar.current
        allIDs.reserveCapacity(l.count)
        for a in l {
            let id = a.localIdentifier
            rank[id] = allIDs.count
            allIDs.append(id)
            byID[id] = a
            var yr = 0, m = 1, j = 0
            if let d = a.creationDate {
                let c = cal.dateComponents([.year, .month, .day], from: d)
                yr = c.year ?? 0; m = c.month ?? 1; j = c.day ?? 0
            }
            days.append(j == 0 ? 0 : Int32(m * 100 + j))
            years.append(Int32(yr))
            let key = "\(yr)-\(m)"
            if groups[key] == nil { groups[key] = MonthGroup(year: yr, month: m, ids: []); order.append(key) }
            groups[key]!.ids.append(id)
            monthKey[id] = key
        }
        months = order.compactMap { groups[$0] }
    }

    private func members(_ r: PHFetchResult<PHAsset>) -> [String] {
        var s: [String] = []
        r.enumerateObjects { a, _, _ in if byID[a.localIdentifier] != nil { s.append(a.localIdentifier) } }
        return s.sorted { (rank[$0] ?? 0) < (rank[$1] ?? 0) }
    }

    mutating func readAlbums() {
        albums = []; types = []; contentResults = [:]; collectionLists = []
        func walk(_ list: PHFetchResult<PHCollection>, _ path: String, _ l: inout LibraryIndex) {
            l.collectionLists.append(list)
            for k in 0..<list.count {
                let c = list.object(at: k)
                let name = c.localizedTitle ?? String(localized: "Untitled"), fullTitle = path.isEmpty ? name : "\(path) / \(name)"
                if let a = c as? PHAssetCollection, a.assetCollectionType == .album, a.assetCollectionSubtype != .albumCloudShared {
                    let r = PHAsset.fetchAssets(in: a, options: nil)
                    l.contentResults[a.localIdentifier] = r
                    l.albums.append(Album(id: a.localIdentifier, title: fullTitle, ids: l.members(r), isEditable: a.canPerform(.addContent)))
                } else if let d = c as? PHCollectionList {
                    walk(PHCollection.fetchCollections(in: d, options: nil), fullTitle, &l)
                }
            }
        }
        walk(PHCollectionList.fetchTopLevelUserCollections(with: nil), "", &self)
        for var t in MediaKind.all {
            guard let c = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: t.subtype, options: nil).firstObject else { continue }
            let r = PHAsset.fetchAssets(in: c, options: nil)
            contentResults["t\(t.id)"] = r
            t.ids = members(r)
            types.append(t)
        }
        finishAlbums()
    }

    private mutating func finishAlbums() {
        albums = albums.filter { !$0.ids.isEmpty || $0.isEditable }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        inAlbum = Set(albums.flatMap(\.ids))
    }

    mutating func protect(_ config: Config) {
        protected = []; neverSuggested = []
        let uuids = Set(config.neverCompress ?? [])
        if !uuids.isEmpty { for id in allIDs where uuids.contains(String(id.prefix(36))) { protected.insert(id) } }
        for d in config.neverCompressFolders ?? [] {
            for a in albums where a.title == d || a.title.hasPrefix(d + " / ") { protected.formUnion(a.ids) }
        }
        neverSuggested = protected
        for n in config.neverSuggestAlbums ?? [] {
            for a in albums where a.name == n || (n.hasSuffix("*") && a.name.hasPrefix(n.dropLast())) { neverSuggested.formUnion(a.ids) }
        }
    }

    enum UpdateResult { case nothing, applied, reloadAll }

    /// Applies a change reported by Photos without reading the whole library again, when possible:
    /// a favorite or an addition to an album only touches what changed.
    mutating func apply(_ c: PHChange, _ config: Config) -> UpdateResult {
        guard let r = fetchResult else { return .reloadAll }
        if collectionLists.contains(where: { c.changeDetails(for: $0) != nil }) { return .reloadAll }
        var result = UpdateResult.nothing
        if let d = c.changeDetails(for: r) {
            guard d.hasIncrementalChanges, d.removedObjects.isEmpty, d.insertedObjects.isEmpty, !d.hasMoves else { return .reloadAll }
            fetchResult = d.fetchResultAfterChanges
            for a in d.changedObjects where byID[a.localIdentifier] != nil { byID[a.localIdentifier] = a }
            if !d.changedObjects.isEmpty { result = .applied }
        }
        for (key, r) in contentResults {
            guard let d = c.changeDetails(for: r) else { continue }
            contentResults[key] = d.fetchResultAfterChanges
            let ids = members(d.fetchResultAfterChanges)
            if let i = albums.firstIndex(where: { $0.id == key }) { albums[i].ids = ids }
            else if let i = types.firstIndex(where: { "t\($0.id)" == key }) { types[i].ids = ids }
            result = .applied
        }
        if result == .applied { finishAlbums(); protect(config) }
        return result
    }
}
