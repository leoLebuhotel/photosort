// Compression : photos en HEIC, vidéos en HEVC, sur le Mac (encodeur matériel d'Apple).
// Curseur : 100 = l'original intact, 0 = le plus compressé ; jamais plus lourd que l'original.
// Chaque résultat est relu avant d'être proposé : dimensions, profondeur des portraits, HDR, durée de chaque piste, toutes les images.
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
        let live = r.sansLive == true ? 0 : f.live
        if r.estIntact { return f.total - f.cache - f.live + live }
        if a.mediaType == .video { return min(f.total, estimerVideo(infosApprox(a, f), r.qualite, r.cote)) }
        let image = f.jpeg > 0 ? f.jpeg : f.total - f.cache - f.live
        return min(f.total, estimerPhoto(a, r.qualite, r.cote, octets: image) + live)
    }

    /// Les réglages tout prêts, en un clic. Par défaut, on ne baisse pas la qualité d'une vidéo 1080p ou moins ;
    /// un réglage de l'app (« Offer compression for 1080p videos ») le permet.
    static func presets(_ a: PHAsset, petites: Bool = UserDefaults.standard.bool(forKey: "compresser1080")) -> [Preset] {
        let grand = max(a.pixelWidth, a.pixelHeight), petit = min(a.pixelWidth, a.pixelHeight)
        if a.mediaType == .video {
            let nom = grand >= 3840 ? "4K" : "\(petit)p"
            if grand <= 1920 {
                return petites ? [Preset(titre: String(localized: "Balanced"), detail: nom, reglage: Reglage(qualite: 60, cote: 0)),
                                  Preset(titre: String(localized: "Smallest"), detail: nom, reglage: Reglage(qualite: 40, cote: 0))] : []
            }
            return [Preset(titre: String(localized: "Best Quality"), detail: nom, reglage: Reglage(qualite: 50, cote: 0)),
                    Preset(titre: String(localized: "Balanced"), detail: "1080p", reglage: Reglage(qualite: 75, cote: 1920)),
                    Preset(titre: String(localized: "Smallest"), detail: "1080p", reglage: Reglage(qualite: 50, cote: 1920))]
        }
        return [Preset(titre: String(localized: "Best Quality"), detail: String(localized: "Every pixel"), reglage: Reglage(qualite: 85, cote: 0)),
                Preset(titre: String(localized: "Balanced"), detail: String(localized: "Every pixel"), reglage: Reglage(qualite: 70, cote: 0)),
                Preset(titre: String(localized: "Smallest"), detail: String(localized: "12 megapixels at most"), reglage: Reglage(qualite: 50, cote: 4032))]
    }

    /// Ce qui ne suivra pas, dit avant de valider.
    static func pertes(_ a: PHAsset, _ r: Reglage, _ f: Fiche) -> [String] {
        var l: [String] = []
        if let g = r.garde {
            l.append(g == .jpeg ? String(localized: "The RAW file (\(Format.taille(f.raw)))") : String(localized: "The JPEG file (\(Format.taille(f.jpeg)))"))
        } else if f.raw > 0 { l.append(String(localized: "The RAW file (\(Format.taille(f.raw)))")) }
        if f.cache > 0 { l.append(String(localized: "The version before editing, so the edit can't be undone")) }
        if r.sansLive == true && f.live > 0 { l.append(String(localized: "The Live Photo's motion and sound")) }
        if a.mediaType == .video && !r.estIntact { l.append(String(localized: "Spatial audio, which becomes stereo")) }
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
        return r
    }

    static func dimensions(_ f: URL) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any],
              let l = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (l, h)
    }

    /// Relit le résultat : même forme, tout ce qu'il y avait dans l'original, et une image qui s'ouvre.
    static func verifier(photo f: URL, original: URL, cote: Int) throws {
        guard let a = dimensions(original), let b = dimensions(f), vignette(f, 512) != nil else { throw ErreurCompression.message(String(localized: "The result can't be read.")) }
        let e = cote > 0 ? min(1, Double(cote) / Double(max(a.0, a.1))) : 1
        guard abs(Double(a.0) * e - Double(b.0)) <= 2, abs(Double(a.1) * e - Double(b.1)) <= 2 else { throw ErreurCompression.message(String(localized: "The result doesn't have the right size.")) }
        let perdu = contenu(original).subtracting(contenu(f))
        guard perdu.isEmpty else { throw ErreurCompression.message(String(localized: "Something would be lost (\(perdu.sorted().joined(separator: ", "))), so it was left untouched.")) }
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
    static func heic(_ src: URL, qualite: Double, cote: Int, sortie: URL) throws -> Int64 {
        guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw ErreurCompression.message(String(localized: "This photo can't be read.")) }
        guard let d = CGImageDestinationCreateWithURL(sortie as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw ErreurCompression.message(String(localized: "The file can't be written.")) }
        var o: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: qualite, kCGImageDestinationPreserveGainMap: true]
        if cote > 0 { o[kCGImageDestinationImageMaxPixelSize] = cote }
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
    static func encoderPhoto(_ src: URL, q: Int, cote: Int, octets: Int64, sortie: URL) throws -> Int64 {
        let h = try plafond(src, cote: cote, octets: octets), bas = qualiteHeic(0)
        let qualite = h >= qualiteHeic(100) ? qualiteHeic(q) : bas + (max(h, bas) - bas) * Double(q) / 100
        return try heic(src, qualite: qualite, cote: cote, sortie: sortie)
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

    /// Encode en HEVC. `extrait` : quelques secondes seulement, sans le son (aperçu).
    static func encoderVideo(_ src: URL, q: Int, cote: Int, sortie: URL, extrait: CMTimeRange? = nil,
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
        let format = dix ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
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
        guard ecrivain.canAdd(entreeV) else { throw ErreurCompression.message(String(localized: "This video can't be encoded.")) }
        ecrivain.add(entreeV)
        let adaptateur = e < 1 ? AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: entreeV, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]) : nil

        // son : recopié tel quel si c'est de l'AAC, sinon converti en AAC stéréo
        var sortieA: AVAssetReaderTrackOutput?, entreeA: AVAssetWriterInput?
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
                if lecteur.canAdd(sortieA!) && ecrivain.canAdd(entreeA!) { lecteur.add(sortieA!); ecrivain.add(entreeA!) } else { sortieA = nil; entreeA = nil }
            }
        }

        // les autres informations au fil de la vidéo (mouvement, visages, orientation…), recopiées telles quelles
        var suivis: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        if extrait == nil {
            for p in try await asset.loadTracks(withMediaType: .metadata) {
                guard let f = try await p.load(.formatDescriptions).first else { continue }
                let o = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                let x = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: f)
                x.expectsMediaDataInRealTime = false
                guard lecteur.canAdd(o), ecrivain.canAdd(x) else { continue }
                let lien = AVAssetTrack.AssociationType.metadataReferent.rawValue
                if x.canAddTrackAssociation(withTrackOf: entreeV, type: lien) { x.addTrackAssociation(withTrackOf: entreeV, type: lien) }
                lecteur.add(o); ecrivain.add(x)
                suivis.append((o, x))
            }
        }

        // date, lieu, appareil… repris de l'original
        ecrivain.metadata = try await asset.load(.metadata)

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
