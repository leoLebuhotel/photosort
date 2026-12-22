// Compression : photos en HEIC, vidéos en HEVC, sur le Mac (encodeur matériel d'Apple).
// Curseur : 100 = l'original intact, 0 = le plus compressé ; jamais plus lourd que l'original.
// Chaque résultat est relu avant d'être proposé : dimensions, métadonnées, profondeur des portraits, HDR, durée de chaque piste, toutes les images.
// Au moindre manque, l'élément est refusé et l'original reste.
import Accelerate
import AVFoundation
import CoreImage
import ImageIO
import Photos
import UniformTypeIdentifiers
import VideoToolbox

enum ErreurCompression: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(m) = self { return m }; return nil }
}

/// Un réglage de compression tout prêt.
struct Preset: Identifiable {
    let titre: String
    let detail: String
    let reglage: Reglage
    var id: String { titre }
}

/// Caractéristiques d'une vidéo, utiles pour le débit visé.
struct InfosVideo {
    var duree: Double
    var l: Int
    var h: Int
    var ips: Double
    var debit: Double          // kbit/s, tout compris
    var son: Bool
}

enum Compresseur {
    static let dossier: URL = {
        let d = Stockage.dossier.appendingPathComponent("compressed", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: - Estimations (sans rien télécharger)

    static func infosApprox(_ a: PHAsset, _ f: Fiche) -> InfosVideo {
        let duree = max(a.duration, 0.1)
        return InfosVideo(duree: duree, l: a.pixelWidth, h: a.pixelHeight, ips: a.mediaSubtypes.contains(.videoHighFrameRate) ? 120 : 30,
                          debit: Double(f.total - f.cache) * 8 / duree / 1000, son: true)
    }

    /// Débit vidéo visé en kbit/s : 4 Mbit/s au milieu du curseur en 1080p 30 images/s, multiplié par 5 tous les 50 crans.
    /// Jamais plus que l'original : à partir de la moitié de son débit, le curseur monte en douceur jusqu'à 94 %.
    static func debit(_ i: InfosVideo, _ q: Int, _ cote: Int) -> Double {
        let e = cote > 0 ? min(1, Double(cote) / Double(max(i.l, i.h, 1))) : 1
        let ref = 4000 * pow(Double(i.l * i.h) * e * e * min(i.ips, 240) / (1920 * 1080 * 30), 0.75)
        let libre = { (q: Double) in ref * pow(5, (q - 50) / 50) }
        let haut = 0.94 * max(i.debit - (i.son ? 160 : 0), 0.5 * i.debit) * pow(e * e, 0.75)
        if i.debit <= 0 || libre(100) <= haut { return libre(Double(q)) }
        let bas = min(haut, 0.55 * haut)
        var q0 = 50 + 50 * log(bas / ref) / log(5)
        if Double(q) <= q0 { return libre(Double(q)) }
        q0 = max(0, q0)
        return bas * pow(haut / bas, (Double(q) - q0) / (100 - q0))
    }

    static func estimerVideo(_ i: InfosVideo, _ q: Int, _ cote: Int) -> Int64 {
        Int64((debit(i, q, cote) * 1.03 + (i.son ? 160 : 0)) * i.duree * 125)
    }

    /// Ordre de grandeur pour une photo ; la taille exacte est mesurée dans le panneau.
    static func estimerPhoto(_ a: PHAsset, _ q: Int, _ cote: Int, octets: Int64) -> Int64 {
        let px = Double(a.pixelWidth * a.pixelHeight)
        let e = cote > 0 ? min(1, Double(cote) / Double(max(a.pixelWidth, a.pixelHeight, 1))) : 1
        let xs: [Double] = [0, 20, 40, 60, 80, 100], ys: [Double] = [0.18, 0.31, 0.54, 0.89, 1.2, 1.95]
        let k = min(4, Int(Double(q) / 20)), t = (Double(q) - xs[k]) / 20
        let bpp = ys[k] + (ys[k + 1] - ys[k]) * t
        return min(Int64(px * e * e * bpp / 8), Int64(Double(octets) * 0.92))
    }

    /// Taille prévue de l'élément entier, animation comprise.
    static func estimer(_ a: PHAsset, _ r: Reglage, _ f: Fiche) -> Int64 {
        if let g = r.garde { return f.raw > 0 && f.jpeg > 0 ? (g == .raw ? f.raw : f.jpeg) : f.total }
        if gardeRetouche(a, r) {
            let anime = r.sansLive == true ? 0 : f.animations
            if r.estIntact { return f.total - f.animations + anime }
            let i = f.octets(.photo), j = f.octets(.fullSizePhoto)
            return min(f.total, estimerPhoto(a, r.qualite, 0, octets: i) + estimerPhoto(a, r.qualite, 0, octets: j) + max(0, f.total - i - j - f.animations) + anime)
        }
        let live = r.sansLive == true ? 0 : f.live
        if r.estIntact { return f.total - f.cache - f.live + live }
        if a.mediaType == .video { return min(f.total, estimerVideo(infosApprox(a, f), r.qualite, r.cote)) }
        let image = f.jpeg > 0 ? f.jpeg : f.total - f.cache - f.live
        return min(f.total, estimerPhoto(a, r.qualite, r.cote, octets: image) + live)
    }

    /// La retouche reste-t-elle réglable ? L'original, l'image retouchée et les réglages sont alors gardés tous les trois.
    /// Toujours pour une Live Photo que l'on rend fixe, et pour un portrait : sinon son flou serait figé.
    static func gardeRetouche(_ a: PHAsset, _ r: Reglage) -> Bool {
        guard a.mediaType == .image, a.hasAdjustments, r.garde == nil else { return false }
        return r.estIntact ? r.sansLive == true : a.mediaSubtypes.contains(.photoDepthEffect)
    }

    /// Vidéos : quatre réglages, de la meilleure image à la plus légère. Côté 0 : la taille d'origine.
    static let reglagesVideo = [Reglage(qualite: 70, cote: 0), Reglage(qualite: 70, cote: 1920), Reglage(qualite: 60, cote: 0), Reglage(qualite: 60, cote: 1920)]

    static func titreVideo(_ r: Reglage) -> String { r.cote == 0 ? String(localized: "Original \(r.qualite)") : "\(r.cote >= 1920 ? "1080p" : "720p") \(r.qualite)" }

    /// Les réglages tout prêts, en un clic. Une vidéo déjà en 1080p ou moins ne garde que ceux à sa taille : les autres seraient les mêmes.
    static func presets(_ a: PHAsset) -> [Preset] {
        let grand = max(a.pixelWidth, a.pixelHeight)
        if a.mediaType == .video {
            return reglagesVideo.filter { $0.cote < grand }.map { r in
                let e = r.cote > 0 ? Double(r.cote) / Double(max(1, grand)) : 1
                return Preset(titre: titreVideo(r), detail: "\(Int((Double(a.pixelWidth) * e).rounded())) × \(Int((Double(a.pixelHeight) * e).rounded()))", reglage: r)
            }
        }
        return [Preset(titre: String(localized: "Best Quality"), detail: String(localized: "Every pixel"), reglage: Reglage(qualite: 85, cote: 0)),
                Preset(titre: String(localized: "Balanced"), detail: String(localized: "Every pixel"), reglage: Reglage(qualite: 70, cote: 0)),
                Preset(titre: String(localized: "Smallest"), detail: String(localized: "12 megapixels at most"), reglage: Reglage(qualite: 50, cote: 4032))]
    }

    /// Ce qui ne suivra pas, dit avant de valider.
    /// `style`, `appareil` : lus dans le fichier, une fois téléchargé.
    static func pertes(_ a: PHAsset, _ r: Reglage, _ f: Fiche, style: Bool = false, appareil: String? = nil) -> [String] {
        var l: [String] = []
        if let g = r.garde {
            l.append(g == .jpeg ? String(localized: "The RAW file (\(Format.taille(f.raw)))") : String(localized: "The JPEG file (\(Format.taille(f.jpeg)))"))
        } else if f.raw > 0 { l.append(String(localized: "The RAW file (\(Format.taille(f.raw)))")) }
        if f.cache > 0 && !gardeRetouche(a, r) { l.append(String(localized: "The version before editing, so the edit can't be undone")) }
        if (r.sansLive == true || r.garde != nil) && f.live > 0 { l.append(String(localized: "The Live Photo's motion and sound")) }
        if !r.estIntact && (style || r.sansStyle == true) && !gardeRetouche(a, r) { l.append(String(localized: "The Photographic Style, which stays as it looks now but can't be changed later")) }
        if !r.estIntact, let appareil { l.append(String(localized: "Technical notes only the camera maker can read (\(appareil))")) }
        if !PhotosRecent.ecritTextes { l.append(String(localized: "Captions and keywords typed in Photos")) }
        return l
    }

    static func nom(_ a: PHAsset) -> String {
        if let d = a as? ElementDemo { return d.nom }
        let r = PHAssetResource.assetResources(for: a)
        return (r.first { $0.type == .photo || $0.type == .video } ?? r.first)?.originalFilename ?? String(localized: "Item")
    }

    /// La qualité en mots, d'après la ressemblance mesurée avec l'original (SSIM, de 0 à 100).
    static func note(_ s: Double) -> (texte: String, niveau: Int) {
        switch s {
        case 97.5...: return (String(localized: "Identical to the eye"), 0)
        case 95.5...: return (String(localized: "Very good"), 0)
        case 92.5...: return (String(localized: "Good, slight loss"), 1)
        case 88...: return (String(localized: "Visible loss"), 2)
        default: return (String(localized: "Poor"), 2)
        }
    }

    static func estRaw(_ r: PHAssetResource) -> Bool { UTType(r.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false }

    /// Les deux fichiers d'une photo RAW + JPEG, quel que soit celui que Photos utilise comme original.
    struct PaireRaw {
        let raw: PHAssetResource
        let jpeg: PHAssetResource          // le plus souvent un JPEG, parfois un HEIF
    }

    static func paireRaw(_ a: PHAsset) -> PaireRaw? {
        guard a.mediaType == .image, !(a is ElementDemo) else { return nil }
        let res = PHAssetResource.assetResources(for: a).filter { $0.type == .photo || $0.type == .alternatePhoto }
        guard res.count == 2 else { return nil }
        // RAW reconnu par son type ; sinon (appareil trop récent pour macOS), c'est le fichier « alternatif »
        guard let raw = res.first(where: estRaw) ?? res.first(where: { $0.type == .alternatePhoto }),
              let jpeg = res.first(where: { $0 !== raw }), !estRaw(jpeg) else { return nil }
        return PaireRaw(raw: raw, jpeg: jpeg)
    }

    /// Recopie tel quel le fichier gardé d'une paire RAW + JPEG (téléchargé d'iCloud si besoin).
    static func extraire(_ a: PHAsset, _ g: Garde, avance: @escaping @Sendable (Double) -> Void) async throws -> (fichier: URL, nom: String) {
        guard let p = paireRaw(a) else { throw ErreurCompression.message(String(localized: "This is no longer a RAW + JPEG photo.")) }
        // les deux fichiers d'origine ignorent les retouches faites dans Photos : les garder les ferait perdre
        guard !a.hasAdjustments else { throw ErreurCompression.message(String(localized: "Edited in Photos: keeping one file would lose the edit.")) }
        let r = g == .raw ? p.raw : p.jpeg
        let ext = (r.originalFilename as NSString).pathExtension
        let f = dossier.appendingPathComponent("\(a.localIdentifier.prefix(36))-\(g.rawValue).\(ext.isEmpty ? (g == .raw ? "dng" : "jpg") : ext)")
        try? FileManager.default.removeItem(at: f)
        try await ecrire(r, f, avance: avance)
        return (f, r.originalFilename)
    }

    // MARK: - Fichiers d'origine (téléchargés d'iCloud si besoin)

    struct Sources {
        var principal: URL
        var anime: URL?
        var nom: String
        var octets: Int64
    }

    static func telecharger(_ a: PHAsset, avance: @escaping @Sendable (Double) -> Void) async throws -> Sources {
        let res = PHAssetResource.assetResources(for: a)
        func premier(_ t: [PHAssetResourceType]) -> PHAssetResource? { t.lazy.compactMap { t in res.first { $0.type == t } }.first }
        let video = a.mediaType == .video
        guard let p = premier(video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]) else { throw ErreurCompression.message(String(localized: "The original file wasn't found.")) }
        // retouche que Photos n'a pas enregistrée comme fichier (vitesse d'un ralenti, par exemple) : elle serait perdue
        if a.hasAdjustments && p.type != (video ? .fullSizeVideo : .fullSizePhoto) { throw ErreurCompression.message(String(localized: "Its edits couldn't be kept, so it was left untouched.")) }
        let nomOrigine = res.first { $0.type == (video ? .video : .photo) }?.originalFilename ?? p.originalFilename
        let anime = video ? nil : premier([.fullSizePairedVideo, .pairedVideo])
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let ext = (p.originalFilename as NSString).pathExtension.isEmpty ? (video ? "mov" : "heic") : (p.originalFilename as NSString).pathExtension
        let f = d.appendingPathComponent("source.\(ext)")
        try await ecrire(p, f) { avance($0 * (anime == nil ? 1 : 0.85)) }
        var fa: URL?
        if let anime {
            fa = d.appendingPathComponent("anime.mov")
            try await ecrire(anime, fa!) { avance(0.85 + $0 * 0.15) }
        }
        let octets = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? 0
        return Sources(principal: f, anime: fa, nom: nomOrigine, octets: octets)
    }

    private static func ecrire(_ r: PHAssetResource, _ f: URL, avance: @escaping @Sendable (Double) -> Void) async throws {
        let o = PHAssetResourceRequestOptions()
        o.isNetworkAccessAllowed = true
        o.progressHandler = { avance($0) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: r, toFile: f, options: o) { e in
                if let e { c.resume(throwing: e) } else { c.resume() }
            }
        }
    }

    /// Un fichier d'une photo retouchée, à remettre tel quel ou compressé.
    struct Piece: Codable, Equatable {
        let genre: Int              // PHAssetResourceType
        var fichier: URL
        var nom: String
    }

    /// Tous les fichiers d'une photo retouchée : original, image retouchée, réglages, et animations si on les garde.
    static func telechargerRetouche(_ a: PHAsset, sansLive: Bool, avance: @escaping @Sendable (Double) -> Void) async throws -> [Piece] {
        var genres: [PHAssetResourceType] = [.photo, .fullSizePhoto, .adjustmentData, .adjustmentBasePhoto]
        if !sansLive { genres += [.pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo] }
        let res = PHAssetResource.assetResources(for: a), l = genres.compactMap { g in res.first { $0.type == g } }
        guard [.photo, .fullSizePhoto, .adjustmentData].allSatisfy({ g in l.contains { $0.type == g } }), !res.contains(where: { $0.type == .alternatePhoto }) else {
            throw ErreurCompression.message(String(localized: "Its edits couldn't be kept, so it was left untouched."))
        }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var p: [Piece] = []
        do {
            for (k, r) in l.enumerated() {
                let ext = (r.originalFilename as NSString).pathExtension
                let f = d.appendingPathComponent("\(r.type.rawValue).\(ext.isEmpty ? "dat" : ext)")
                try await ecrire(r, f) { avance((Double(k) + $0) / Double(l.count)) }
                p.append(Piece(genre: r.type.rawValue, fichier: f, nom: r.originalFilename))
            }
        } catch { try? FileManager.default.removeItem(at: d); throw error }
        return p
    }

    static func nettoyer(_ s: Sources) {
        try? FileManager.default.removeItem(at: s.principal.deletingLastPathComponent())
    }

    // MARK: - Photos

    static func qualiteHeic(_ q: Int) -> Double { 0.12 + 0.0078 * Double(q) }

    /// Profondeur et masques, à recopier ; le HDR (carte de gain) suit avec kCGImageDestinationPreserveGainMap.
    private static let auxiliaires: [(String, CFString)] = [
        ("depth", kCGImageAuxiliaryDataTypeDepth), ("depth", kCGImageAuxiliaryDataTypeDisparity), ("portrait", kCGImageAuxiliaryDataTypePortraitEffectsMatte),
        ("skin", kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte), ("hair", kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte),
        ("teeth", kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte), ("glasses", kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte),
        ("sky", kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte),
    ]

    /// Ce que contient le fichier en plus de l'image.
    static func contenu(_ f: URL) -> Set<String> {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return [] }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        var r = Set(auxiliaires.filter { CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, $0.1) != nil }.map(\.0))
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, kCGImageAuxiliaryDataTypeHDRGainMap) != nil { r.insert("HDR") }
        if #available(macOS 15, *), CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, kCGImageAuxiliaryDataTypeISOGainMap) != nil { r.insert("HDR") }
        if aStyle(s) { r.insert("style") }
        return r
    }

    /// Style photographique réglable (iPhone 16 et plus récents). ImageIO sait qu'il est là, mais ne sait pas le recopier.
    private static func aStyle(_ s: CGImageSource) -> Bool {
        guard let p = CGImageSourceCopyProperties(s, nil) as? [CFString: Any], let c = p[kCGImagePropertyFileContentsDictionary] as? [CFString: Any],
              let images = c[kCGImagePropertyImages] as? [[CFString: Any]] else { return false }
        return images.contains { i in (i[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).contains { ($0[kCGImagePropertyAuxiliaryDataType] as? String ?? "").contains("photo:metadata:styles") } }
    }

    /// Marque de l'appareil, si le fichier contient des notes que seul son fabricant sait lire (jamais Apple : les siennes suivent).
    static func notesAppareil(_ f: URL) -> String? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any],
              let m = (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String, m != "Apple", !m.isEmpty,
              let d = try? Data(contentsOf: f, options: .mappedIfSafe), (CGImageSourceGetType(s) as String?) != nil else { return nil }
        // l'étiquette MakerNote (0x927C, type 7), dans un sens ou dans l'autre
        let debut = d.prefix(200_000)
        guard debut.range(of: Data([0x92, 0x7C, 0x00, 0x07])) != nil || debut.range(of: Data([0x7C, 0x92, 0x07, 0x00])) != nil else { return nil }
        return m.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Métadonnées

    /// Date, lieu, appareil, réglages, légende, mots-clés, personnes… : tout ce qu'ImageIO lit dans le fichier.
    static func metadonnees(_ f: URL) -> [String: String] {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return [:] }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        var r: [String: String] = [:]
        let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [String: Any] ?? [:]
        func texte(_ x: Any) -> String {
            if let n = x as? NSNumber { return String(format: "%.4g", n.doubleValue) }
            if let l = x as? [Any] { return l.map(texte).joined(separator: ",") }
            return String(describing: x).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (nom, d) in [("Exif", kCGImagePropertyExifDictionary), ("GPS", kCGImagePropertyGPSDictionary), ("TIFF", kCGImagePropertyTIFFDictionary),
                         ("IPTC", kCGImagePropertyIPTCDictionary), ("Apple", kCGImagePropertyMakerAppleDictionary)] {
            for (k, x) in p[d as String] as? [String: Any] ?? [:] { let t = texte(x); if !t.isEmpty { r["\(nom).\(k)"] = t } }
        }
        for md in [CGImageSourceCopyMetadataAtIndex(s, i, nil)].compactMap({ $0 }) + paquetsXMP(f) {
            CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { chemin, _ in r["XMP.\(chemin)"] = ""; return true }
        }
        return r
    }

    /// Les blocs XMP d'un JPEG, quand il y en a plusieurs : ImageIO ne lit que le dernier, et les réglages Lightroom sont souvent dans le premier.
    static func paquetsXMP(_ f: URL) -> [CGImageMetadata] {
        guard let d = try? Data(contentsOf: f, options: .mappedIfSafe), d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { return [] }
        let entete = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        var r: [CGImageMetadata] = [], p = 2
        while p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xDA {           // jusqu'au début de l'image
            let fin = p + 2 + (Int(d[p + 2]) << 8 | Int(d[p + 3]))
            guard fin > p + 3, fin <= d.count else { break }
            if d[p + 1] == 0xE1, d[(p + 4)..<fin].starts(with: entete), let m = CGImageMetadataCreateFromXMPData(d.subdata(in: (p + 4 + entete.count)..<fin) as CFData) { r.append(m) }
            p = fin
        }
        return r.count > 1 ? r : []
    }

    static func dimensions(_ f: URL) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any],
              let l = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (l, h)
    }

    /// Relit le résultat : même forme, tout ce qu'il y avait dans l'original, et une image qui s'ouvre.
    /// `accepte` : ce que la personne a vu et accepté de perdre.
    static func verifier(photo f: URL, original: URL, cote: Int, accepte: Set<String> = []) throws {
        guard let a = dimensions(original), let b = dimensions(f), vignette(f, 512) != nil else { throw ErreurCompression.message(String(localized: "The result can't be read.")) }
        let e = cote > 0 ? min(1, Double(cote) / Double(max(a.0, a.1))) : 1
        guard abs(Double(a.0) * e - Double(b.0)) <= 2, abs(Double(a.1) * e - Double(b.1)) <= 2 else { throw ErreurCompression.message(String(localized: "The result doesn't have the right size.")) }
        let perdu = contenu(original).subtracting(contenu(f)).subtracting(accepte)
        if perdu.contains("style") { throw ErreurCompression.message(String(localized: "Its Photographic Style could no longer be changed, so it was left untouched. To accept that, choose Compress again.")) }
        guard perdu.isEmpty else { throw ErreurCompression.message(String(localized: "Something would be lost (\(perdu.sorted().joined(separator: ", "))), so it was left untouched.")) }
        let infos = informationsPerdues(f, original).filter(essentielle) + change(metadonnees(original), metadonnees(f))
        guard infos.isEmpty else { throw ErreurCompression.message(String(localized: "Some information would be lost (\(infos.prefix(4).joined(separator: ", "))), so it was left untouched.")) }
    }

    static func vignette(_ f: URL, _ cote: Int = 100_000) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: cote,
        ] as CFDictionary)
    }

    /// Ressemblance (SSIM, 0 à 100) au centre des deux images, à la taille de l'original.
    static func ressemblance(_ a: CGImage, _ b: CGImage) -> Double {
        guard let x = Gris(a), let y = Gris(b, taille: (x.l, x.h)) else { return 0 }
        let l = min(2400, x.l), h = min(2400, x.h), ox = (x.l - l) / 2, oy = (x.h - h) / 2
        func centre(_ g: Gris) -> Gris {
            var o: [Float] = []
            o.reserveCapacity(l * h)
            for y in oy..<(oy + h) { let d = y * g.l + ox; o += g.p[d..<(d + l)] }
            return Gris(l: l, h: h, p: o)
        }
        let p = centre(x), q = centre(y)
        let mp = p.flou(1.5), mq = q.flou(1.5), pp = (p * p).flou(1.5), qq = (q * q).flou(1.5), pq = (p * q).flou(1.5)
        var s = 0.0
        for k in mp.p.indices {
            let u = Double(mp.p[k]), v = Double(mq.p[k])
            let vu = Double(pp.p[k]) - u * u, vv = Double(qq.p[k]) - v * v, c = Double(pq.p[k]) - u * v
            let haut = (2 * u * v + 6.5025) * (2 * c + 58.5225), bas = (u * u + v * v + 6.5025) * (vu + vv + 58.5225)
            s += haut / bas
        }
        return s / Double(mp.p.count) * 100
    }

    @discardableResult
    static func heic(_ src: URL, qualite: Double, cote: Int, sortie: URL, exif: [CFString: Any] = [:]) throws -> Int64 {
        guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw ErreurCompression.message(String(localized: "This photo can't be read.")) }
        // GIF animé, photo spatiale : une seule de ses images survivrait
        guard CGImageSourceGetCount(s) <= 1 else { throw ErreurCompression.message(String(localized: "It holds several pictures (animated or spatial), so it was left untouched.")) }
        guard let d = CGImageDestinationCreateWithURL(sortie as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw ErreurCompression.message(String(localized: "The file can't be written.")) }
        var o: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: qualite, kCGImageDestinationPreserveGainMap: true]
        if cote > 0 { o[kCGImageDestinationImageMaxPixelSize] = cote }
        if !exif.isEmpty { o[kCGImagePropertyExifDictionary] = exif }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        CGImageDestinationAddImageFromSource(d, s, i, o as CFDictionary)
        // la profondeur et les masques d'un portrait ne suivent pas tout seuls : sans eux, le flou n'est plus réglable
        for (_, t) in auxiliaires { if let x = CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, t) { CGImageDestinationAddAuxiliaryDataInfo(d, t, x) } }
        guard CGImageDestinationFinalize(d) else { throw ErreurCompression.message(String(localized: "The file can't be written.")) }
        return (try? FileManager.default.attributesOfItem(atPath: sortie.path)[.size] as? Int64) ?? 0
    }

    private static let plafonds = Memoire<Double>()

    /// Qualité HEIC la plus haute qui reste plus légère que l'original (haut du curseur, juste avant 100).
    static func plafond(_ src: URL, cote: Int, octets: Int64) throws -> Double {
        // déjà cherché pour ce fichier (panneau, puis compression) : jusqu'à six encodages évités
        let cle = "\(octets)-\(cote)-\(dimensions(src).map { "\($0.0)x\($0.1)" } ?? "")"
        if let x = plafonds.lire(cle) { return x }
        let but = Double(octets) * 0.92
        let essai = dossier.appendingPathComponent("plafond-\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: essai) }
        var a = 0.15, b = qualiteHeic(100)
        if Double(try heic(src, qualite: b, cote: cote, sortie: essai)) > but {
            for _ in 0..<5 {
                let m = (a + b) / 2
                if Double(try heic(src, qualite: m, cote: cote, sortie: essai)) > but { b = m } else { a = m }
            }
            b = a
        }
        plafonds.poser(cle, b)
        return b
    }

    /// Encode la photo ; renvoie sa taille.
    static func encoderPhoto(_ src: URL, q: Int, cote: Int, octets: Int64, sortie: URL, exif: [CFString: Any] = [:]) throws -> Int64 {
        let h = try plafond(src, cote: cote, octets: octets), bas = qualiteHeic(0)
        let qualite = h >= qualiteHeic(100) ? qualiteHeic(q) : bas + (max(h, bas) - bas) * Double(q) / 100
        try heic(src, qualite: qualite, cote: cote, sortie: sortie, exif: exif)
        try completer(sortie, avec: src)
        return Atelier.octets(sortie)
    }

    /// Ce que Photos sait et que le fichier ne dit pas : sans date ni fuseau, une photo d'été compressée en hiver s'afficherait une heure
    /// plus tôt ; sans son étiquette, une capture d'écran ne serait plus rangée avec les captures.
    static func exifManquant(_ f: URL, date: Date?, capture: Bool) -> [CFString: Any] {
        let m = metadonnees(f)
        var r: [CFString: Any] = [:]
        if m["Exif.DateTimeOriginal"] == nil, let date {
            r[kCGImagePropertyExifDateTimeOriginal] = ecrire(date, "yyyy:MM:dd HH:mm:ss")
            r[kCGImagePropertyExifOffsetTimeOriginal] = ecrire(date, "xxx")
        }
        if capture && m["Exif.UserComment"] == nil { r[kCGImagePropertyExifUserComment] = "Screenshot" }
        return r
    }

    /// À l'heure qu'il était ici ce jour-là, comme Photos l'affiche.
    private static func ecrire(_ d: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: d)
    }

    /// En encodant, ImageIO laisse de côté une partie des informations (réglages Lightroom, étiquettes, droits…) : on les remet, sans réencoder.
    static func completer(_ f: URL, avec src: URL) throws {
        guard !informationsPerdues(f, src).isEmpty, let o = CGImageSourceCreateWithURL(src as CFURL, nil), let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let avant = CGImageSourceCopyMetadataAtIndex(o, CGImageSourceGetPrimaryImageIndex(o), nil), let type = CGImageSourceGetType(s) else { return }
        let md = CGImageSourceCopyMetadataAtIndex(s, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        for bloc in [avant] + paquetsXMP(src) {
            CGImageMetadataEnumerateTagsUsingBlock(bloc, nil, nil) { chemin, tag in
                if CGImageMetadataCopyTagWithPath(md, nil, chemin) == nil, let e = CGImageMetadataTagCopyNamespace(tag), let p = CGImageMetadataTagCopyPrefix(tag) {
                    CGImageMetadataRegisterNamespaceForPrefix(md, e, p, nil)
                    CGImageMetadataSetTagWithPath(md, nil, chemin, tag)
                }
                return true
            }
        }
        let tmp = f.deletingLastPathComponent().appendingPathComponent("infos-" + f.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let d = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil),
              CGImageDestinationCopyImageSource(d, s, [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil),
              contenu(f).subtracting(contenu(tmp)).isEmpty, dimensions(tmp).map({ [$0.0, $0.1] }) == dimensions(f).map({ [$0.0, $0.1] }) else { return }     // mieux vaut l'image complète
        _ = try FileManager.default.replaceItemAt(f, withItemAt: tmp)
    }

    /// Ce que l'original dit et que le résultat ne dit plus (hors détails du format de fichier).
    static func informationsPerdues(_ f: URL, _ original: URL) -> [String] {
        let b = metadonnees(f)
        return metadonnees(original).keys.filter { b[$0] == nil && !techniques.contains($0) && !$0.hasPrefix("IPTC.Digital") }.sorted()
    }

    /// Propres au format du fichier, ou déjà dites ailleurs (la date IPTC est aussi dans Exif) : normal qu'elles changent en passant de JPEG à HEIC.
    private static let techniques: Set<String> = ["XMP.iio:hasIIM", "IPTC.DateCreated", "IPTC.TimeCreated", "XMP.dc:format", "XMP.tiff:_YCbCrPositioning", "TIFF.TileWidth", "TIFF.TileLength"]

    /// Sans celles-ci, le résultat est refusé : quand, où, avec quoi, par qui, ce que la personne a écrit, ses réglages Lightroom, et les visages notés dans le fichier.
    private static func essentielle(_ k: String) -> Bool {
        ["Exif.", "GPS.", "TIFF.", "IPTC.", "Apple.", "XMP.dc:", "XMP.crs:", "XMP.mwg-rs:", "XMP.xmp:Rating", "XMP.photoshop:", "XMP.Iptc4xmp"].contains { k.hasPrefix($0) } && !k.hasPrefix("XMP.photoshop:LabelColor")
    }

    /// Une date, un lieu ou un appareil qui aurait changé.
    private static func change(_ a: [String: String], _ b: [String: String]) -> [String] {
        ["Exif.DateTimeOriginal", "Exif.OffsetTimeOriginal", "Exif.SubsecTimeOriginal", "GPS.Latitude", "GPS.LatitudeRef", "GPS.Longitude", "GPS.LongitudeRef", "TIFF.Make", "TIFF.Model", "Exif.LensModel", "TIFF.Orientation", "Apple.17"]
            .filter { a[$0] != nil && a[$0] != b[$0] }
    }

    /// Identifiant qui relie la photo d'une Live Photo à sa vidéo.
    static func identifiantLive(_ f: URL) -> String? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let apple = p[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return nil }
        return apple["17"] as? String
    }

    // MARK: - Vidéos

    static func infos(_ f: URL) async throws -> InfosVideo {
        let a = AVURLAsset(url: f)
        guard let v = try await a.loadTracks(withMediaType: .video).first else { throw ErreurCompression.message(String(localized: "This video can't be read.")) }
        let (taille, t, ips) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let r = CGRect(origin: .zero, size: taille).applying(t)
        let duree = try await a.load(.duration).seconds
        let son = !(try await a.loadTracks(withMediaType: .audio)).isEmpty
        let octets = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? 0
        return InfosVideo(duree: duree, l: Int(abs(r.width)), h: Int(abs(r.height)), ips: Double(ips > 0 ? ips : 30),
                          debit: duree > 0 ? Double(octets) * 8 / duree / 1000 : 0, son: son)
    }

    private static let apac: FourCharCode = 0x61706163       // « apac », le son spatial d'Apple

    /// Encode en HEVC. `extrait` : quelques secondes seulement, sans le son (aperçu).
    static func encoderVideo(_ src: URL, q: Int, cote: Int, sortie: URL, extrait: CMTimeRange? = nil, date: Date? = nil,
                             avance: @escaping @Sendable (Double) -> Void, arret: @escaping @Sendable () -> Bool = { false }) async throws {
        try? FileManager.default.removeItem(at: sortie)
        let asset = AVURLAsset(url: src)
        let i = try await infos(src)
        guard let piste = try await asset.loadTracks(withMediaType: .video).first else { throw ErreurCompression.message(String(localized: "This video can't be read.")) }
        if try await piste.load(.mediaCharacteristics).contains(.containsStereoMultiviewVideo) { throw ErreurCompression.message(String(localized: "Spatial video: it would lose its depth, so it was left untouched.")) }
        let (taille, transformation, formats) = try await piste.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let fd = formats.first
        let ext = fd.flatMap { CMFormatDescriptionGetExtensions($0) as? [CFString: Any] } ?? [:]
        let transfert = ext[kCMFormatDescriptionExtension_TransferFunction] as? String
        let hdr = transfert == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) || transfert == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let dix = hdr || ((ext[kCMFormatDescriptionExtension_BitsPerComponent] as? Int) ?? 8) > 8

        let e = cote > 0 ? min(1, Double(cote) / Double(max(taille.width, taille.height))) : 1
        let W = Int(taille.width * e) / 2 * 2, H = Int(taille.height * e) / 2 * 2
        let kbps = debit(i, q, cote)

        let lecteur = try AVAssetReader(asset: asset)
        if let extrait { lecteur.timeRange = extrait }
        let pleine = ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool ?? false       // vidéos de certaines apps : les mêmes noirs et blancs
        let format = dix ? (pleine ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                         : (pleine ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let sortieV = AVAssetReaderTrackOutput(track: piste, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
        sortieV.alwaysCopiesSampleData = false
        lecteur.add(sortieV)

        let ecrivain = try AVAssetWriter(outputURL: sortie, fileType: .mov)
        ecrivain.shouldOptimizeForNetworkUse = true
        var couleurs: [String: Any] = [:]
        if let p = ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String { couleurs[AVVideoColorPrimariesKey] = p }
        if let t = transfert { couleurs[AVVideoTransferFunctionKey] = t }
        if let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String { couleurs[AVVideoYCbCrMatrixKey] = m }
        var reglages: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(kbps * 1000),
                AVVideoExpectedSourceFrameRateKey: Int(i.ips.rounded()),
                AVVideoProfileLevelKey: dix ? (kVTProfileLevel_HEVC_Main10_AutoLevel as String) : (kVTProfileLevel_HEVC_Main_AutoLevel as String),
                AVVideoAllowFrameReorderingKey: true,
            ] as [String: Any],
        ]
        if couleurs.count == 3 { reglages[AVVideoColorPropertiesKey] = couleurs }
        let entreeV = AVAssetWriterInput(mediaType: .video, outputSettings: reglages)
        entreeV.transform = transformation
        // la même horloge que l'original : arrondies, les heures d'images très proches se confondent et des images disparaissent
        entreeV.mediaTimeScale = try await piste.load(.naturalTimeScale)
        entreeV.expectsMediaDataInRealTime = false
        entreeV.metadata = try await piste.load(.metadata)        // l'objectif et son ouverture sont rangés dans la piste, pas dans le fichier
        guard ecrivain.canAdd(entreeV) else { throw ErreurCompression.message(String(localized: "This video can't be encoded.")) }
        ecrivain.add(entreeV)
        let adaptateur = e < 1 ? AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: entreeV, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]) : nil

        // son : recopié tel quel si c'est de l'AAC, sinon converti en AAC stéréo
        var sortieA: AVAssetReaderTrackOutput?, entreeA: AVAssetWriterInput?
        var entrees = [piste.trackID: entreeV]          // chaque piste de l'original et sa copie
        if extrait == nil {
            let pistes = try await asset.loadTracks(withMediaType: .audio)
            var aac: AVAssetTrack?
            for p in pistes {
                let f = try await p.load(.formatDescriptions).first
                if let f, CMFormatDescriptionGetMediaSubType(f) == kAudioFormatMPEG4AAC { aac = p; break }
            }
            if let p = aac ?? pistes.first {
                let f = try await p.load(.formatDescriptions).first
                if aac != nil {
                    sortieA = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                    entreeA = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: f)
                } else {
                    sortieA = AVAssetReaderTrackOutput(track: p, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000])
                    entreeA = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000, AVEncoderBitRateKey: 160_000])
                }
                entreeA!.expectsMediaDataInRealTime = false
                if lecteur.canAdd(sortieA!) && ecrivain.canAdd(entreeA!) { lecteur.add(sortieA!); ecrivain.add(entreeA!); entrees[p.trackID] = entreeA! } else { sortieA = nil; entreeA = nil }
            }
        }

        // les autres informations au fil de la vidéo (mouvement, visages, orientation…), recopiées telles quelles
        var suivis: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        if extrait == nil {
            // son spatial (iPhone 16 et plus récents) : une piste de plus, à côté de la stéréo
            for p in try await asset.loadTracks(withMediaType: .audio) {
                guard let f = try await p.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(f) == apac else { continue }
                let o = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                let x = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: f)
                x.expectsMediaDataInRealTime = false
                guard let entreeA, lecteur.canAdd(o), ecrivain.canAdd(x) else { throw ErreurCompression.message(String(localized: "Its spatial audio couldn't be kept, so it was left untouched.")) }
                x.marksOutputTrackAsEnabled = try await p.load(.isEnabled)
                entreeA.marksOutputTrackAsEnabled = !x.marksOutputTrackAsEnabled
                lecteur.add(o); ecrivain.add(x)
                entrees[p.trackID] = x
                let g = AVAssetWriterInputGroup(inputs: [entreeA, x], defaultInput: x.marksOutputTrackAsEnabled ? x : entreeA)
                if ecrivain.canAdd(g) { ecrivain.add(g) }
                suivis.append((o, x))
            }
            for t in [AVMediaType.timecode, .metadata] { for p in try await asset.loadTracks(withMediaType: t) {
                guard let f = try await p.load(.formatDescriptions).first else { continue }
                let o = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                let x = AVAssetWriterInput(mediaType: t, outputSettings: nil, sourceFormatHint: f)
                x.expectsMediaDataInRealTime = false
                x.marksOutputTrackAsEnabled = try await p.load(.isEnabled)
                guard lecteur.canAdd(o), ecrivain.canAdd(x) else { continue }
                lecteur.add(o); ecrivain.add(x)
                entrees[p.trackID] = x
                suivis.append((o, x))
            } }
            // les mêmes liens entre pistes : quelle information décrit quelle piste, quelle stéréo remplace le son spatial
            for p in try await asset.load(.tracks) {
                guard let x = entrees[p.trackID] else { continue }
                for lien in try await p.load(.availableTrackAssociationTypes) {
                    for cible in try await p.loadAssociatedTracks(ofType: lien) {
                        if let y = entrees[cible.trackID], x.canAddTrackAssociation(withTrackOf: y, type: lien.rawValue) { x.addTrackAssociation(withTrackOf: y, type: lien.rawValue) }
                    }
                }
            }
        }

        // date, lieu, appareil… repris de l'original
        var meta = try await asset.load(.metadata)
        if let date, !meta.contains(where: { $0.identifier == .quickTimeMetadataCreationDate }) {        // même raison que `exifManquant`
            let m = AVMutableMetadataItem()
            m.identifier = .quickTimeMetadataCreationDate
            m.value = ecrire(date, "yyyy-MM-dd'T'HH:mm:ssxx") as NSString
            m.dataType = kCMMetadataBaseDataType_UTF8 as String
            meta.append(m)
        }
        ecrivain.metadata = meta

        guard lecteur.startReading() else { throw lecteur.error ?? ErreurCompression.message(String(localized: "This video can't be read.")) }
        guard ecrivain.startWriting() else { throw ecrivain.error ?? ErreurCompression.message(String(localized: "This video can't be encoded.")) }
        let depart = extrait?.start ?? .zero
        ecrivain.startSession(atSourceTime: depart)
        let duree = (extrait?.duration ?? CMTime(seconds: i.duree, preferredTimescale: 600)).seconds

        var transfertSession: VTPixelTransferSession?
        if adaptateur != nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfertSession) }

        let images = Compteur()
        await withTaskGroup(of: Void.self) { g in
            for (o, x) in suivis {
                g.addTask {
                    await pomper(x) {
                        guard !arret(), let b = o.copyNextSampleBuffer() else { return false }
                        return x.append(b)
                    }
                }
            }
            g.addTask {
                await pomper(entreeV) {
                    if arret() { return false }
                    guard let b = sortieV.copyNextSampleBuffer() else { return false }
                    if CMSampleBufferGetNumSamples(b) > 0 { images.voir(CMSampleBufferGetPresentationTimeStamp(b).seconds) }
                    let t = CMSampleBufferGetPresentationTimeStamp(b)
                    if duree > 0 { avance(min(1, (t - depart).seconds / duree)) }
                    if let adaptateur, let transfertSession, let src = CMSampleBufferGetImageBuffer(b), let pool = adaptateur.pixelBufferPool {
                        var dst: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst)
                        guard let dst else { return false }
                        VTPixelTransferSessionTransferImage(transfertSession, from: src, to: dst)
                        CVBufferPropagateAttachments(src, dst)
                        return adaptateur.append(dst, withPresentationTime: t)
                    }
                    return entreeV.append(b)
                }
            }
            if let entreeA, let sortieA {
                g.addTask {
                    await pomper(entreeA) {
                        if arret() { return false }
                        guard let b = sortieA.copyNextSampleBuffer() else { return false }
                        return entreeA.append(b)
                    }
                }
            }
        }
        if arret() {
            lecteur.cancelReading(); ecrivain.cancelWriting()
            throw CancellationError()
        }
        if lecteur.status == .failed { ecrivain.cancelWriting(); throw lecteur.error ?? ErreurCompression.message(String(localized: "This video can't be read.")) }
        await ecrivain.finishWriting()
        if ecrivain.status != .completed { throw ecrivain.error ?? ErreurCompression.message(String(localized: "This video can't be encoded.")) }

        if extrait == nil {
            // l'encodeur inscrit l'heure de la compression ; certains logiciels ne lisent que cette date-là
            let prise = try await meta.first { $0.identifier == .quickTimeMetadataCreationDate }?.load(.dateValue)
            if let s = prise.map({ UInt64(max(0, $0.timeIntervalSince1970 + DatesVideo.depuis1904)) }) ?? DatesVideo.lire(src) { try DatesVideo.poser(s, dans: sortie) }
        }
        if extrait == nil { try await verifier(video: sortie, original: asset, images: images.valeur, son: entreeA != nil, arret: arret) }
    }

    /// Relit le résultat en entier : chaque piste a sa durée, et toutes les images se décodent.
    static func verifier(video f: URL, original: AVURLAsset, images: Int, son: Bool, arret: @escaping @Sendable () -> Bool = { false }) async throws {
        let n = AVURLAsset(url: f)
        for t in [AVMediaType.video, .audio] where t == .video || son {
            guard let a = try await original.loadTracks(withMediaType: t).first, let b = try await n.loadTracks(withMediaType: t).first else { throw ErreurCompression.message(String(localized: "The result is incomplete.")) }
            let da = try await a.load(.timeRange).duration.seconds, db = try await b.load(.timeRange).duration.seconds
            guard abs(da - db) <= max(0.3, 0.01 * da) else { throw ErreurCompression.message(String(localized: "The result is incomplete.")) }
        }
        let sons = try await original.loadTracks(withMediaType: .audio), gardes = try await n.loadTracks(withMediaType: .audio)
        for p in sons {
            guard let f = try await p.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(f) == apac else { continue }
            guard gardes.count >= 2 else { throw ErreurCompression.message(String(localized: "Its spatial audio couldn't be kept, so it was left untouched.")) }
        }
        // quand, où, avec quel appareil et quel objectif : la même règle que pour les photos
        let avant = try await informations(original), apres = try await informations(n)
        let perdues = avant.keys.filter { avant[$0] != apres[$0] }.sorted()
        guard perdues.isEmpty else { throw ErreurCompression.message(String(localized: "Some information would be lost (\(perdues.prefix(4).joined(separator: ", "))), so it was left untouched.")) }
        guard let p = try await n.loadTracks(withMediaType: .video).first else { return }
        let l = try AVAssetReader(asset: n)
        let o = AVAssetReaderTrackOutput(track: p, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        o.alwaysCopiesSampleData = false
        l.add(o)
        let lues: Int = await Task.detached(priority: .utility) {
            var k = 0
            guard l.startReading() else { return -1 }
            while !arret(), let b = o.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(b) != nil { k += 1 } }
            if arret() { l.cancelReading() }
            return l.status == .failed ? -1 : k
        }.value
        if arret() { throw CancellationError() }
        guard lues >= images - 1, lues > 0 else { throw ErreurCompression.message(String(localized: "The result is incomplete.")) }
    }

    /// Ce qu'une vidéo dit d'elle-même : date, lieu, appareil, logiciel, objectif, sens de l'image. Titre et légende peuvent être mis à jour : pas ici.
    static func informations(_ a: AVURLAsset) async throws -> [String: String] {
        var r: [String: String] = [:]
        let film: [AVMetadataIdentifier: String] = [.quickTimeMetadataCreationDate: "date", .quickTimeMetadataLocationISO6709: "location", .quickTimeUserDataLocationISO6709: "location",
                                                    .quickTimeMetadataMake: "camera", .quickTimeMetadataModel: "model", .quickTimeMetadataSoftware: "software"]
        for m in try await a.load(.metadata) { if let i = m.identifier, let nom = film[i], let v = try await m.load(.stringValue) { r[nom] = v } }
        guard let p = try await a.loadTracks(withMediaType: .video).first else { return r }
        for m in try await p.load(.metadata) { if let i = m.identifier?.rawValue, i.contains("lens"), let v = try await m.load(.stringValue) { r["lens" + (i.contains("model") ? "" : " " + i)] = v } }
        let t = try await p.load(.preferredTransform)
        r["orientation"] = "\(Int(t.a)) \(Int(t.b)) \(Int(t.c)) \(Int(t.d))"
        return r
    }

    /// Fait passer les images d'une piste dans l'encodeur, à son rythme.
    private static func pomper(_ entree: AVAssetWriterInput, _ suivant: @escaping () -> Bool) async {
        let file = DispatchQueue(label: "pompe-\(UUID().uuidString)")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let fini = Verrou()
            entree.requestMediaDataWhenReady(on: file) {
                while entree.isReadyForMoreMediaData && !fini.actif {
                    if !suivant() {
                        fini.actif = true
                        entree.markAsFinished()
                        c.resume()
                        return
                    }
                }
            }
        }
    }
}

