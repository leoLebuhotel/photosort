// Démonstration : « Photo Sort.app » lancée avec --demo montre des images inventées, sans ouvrir la photothèque.
// Sert à essayer l'app, à la montrer et à vérifier les écrans. Rien n'est écrit dans Photos ni dans les vrais choix.
import CoreLocation
import Photos

final class ElementDemo: PHAsset, @unchecked Sendable {
    private var _id = "", _date = Date(), _video = false, _l = 4032, _h = 3024, _genres: PHAssetMediaSubtype = [], _duree = 0.0, _favori = false
    private(set) var graine = 0, variante = 0
    private(set) var fiche = Fiche()
    /// Les personnages dessinés sur cette photo.
    private(set) var gens: [Int] = []

    static func creer(_ n: Int, graine: Int, variante: Int, date: Date, video: Bool, portrait: Bool, genres: PHAssetMediaSubtype, favori: Bool, fiche: Fiche, gens: [Int] = []) -> ElementDemo {
        let e = ElementDemo()
        e._id = String(format: "DE300000-0000-0000-0000-%012d/L0/001", n)
        e._date = date; e._video = video; e._genres = genres; e._favori = favori
        (e._l, e._h) = video ? (3840, 2160) : portrait ? (3024, 4032) : (4032, 3024)
        e._duree = video ? Double(2 + graine % 90) : 0
        e.graine = graine; e.variante = variante; e.fiche = fiche; e.gens = gens
        return e
    }

    override var localIdentifier: String { _id }
    // PHAsset compare un identifiant interne qu'une fausse photo n'a pas : sans ceci, la démonstration s'arrête net
    override func isEqual(_ o: Any?) -> Bool { (o as? ElementDemo)?._id == _id }
    override var hash: Int { _id.hashValue }
    override var creationDate: Date? { _date }
    override var modificationDate: Date? { _date }
    override var mediaType: PHAssetMediaType { _video ? .video : .image }
    override var mediaSubtypes: PHAssetMediaSubtype { _genres }
    override var pixelWidth: Int { _l }
    override var pixelHeight: Int { _h }
    override var duration: TimeInterval { _duree }
    override var isFavorite: Bool { _favori }
    override var isHidden: Bool { false }
    override var hasAdjustments: Bool { fiche.cache > 0 }
    override var location: CLLocation? { graine % 3 == 0 ? CLLocation(latitude: 48.8584, longitude: 2.2945) : nil }

    var nom: String { String(format: "IMG_%04d.%@", 1000 + graine * 4 + variante, _video ? "MOV" : "HEIC") }

    /// Où est le visage du personnage de rang `i`, comme le donnerait Vision.
    func visage(_ i: Int) -> Visage {
        let e = 1 / Double(gens.count + 1), h = 0.16, l = h * Double(_h) / Double(_l)
        return Visage(x: e * Double(i + 1) + Double(variante) * 0.01, y: 0.42 + 0.03 * Double((gens[i] + i) % 3), l: l, h: h, q: 0.6 - 0.02 * Double(variante))
    }

    /// Un visage simple, toujours pareil pour la même personne : peau, cheveux, haut.
    private func dessinerGens(_ c: CGContext, _ L: Double, _ H: Double) {
        let peaux: [(Double, Double, Double)] = [(0.98, 0.83, 0.71), (0.55, 0.36, 0.25), (0.89, 0.69, 0.53), (0.75, 0.53, 0.38), (0.97, 0.87, 0.78), (0.42, 0.27, 0.18)]
        let cheveux: [(Double, Double, Double)] = [(0.35, 0.2, 0.1), (0.08, 0.07, 0.07), (0.85, 0.65, 0.3), (0.15, 0.1, 0.08), (0.7, 0.3, 0.12), (0.2, 0.2, 0.22)]
        let hauts: [(Double, Double, Double)] = [(0.85, 0.25, 0.3), (0.2, 0.5, 0.85), (0.2, 0.65, 0.45), (0.95, 0.7, 0.2), (0.5, 0.35, 0.8), (0.25, 0.3, 0.38)]
        func teinte(_ t: (Double, Double, Double)) { c.setFillColor(CGColor(srgbRed: t.0, green: t.1, blue: t.2, alpha: 1)) }
        for (i, g) in gens.enumerated() {
            let v = visage(i), x = v.x * L, y = v.y * H, r = v.h * H / 2, k = g % 6
            teinte(hauts[k]); c.fillEllipse(in: CGRect(x: x - r * 1.9, y: y - r * 5.2, width: r * 3.8, height: r * 4.2)); c.fill(CGRect(x: x - r * 1.9, y: 0, width: r * 3.8, height: max(0, y - r * 3.1)))
            teinte(peaux[k]); c.fill(CGRect(x: x - r * 0.35, y: y - r * 1.5, width: r * 0.7, height: r))
            teinte(cheveux[k]); c.fillEllipse(in: CGRect(x: x - r * 1.12, y: y - r * (g % 2 == 0 ? 1.5 : 0.5), width: r * 2.24, height: r * (g % 2 == 0 ? 2.75 : 1.75)))
            teinte(peaux[k]); c.fillEllipse(in: CGRect(x: x - r * 0.88, y: y - r * 1.05, width: r * 1.76, height: r * 1.95))
            teinte((0.12, 0.1, 0.1)); for s in [-1.0, 1.0] { c.fillEllipse(in: CGRect(x: x + s * r * 0.36 - r * 0.09, y: y - r * 0.05, width: r * 0.18, height: r * 0.22)) }
            c.setStrokeColor(CGColor(srgbRed: 0.6, green: 0.2, blue: 0.2, alpha: 1)); c.setLineWidth(r * 0.09); c.setLineCap(.round)
            c.addArc(center: CGPoint(x: x, y: y - r * 0.35), radius: r * 0.34, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false); c.strokePath()
        }
    }

