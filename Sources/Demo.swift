// Demo: "Photo Sort.app" launched with --demo shows made-up pictures, without opening the library.
// Used to try the app, show it and check the screens. Nothing is written to Photos or to the real choices.
import AVFoundation
import CoreLocation
import Photos

final class DemoAsset: PHAsset, @unchecked Sendable {
    private var _id = "", _date = Date(), _video = false, _w = 4032, _h = 3024, _subtypes: PHAssetMediaSubtype = [], _duration = 0.0, _favorite = false
    private(set) var seed = 0, variant = 0
    private(set) var sizes = FileSizes()
    /// The characters drawn on this photo.
    private(set) var cast: [Int] = []

    static func make(_ n: Int, seed: Int, variant: Int, date: Date, video: Bool, portrait: Bool, subtypes: PHAssetMediaSubtype, favorite: Bool, sizes: FileSizes, cast: [Int] = []) -> DemoAsset {
        let e = DemoAsset()
        e._id = String(format: "DE300000-0000-0000-0000-%012d/L0/001", n)
        e._date = date; e._video = video; e._subtypes = subtypes; e._favorite = favorite
        (e._w, e._h) = video ? (3840, 2160) : portrait ? (3024, 4032) : (4032, 3024)
        e._duration = video ? Double(2 + seed % 90) : 0
        e.seed = seed; e.variant = variant; e.sizes = sizes; e.cast = cast
        return e
    }