/// Les dates internes d'un fichier MOV ou MP4 (film et pistes), en secondes depuis 1904. Écrites sur place, sans déplacer un octet.
enum DatesVideo {
    static let depuis1904: TimeInterval = 2_082_844_800

    /// La date du film ; 0 si l'original n'en a pas.
    static func lire(_ f: URL) -> UInt64? {
        guard let h = try? FileHandle(forReadingFrom: f), let (_, d) = try? moov(h), let c = champs(d).first else { return nil }
        return entier(d, c.place, c.octets)
    }

    static func poser(_ s: UInt64, dans f: URL) throws {
        let h = try FileHandle(forUpdating: f)
        defer { try? h.close() }
        guard let (debut, d) = try moov(h) else { return }
        for c in champs(d) where c.octets == 8 || s <= UInt64(UInt32.max) {
            let o = (0..<c.octets).map { UInt8(truncatingIfNeeded: s >> UInt64(8 * (c.octets - 1 - $0))) }
            try h.seek(toOffset: debut + UInt64(c.place))
            try h.write(contentsOf: Data(o + o))            // création, puis modification
        }
    }

    private static func entier(_ d: [UInt8], _ i: Int, _ n: Int) -> UInt64 { d[i..<i + n].reduce(0) { $0 << 8 | UInt64($1) } }

