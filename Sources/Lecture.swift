// Lecture de la photothèque, hors du fil principal, et mise à jour morceau par morceau quand Photos change.
import Photos

/// Réglages facultatifs (config.json, dans le dossier de l'app) : photos et albums à protéger.
struct Config: Codable {
    var neverCompress: [String]?            // identifiants (uuid) à ne jamais compresser
    var neverCompressFolders: [String]?     // dossiers d'albums dont les photos ne sont jamais compressées
    var neverSuggestAlbums: [String]?       // albums dont les photos ne sont jamais proposées à la suppression
}

/// Place prise par un élément, fichier par fichier, sans rien télécharger.
struct Fiche: Equatable {
    var total: Int64 = 0
    var live: Int64 = 0         // animation d'une Live Photo
    var cache: Int64 = 0        // original caché d'un élément retouché
    var raw: Int64 = 0
    var jpeg: Int64 = 0         // le fichier à côté du RAW
    var signature = ""          // change si l'image ou la vidéo change, pas si l'on ajoute un favori ou un album

    init() {}

    init(_ a: PHAsset) {
        if let d = a as? ElementDemo { self = d.fiche; return }
        self.init(PHAssetResource.assetResources(for: a).map { ($0.type.rawValue, PhotosRecent.octets($0), Compresseur.estRaw($0)) }, video: a.mediaType == .video)
    }

    /// `r` : genre de fichier (PHAssetResourceType), taille, RAW ou non.
    init(_ r: [(genre: Int, octets: Int64, raw: Bool)], video: Bool) {
        func o(_ g: PHAssetResourceType) -> Int64? { r.first { $0.genre == g.rawValue }?.octets }
        total = r.reduce(0) { $0 + $1.octets }
        live = video ? 0 : o(.fullSizePairedVideo) ?? o(.pairedVideo) ?? 0
        let paire = r.filter { $0.genre == PHAssetResourceType.photo.rawValue || $0.genre == PHAssetResourceType.alternatePhoto.rawValue }
        raw = paire.first { $0.raw || $0.genre == PHAssetResourceType.alternatePhoto.rawValue }?.octets ?? 0
        if paire.count == 2, raw > 0 { jpeg = paire.reduce(0) { $0 + $1.octets } - raw }
        let finale = video ? o(.fullSizeVideo) : o(.fullSizePhoto)
        if let finale, finale > 0, raw == 0 { cache = max(0, total - finale - live) }
        signature = r.map { "\($0.genre):\($0.octets)" }.sorted().joined(separator: "|")
    }

    /// Place prise par certains fichiers, lue dans la signature (« genre:octets »).
    func octets(_ genres: PHAssetResourceType...) -> Int64 {
        let g = Set(genres.map { String($0.rawValue) })
        return signature.split(separator: "|").reduce(0) { s, x in
            let p = x.split(separator: ":")
            return p.count == 2 && g.contains(String(p[0])) ? s + (Int64(p[1]) ?? 0) : s
        }
    }

    /// Toutes les vidéos d'une Live Photo : une Live Photo retouchée en a deux, celle d'origine et la retouchée.
    var animations: Int64 { max(live, octets(.pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo)) }

    init(total: Int64, live: Int64, cache: Int64, raw: Int64, jpeg: Int64, signature: String) {
        self.total = total; self.live = live; self.cache = cache; self.raw = raw; self.jpeg = jpeg; self.signature = signature
    }
}

/// Résultat de la lecture. Une valeur : on la prépare en tâche de fond, puis on l'installe d'un coup.
struct Lecture {
    var tous: [String] = []                 // du plus récent au plus ancien
    var parId: [String: PHAsset] = [:]
    var rang: [String: Int] = [:]
    var jours: [Int32] = []                 // mois × 100 + jour (0 : sans date), dans l'ordre de `tous`
    var annees: [Int32] = []
    var mois: [Mois] = []
    var moisDe: [String: String] = [:]
    var albums: [Album] = []
    var types: [TypeMedia] = []
    var dansAlbum: Set<String> = []
    var protegees: Set<String> = []         // jamais compressées
    var sansSuggestion: Set<String> = []    // jamais proposées à la suppression
    fileprivate(set) var resultat: PHFetchResult<PHAsset>?
    fileprivate(set) var contenus: [String: PHFetchResult<PHAsset>] = [:]
    fileprivate(set) var listes: [PHFetchResult<PHCollection>] = []

    static func lire(_ config: Config) -> Lecture {
        if Stockage.demo { return Demo.lecture() }
        var l = Lecture()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = [.typeUserLibrary]   // jamais les albums partagés
        options.includeHiddenAssets = false
        let r = PHAsset.fetchAssets(with: options)
        l.resultat = r
        l.lireElements(r)
        l.lireAlbums()
        l.proteger(config)
        return l
    }

    mutating func lireElements(_ r: PHFetchResult<PHAsset>) {
        var l: [PHAsset] = []
        l.reserveCapacity(r.count)
        r.enumerateObjects { a, _, _ in if a.mediaType == .image || a.mediaType == .video { l.append(a) } }
        lireElements(l)
    }