    override var localIdentifier: String { _id }
    // PHAsset compares an internal identifier that a fake photo doesn't have: without this, the demo crashes
    override func isEqual(_ o: Any?) -> Bool { (o as? DemoAsset)?._id == _id }
    override var hash: Int { _id.hashValue }
    override var creationDate: Date? { _date }
    override var modificationDate: Date? { _date }
    override var mediaType: PHAssetMediaType { _video ? .video : .image }
    override var mediaSubtypes: PHAssetMediaSubtype { _subtypes }
    override var pixelWidth: Int { _w }
    override var pixelHeight: Int { _h }
    override var duration: TimeInterval { _duration }
    override var isFavorite: Bool { _favorite }
    override var isHidden: Bool { false }
    override var hasAdjustments: Bool { sizes.hiddenOriginal > 0 }
    override var location: CLLocation? { place.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) } }

    /// Made-up trips: a few cities, with every photo a little apart. Some photos have no place, others a place without a name.
    var place: (name: PlaceName?, latitude: Double, longitude: Double)? {
        let l: [(String?, String, Double, Double)] = [("Paris", "FR", 48.858, 2.294), ("Annecy", "FR", 45.899, 6.129), ("Lisbon", "PT", 38.711, -9.139), ("Paris", "FR", 48.886, 2.343), ("Kyoto", "JP", 35.012, 135.768),
                                                      ("Chamonix", "FR", 45.924, 6.870), ("Porto", "PT", 41.141, -8.611), ("New York", "US", 40.713, -74.006), (nil, "", 43.2, -30.5)]
        guard seed % 5 != 4 else { return nil }
        let p = l[seed % l.count], shift = Double(seed % 7) * 0.004 + Double(variant) * 0.0002
        return (p.0.map { PlaceName(city: $0, country: p.1) }, p.2 + shift, p.3 - shift)
    }

    var camera: CameraInfo {
        switch seed % 6 {
        case 0, 3: CameraInfo(make: "Apple", model: "iPhone 16 Pro", lens: "iPhone 16 Pro back triple camera 6.765mm f/1.78", focalLength: 24, aperture: 1.78, shutter: 1 / 120, iso: 80)
        case 1: CameraInfo(make: "Canon", model: "Canon EOS R6", lens: "RF35mm F1.8 MACRO IS STM", focalLength: 35, aperture: 1.8, shutter: 1 / 500, iso: 100)
        case 2: CameraInfo(make: "SONY", model: "ILCE-7M4", lens: "FE 24-70mm F2.8 GM II", focalLength: 52, aperture: 4, shutter: 1 / 250, iso: 400)
        case 4: CameraInfo(make: "Apple", model: "iPhone 8", lens: "iPhone 8 front camera 2.87mm f/2.2", focalLength: 32, aperture: 2.2)
        default: CameraInfo()
        }
    }

    var name: String { String(format: "IMG_%04d.%@", 1000 + seed * 4 + variant, _video ? "MOV" : "HEIC") }

    /// Where the face of character number `i` is, as Vision would report it.
    func faceBox(_ i: Int) -> FaceBox {
        let e = 1 / Double(cast.count + 1), h = 0.16, l = h * Double(_h) / Double(_w)
        return FaceBox(x: e * Double(i + 1) + Double(variant) * 0.01, y: 0.42 + 0.03 * Double((cast[i] + i) % 3), w: l, h: h, quality: 0.6 - 0.02 * Double(variant))
    }

    /// A simple face, always the same for the same person: skin, hair, top.
    private func drawCast(_ c: CGContext, _ L: Double, _ H: Double) {
        let skins: [(Double, Double, Double)] = [(0.98, 0.83, 0.71), (0.55, 0.36, 0.25), (0.89, 0.69, 0.53), (0.75, 0.53, 0.38), (0.97, 0.87, 0.78), (0.42, 0.27, 0.18)]
        let hair: [(Double, Double, Double)] = [(0.35, 0.2, 0.1), (0.08, 0.07, 0.07), (0.85, 0.65, 0.3), (0.15, 0.1, 0.08), (0.7, 0.3, 0.12), (0.2, 0.2, 0.22)]
        let tops: [(Double, Double, Double)] = [(0.85, 0.25, 0.3), (0.2, 0.5, 0.85), (0.2, 0.65, 0.45), (0.95, 0.7, 0.2), (0.5, 0.35, 0.8), (0.25, 0.3, 0.38)]
        func tint(_ t: (Double, Double, Double)) { c.setFillColor(CGColor(srgbRed: t.0, green: t.1, blue: t.2, alpha: 1)) }
        for (i, g) in cast.enumerated() {
            let v = faceBox(i), x = v.x * L, y = v.y * H, r = v.h * H / 2, k = g % 6
            tint(tops[k]); c.fillEllipse(in: CGRect(x: x - r * 1.9, y: y - r * 5.2, width: r * 3.8, height: r * 4.2)); c.fill(CGRect(x: x - r * 1.9, y: 0, width: r * 3.8, height: max(0, y - r * 3.1)))
            tint(skins[k]); c.fill(CGRect(x: x - r * 0.35, y: y - r * 1.5, width: r * 0.7, height: r))
            tint(hair[k]); c.fillEllipse(in: CGRect(x: x - r * 1.12, y: y - r * (g % 2 == 0 ? 1.5 : 0.5), width: r * 2.24, height: r * (g % 2 == 0 ? 2.75 : 1.75)))
            tint(skins[k]); c.fillEllipse(in: CGRect(x: x - r * 0.88, y: y - r * 1.05, width: r * 1.76, height: r * 1.95))
            tint((0.12, 0.1, 0.1)); for s in [-1.0, 1.0] { c.fillEllipse(in: CGRect(x: x + s * r * 0.36 - r * 0.09, y: y - r * 0.05, width: r * 0.18, height: r * 0.22)) }
            c.setStrokeColor(CGColor(srgbRed: 0.6, green: 0.2, blue: 0.2, alpha: 1)); c.setLineWidth(r * 0.09); c.setLineCap(.round)
            c.addArc(center: CGPoint(x: x, y: y - r * 0.35), radius: r * 0.34, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false); c.strokePath()
        }
    }

    /// A drawn landscape: same seed, same place; the variant shifts the frame a little.
    func image(_ maxSide: Int) -> CGImage? {
        let e = Double(maxSide) / Double(max(_w, _h)), l = max(1, Int(Double(_w) * min(1, e))), h = max(1, Int(Double(_h) * min(1, e)))
        guard let c = CGContext(data: nil, width: l, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var g = SeededGenerator(UInt64(seed) &* 7919 &+ 11)
        func x(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &g) }
        let L = Double(l), H = Double(h), t = x(0, 1), isNight = seed % 11 == 0
        func tint(_ t: Double, _ s: Double, _ v: Double) -> CGColor {
            let k = t.truncatingRemainder(dividingBy: 1) * 6, f = k - k.rounded(.down), p = v * (1 - s), q = v * (1 - s * f), r = v * (1 - s * (1 - f))
            let (a, b, d) = [(v, r, p), (q, v, p), (p, v, r), (p, q, v), (r, p, v), (v, p, q)][Int(k) % 6]
            return CGColor(srgbRed: a, green: b, blue: d, alpha: 1)
        }
        let v = isNight ? 0.12 : 1.0, drift = Double(variant) * 0.02 * L
        let sky = CGGradient(colorsSpace: nil, colors: [tint(0.05 + t * 0.1, 0.35, 0.95 * v), tint(0.55 + t * 0.1, 0.55, 0.8 * v)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: H * 0.35), end: CGPoint(x: 0, y: H), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let R = x(0.04, 0.09) * L, sx = x(0.2, 0.8) * L + drift, sy = x(0.62, 0.85) * H
        c.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.8, alpha: isNight ? 0.5 : 0.95))
        c.fillEllipse(in: CGRect(x: sx - R, y: sy - R, width: 2 * R, height: 2 * R))
        for k in 0..<4 {
            let database = 0.52 - Double(k) * 0.12, a = x(0.03, 0.1), f = x(1.5, 4), ph = x(0, 6)
            c.setFillColor(tint(0.55 - Double(k) * 0.07 + t * 0.08, 0.35 + Double(k) * 0.1, (0.62 - Double(k) * 0.13) * v))
            c.move(to: .zero)
            for i in 0...80 {
                let u = Double(i) / 80
                let y = database + a * sin(u * f * 3 + ph + Double(variant) * 0.05) + a * 0.35 * sin(u * f * 11 + ph * 2)
                c.addLine(to: CGPoint(x: u * L, y: y * H))
            }
            c.addLine(to: CGPoint(x: L, y: 0))
            c.fillPath()
        }
        for _ in 0..<26 {       // trees: some detail, to judge the sharpness
            let ax = x(0, 1) * L + drift, ay = x(0.02, 0.16) * H, ah = x(0.05, 0.14) * H
            c.setFillColor(tint(0.36 + t * 0.05, 0.6, 0.22 * v))
            c.move(to: CGPoint(x: ax - ah * 0.22, y: ay)); c.addLine(to: CGPoint(x: ax, y: ay + ah)); c.addLine(to: CGPoint(x: ax + ah * 0.22, y: ay)); c.fillPath()
        }
        drawCast(c, L, H)
        return c.makeImage()
    }

    /// A small made-up video: the landscape goes by. Without it, there would be nothing to play or to trim in the demo.
    func movie() async throws -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString).mov"), seconds = _video ? _duration : 2.8, isTall = _h > _w
        let (w, h) = isTall ? (360, 480) : _video ? (640, 360) : (480, 360), fps = 15
        guard let picture = image(max(w, h) * 5 / 4) else { throw CompressionError.message("demo") }
        let e = try AVAssetWriter(outputURL: f, fileType: .mov)
        let x = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: x, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        x.expectsMediaDataInRealTime = false
        e.add(x)
        guard e.startWriting() else { throw e.error ?? CompressionError.message("demo") }
        e.startSession(atSourceTime: .zero)
        let n = max(2, Int(seconds * Double(fps)))
        for k in 0..<n {
            while !x.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var b: CVPixelBuffer?
            guard let pool = a.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) == kCVReturnSuccess, let b else { continue }
            CVPixelBufferLockBaseAddress(b, [])
            if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                let t = Double(k) / Double(n - 1), L = Double(w) * 1.25, H = Double(h) * 1.25
                c.draw(picture, in: CGRect(x: -t * (L - Double(w)), y: -(1 - t) * (H - Double(h)), width: L, height: H))
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            a.append(b, withPresentationTime: CMTime(value: Int64(k), timescale: Int32(fps)))
        }
        x.markAsFinished()
        await e.finishWriting()
        return f
    }

    /// The faceprints of the characters: close for the same person, like real ones.
    func faces() -> [SeenFace] {
        cast.enumerated().map { i, g in
            var a = SeededGenerator(UInt64(g) &* 104_729 &+ 3), b = SeededGenerator(UInt64(seed * 16 + variant) &* 31 &+ UInt64(g))
            let v = (0..<FaceRecognition.dimension).map { _ in Float.random(in: -1...1, using: &a) + Float.random(in: -0.3...0.3, using: &b) }
            return SeenFace(photo: _id, box: faceBox(i), vector: FaceRecognition.normalized(v))
        }
    }
}