    /// Un paysage dessiné : même graine, même lieu ; la variante bouge un peu le cadre.
    func image(_ cote: Int) -> CGImage? {
        let e = Double(cote) / Double(max(_l, _h)), l = max(1, Int(Double(_l) * min(1, e))), h = max(1, Int(Double(_h) * min(1, e)))
        guard let c = CGContext(data: nil, width: l, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var g = SystemeFixe(UInt64(graine) &* 7919 &+ 11)
        func x(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &g) }
        let L = Double(l), H = Double(h), t = x(0, 1), nuit = graine % 11 == 0
        func teinte(_ t: Double, _ s: Double, _ v: Double) -> CGColor {
            let k = t.truncatingRemainder(dividingBy: 1) * 6, f = k - k.rounded(.down), p = v * (1 - s), q = v * (1 - s * f), r = v * (1 - s * (1 - f))
            let (a, b, d) = [(v, r, p), (q, v, p), (p, v, r), (p, q, v), (r, p, v), (v, p, q)][Int(k) % 6]
            return CGColor(srgbRed: a, green: b, blue: d, alpha: 1)
        }
        let v = nuit ? 0.12 : 1.0, glisse = Double(variante) * 0.02 * L
        let ciel = CGGradient(colorsSpace: nil, colors: [teinte(0.05 + t * 0.1, 0.35, 0.95 * v), teinte(0.55 + t * 0.1, 0.55, 0.8 * v)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(ciel, start: CGPoint(x: 0, y: H * 0.35), end: CGPoint(x: 0, y: H), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let R = x(0.04, 0.09) * L, sx = x(0.2, 0.8) * L + glisse, sy = x(0.62, 0.85) * H
        c.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.8, alpha: nuit ? 0.5 : 0.95))
        c.fillEllipse(in: CGRect(x: sx - R, y: sy - R, width: 2 * R, height: 2 * R))
        for k in 0..<4 {
            let base = 0.52 - Double(k) * 0.12, a = x(0.03, 0.1), f = x(1.5, 4), ph = x(0, 6)
            c.setFillColor(teinte(0.55 - Double(k) * 0.07 + t * 0.08, 0.35 + Double(k) * 0.1, (0.62 - Double(k) * 0.13) * v))
            c.move(to: .zero)
            for i in 0...80 {
                let u = Double(i) / 80
                let y = base + a * sin(u * f * 3 + ph + Double(variante) * 0.05) + a * 0.35 * sin(u * f * 11 + ph * 2)
                c.addLine(to: CGPoint(x: u * L, y: y * H))
            }
            c.addLine(to: CGPoint(x: L, y: 0))
            c.fillPath()
        }
        for _ in 0..<26 {       // des arbres : du détail, pour juger la netteté
            let ax = x(0, 1) * L + glisse, ay = x(0.02, 0.16) * H, ah = x(0.05, 0.14) * H
            c.setFillColor(teinte(0.36 + t * 0.05, 0.6, 0.22 * v))
            c.move(to: CGPoint(x: ax - ah * 0.22, y: ay)); c.addLine(to: CGPoint(x: ax, y: ay + ah)); c.addLine(to: CGPoint(x: ax + ah * 0.22, y: ay)); c.fillPath()
        }
        dessinerGens(c, L, H)
        return c.makeImage()
    }

    /// Les empreintes de visage des personnages : proches pour une même personne, comme les vraies.
    func visages() -> [VisageVu] {
        gens.enumerated().map { i, g in
            var a = SystemeFixe(UInt64(g) &* 104_729 &+ 3), b = SystemeFixe(UInt64(graine * 16 + variante) &* 31 &+ UInt64(g))
            let v = (0..<Reconnaissance.dimension).map { _ in Float.random(in: -1...1, using: &a) + Float.random(in: -0.3...0.3, using: &b) }
            return VisageVu(photo: _id, place: visage(i), v: Reconnaissance.norme(v))
        }
    }
}

enum Demo {
    static func lecture() -> Lecture {
        var l: [PHAsset] = [], g = SystemeFixe(5), n = 0
        let cal = Calendar.current, maintenant = Date()
        for k in 0..<90 {
            let serie = k % 5 == 0 ? 3 + k % 4 : 1, video = k % 9 == 4
            // quelques photos prises un jour comme aujourd'hui
            let jours = k % 15 == 0 ? 0 : Int.random(in: 20...1400, using: &g)
            let jour = k % 15 == 0 ? cal.date(byAdding: .year, value: -(1 + k / 15), to: maintenant)! : maintenant.addingTimeInterval(-Double(jours) * 86400)
            for v in 0..<(video ? 1 : serie) {
                n += 1
                let live = !video && k % 3 == 0, retouche = k % 13 == 1, raw = k % 17 == 3
                var o = Int64.random(in: 18...62, using: &g) * 100_000 * (video ? 60 : 1)
                var f = Fiche()
                if live { f.live = o * 2 / 5 }
                if retouche { f.cache = o / 2; o += f.cache }
                if raw { f.raw = 25_000_000; f.jpeg = o; o += f.raw }
                f.total = o
                f.signature = "demo-\(n)"
                var genres: PHAssetMediaSubtype = []
                if live { genres.insert(.photoLive) }
                if k % 10 == 7 { genres.insert(.photoDepthEffect) }
                if k % 14 == 5 && !video { genres.insert(.photoScreenshot) }
                l.append(ElementDemo.creer(n, graine: k, variante: v, date: jour.addingTimeInterval(Double(v) * 7), video: video, portrait: k % 4 == 1, genres: genres, favori: k % 12 == 2, fiche: f, gens: video ? [] : [[], [0], [0, 1], [], [1], [0, 2, 3], [2], [], [0, 1, 2], [4], [], [3, 4], [0], [5]][k % 14]))
            }
        }
        l.sort { $0.creationDate! > $1.creationDate! }
        var r = Lecture()
        r.lireElements(l)
        let noms = ["Holidays / Alps", "Holidays / Lake", "Family", "Prints"]
        r.albums = noms.enumerated().map { i, t in Album(id: "demo-\(i)", titre: t, ids: r.tous.enumerated().filter { $0.offset % 7 == i }.map(\.element)) }
        r.dansAlbum = Set(r.albums.flatMap(\.ids))
        func type(_ s: PHAssetCollectionSubtype, _ ok: (PHAsset) -> Bool) {
            guard var t = TypeMedia.connus.first(where: { $0.sousType == s }) else { return }
            t.ids = r.tous.filter { ok(r.parId[$0]!) }
            r.types.append(t)
        }
        type(.smartAlbumFavorites) { $0.isFavorite }
        type(.smartAlbumLivePhotos) { $0.mediaSubtypes.contains(.photoLive) }
        type(.smartAlbumDepthEffect) { $0.mediaSubtypes.contains(.photoDepthEffect) }
        type(.smartAlbumScreenshots) { $0.mediaSubtypes.contains(.photoScreenshot) }
        return r
    }

    /// La même photothèque, sans les éléments « supprimés ».
    static func sans(_ ids: Set<String>, _ l: Lecture) -> Lecture {
        var r = l
        r.lireElements(l.tous.filter { !ids.contains($0) }.compactMap { l.parId[$0] })
        r.albums = l.albums.map { a in var a = a; a.ids.removeAll { ids.contains($0) }; return a }
        r.types = l.types.map { t in var t = t; t.ids.removeAll { ids.contains($0) }; return t }
        return r
    }
}