    mutating func lireElements(_ l: [PHAsset]) {
        tous = []; parId = [:]; rang = [:]; jours = []; annees = []; moisDe = [:]
        var groupes: [String: Mois] = [:], ordre: [String] = []
        let cal = Calendar.current
        tous.reserveCapacity(l.count)
        for a in l {
            let id = a.localIdentifier
            rang[id] = tous.count
            tous.append(id)
            parId[id] = a
            var an = 0, m = 1, j = 0
            if let d = a.creationDate {
                let c = cal.dateComponents([.year, .month, .day], from: d)
                an = c.year ?? 0; m = c.month ?? 1; j = c.day ?? 0
            }
            jours.append(j == 0 ? 0 : Int32(m * 100 + j))
            annees.append(Int32(an))
            let cle = "\(an)-\(m)"
            if groupes[cle] == nil { groupes[cle] = Mois(annee: an, mois: m, ids: []); ordre.append(cle) }
            groupes[cle]!.ids.append(id)
            moisDe[id] = cle
        }
        mois = ordre.compactMap { groupes[$0] }
    }

    private func membres(_ r: PHFetchResult<PHAsset>) -> [String] {
        var s: [String] = []
        r.enumerateObjects { a, _, _ in if parId[a.localIdentifier] != nil { s.append(a.localIdentifier) } }
        return s.sorted { (rang[$0] ?? 0) < (rang[$1] ?? 0) }
    }

    mutating func lireAlbums() {
        albums = []; types = []; contenus = [:]; listes = []
        func parcourir(_ liste: PHFetchResult<PHCollection>, _ chemin: String, _ l: inout Lecture) {
            l.listes.append(liste)
            for k in 0..<liste.count {
                let c = liste.object(at: k)
                let nom = c.localizedTitle ?? String(localized: "Untitled"), complet = chemin.isEmpty ? nom : "\(chemin) / \(nom)"
                if let a = c as? PHAssetCollection, a.assetCollectionType == .album, a.assetCollectionSubtype != .albumCloudShared {
                    let r = PHAsset.fetchAssets(in: a, options: nil)
                    l.contenus[a.localIdentifier] = r
                    l.albums.append(Album(id: a.localIdentifier, titre: complet, ids: l.membres(r), modifiable: a.canPerform(.addContent)))
                } else if let d = c as? PHCollectionList {
                    parcourir(PHCollection.fetchCollections(in: d, options: nil), complet, &l)
                }
            }
        }
        parcourir(PHCollectionList.fetchTopLevelUserCollections(with: nil), "", &self)
        for var t in TypeMedia.connus {
            guard let c = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: t.sousType, options: nil).firstObject else { continue }
            let r = PHAsset.fetchAssets(in: c, options: nil)
            contenus["t\(t.id)"] = r
            t.ids = membres(r)
            types.append(t)
        }
        finirAlbums()
    }

    private mutating func finirAlbums() {
        albums = albums.filter { !$0.ids.isEmpty || $0.modifiable }.sorted { $0.titre.localizedStandardCompare($1.titre) == .orderedAscending }
        dansAlbum = Set(albums.flatMap(\.ids))
    }

    mutating func proteger(_ config: Config) {
        protegees = []; sansSuggestion = []
        let uuids = Set(config.neverCompress ?? [])
        if !uuids.isEmpty { for id in tous where uuids.contains(String(id.prefix(36))) { protegees.insert(id) } }
        for d in config.neverCompressFolders ?? [] {
            for a in albums where a.titre == d || a.titre.hasPrefix(d + " / ") { protegees.formUnion(a.ids) }
        }
        sansSuggestion = protegees
        for n in config.neverSuggestAlbums ?? [] {
            for a in albums where a.nom == n || (n.hasSuffix("*") && a.nom.hasPrefix(n.dropLast())) { sansSuggestion.formUnion(a.ids) }
        }
    }

    enum Suite { case rien, faite, toutRelire }

    /// Applique un changement annoncé par Photos sans relire toute la photothèque, quand c'est possible :
    /// un favori ou un ajout à un album ne touche que ce qui a changé.
    mutating func appliquer(_ c: PHChange, _ config: Config) -> Suite {
        guard let r = resultat else { return .toutRelire }
        if listes.contains(where: { c.changeDetails(for: $0) != nil }) { return .toutRelire }
        var suite = Suite.rien
        if let d = c.changeDetails(for: r) {
            guard d.hasIncrementalChanges, d.removedObjects.isEmpty, d.insertedObjects.isEmpty, !d.hasMoves else { return .toutRelire }
            resultat = d.fetchResultAfterChanges
            for a in d.changedObjects where parId[a.localIdentifier] != nil { parId[a.localIdentifier] = a }
            if !d.changedObjects.isEmpty { suite = .faite }
        }
        for (cle, r) in contenus {
            guard let d = c.changeDetails(for: r) else { continue }
            contenus[cle] = d.fetchResultAfterChanges
            let ids = membres(d.fetchResultAfterChanges)
            if let i = albums.firstIndex(where: { $0.id == cle }) { albums[i].ids = ids }
            else if let i = types.firstIndex(where: { "t\($0.id)" == cle }) { types[i].ids = ids }
            suite = .faite
        }
        if suite == .faite { finirAlbums(); proteger(config) }
        return suite
    }
}