enum Demo {
    static func library() -> LibraryIndex {
        var l: [PHAsset] = [], g = SeededGenerator(5), n = 0
        let cal = Calendar.current, now = Date()
        for k in 0..<90 {
            let burstSize = k % 5 == 0 ? 3 + k % 4 : 1, video = k % 9 == 4
            // a few photos taken on a day like today
            let days = k % 15 == 0 ? 0 : Int.random(in: 20...1400, using: &g)
            let day = k % 15 == 0 ? cal.date(byAdding: .year, value: -(1 + k / 15), to: now)! : now.addingTimeInterval(-Double(days) * 86400)
            for v in 0..<(video ? 1 : burstSize) {
                n += 1
                let live = !video && k % 3 == 0, isEdited = k % 13 == 1, raw = k % 17 == 3
                var o = Int64.random(in: 18...62, using: &g) * 100_000 * (video ? 60 : 1)
                var f = FileSizes()
                if live { f.live = o * 2 / 5 }
                if isEdited { f.hiddenOriginal = o / 2; o += f.hiddenOriginal }
                if raw { f.raw = 25_000_000; f.jpeg = o; o += f.raw }
                f.total = o
                f.signature = "demo-\(n)"
                var subtypes: PHAssetMediaSubtype = []
                if live && k != 12 { subtypes.insert(.photoLive) }       // one is no longer Live, but still holds its motion
                if k % 10 == 7 { subtypes.insert(.photoDepthEffect) }
                if k % 14 == 5 && !video { subtypes.insert(.photoScreenshot) }
                l.append(DemoAsset.make(n, seed: k, variant: v, date: day.addingTimeInterval(Double(v) * 7), video: video, portrait: k % 4 == 1, subtypes: subtypes, favorite: k % 12 == 2, sizes: f, cast: video ? [] : [[], [0], [0, 1], [], [1], [0, 2, 3], [2], [], [0, 1, 2], [4], [], [3, 4], [0], [5]][k % 14]))
            }
        }
        l.sort { $0.creationDate! > $1.creationDate! }
        var r = LibraryIndex()
        r.readItems(l)
        let albumNames = ["Holidays / Alps", "Holidays / Lake", "Family", "Prints"]
        r.albums = albumNames.enumerated().map { i, t in Album(id: "demo-\(i)", title: t, ids: r.allIDs.enumerated().filter { $0.offset % 7 == i }.map(\.element)) }
        r.inAlbum = Set(r.albums.flatMap(\.ids))
        func type(_ s: PHAssetCollectionSubtype, _ ok: (PHAsset) -> Bool) {
            guard var t = MediaKind.all.first(where: { $0.subtype == s }) else { return }
            t.ids = r.allIDs.filter { ok(r.byID[$0]!) }
            r.types.append(t)
        }
        type(.smartAlbumFavorites) { $0.isFavorite }
        type(.smartAlbumLivePhotos) { $0.mediaSubtypes.contains(.photoLive) }
        type(.smartAlbumDepthEffect) { $0.mediaSubtypes.contains(.photoDepthEffect) }
        type(.smartAlbumScreenshots) { $0.mediaSubtypes.contains(.photoScreenshot) }
        return r
    }

    /// The same library, without the "deleted" items.
    static func without(_ ids: Set<String>, _ l: LibraryIndex) -> LibraryIndex {
        var r = l
        r.readItems(l.allIDs.filter { !ids.contains($0) }.compactMap { l.byID[$0] })
        r.albums = l.albums.map { a in var a = a; a.ids.removeAll { ids.contains($0) }; return a }
        r.types = l.types.map { t in var t = t; t.ids.removeAll { ids.contains($0) }; return t }
        return r
    }
}