    /// Le bloc « moov », qui décrit le film, et sa place dans le fichier.
    private static func moov(_ h: FileHandle) throws -> (UInt64, [UInt8])? {
        let fin = try h.seekToEnd()
        var p: UInt64 = 0
        while p + 8 <= fin {
            try h.seek(toOffset: p)
            let e = [UInt8](try h.read(upToCount: 16) ?? Data())
            guard e.count >= 8 else { return nil }
            var t = entier(e, 0, 4), tete: UInt64 = 8
            if t == 1 { guard e.count == 16 else { return nil }; t = entier(e, 8, 8); tete = 16 } else if t == 0 { t = fin - p }
            guard t >= tete, t <= fin - p else { return nil }
            if e[4..<8].elementsEqual("moov".utf8) {
                guard t < 500_000_000 else { return nil }
                try h.seek(toOffset: p + tete)
                return (p + tete, [UInt8](try h.read(upToCount: Int(t - tete)) ?? Data()))
            }
            p += t
        }
        return nil
    }

    /// Où sont les dates : mvhd pour le film, tkhd et mdhd pour chaque piste.
    private static func champs(_ d: [UInt8]) -> [(place: Int, octets: Int)] {
        var r: [(place: Int, octets: Int)] = []
        func parcourir(_ a: Int, _ b: Int) {
            var p = a
            while p + 8 <= b {
                let t = Int(entier(d, p, 4)), nom = String(decoding: d[p + 4..<p + 8], as: UTF8.self)
                guard t >= 8, p + t <= b else { return }
                switch nom {
                case "trak", "mdia": parcourir(p + 8, p + t)
                case "mvhd", "tkhd", "mdhd": if t >= 32 { r.append((p + 12, d[p + 8] == 1 ? 8 : 4)) }
                default: break
                }
                p += t
            }
        }
        parcourir(0, d.count)
        return r
    }
}

/// Un drapeau partagé entre une tâche et l'écran.
final class Verrou: @unchecked Sendable {
    private let l = NSLock()
    private var v = false
    var actif: Bool {
        get { l.withLock { v } }
        set { l.withLock { v = newValue } }
    }
}

/// Compte les images que l'on peut voir : certaines vidéos en ont à moins de 3 millièmes de seconde l'une de l'autre, que
/// l'encodeur réunit sans que rien ne change à l'écran.
final class Compteur: @unchecked Sendable {
    private let l = NSLock()
    private var n = 0, derniere = -1.0
    var valeur: Int { l.withLock { n } }
    func voir(_ t: Double) { l.withLock { if n == 0 || abs(t - derniere) >= 0.003 { n += 1 }; derniere = t } }
}

final class Memoire<V>: @unchecked Sendable {
    private let l = NSLock()
    private var d: [String: V] = [:]
    func lire(_ k: String) -> V? { l.withLock { d[k] } }
    func poser(_ k: String, _ v: V) { l.withLock { d[k] = v } }
}
