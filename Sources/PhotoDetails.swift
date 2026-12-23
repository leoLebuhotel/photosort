// What a photo is worth, and where it was taken: megapixels, camera, lens and place, shown above it while sorting.
// Photos already keeps all of this on the Mac, place names included, even for photos that are only on iCloud:
// nothing is downloaded or looked up online. Only opening a map loads its background, from Apple Maps.
import AVFoundation
import Contacts
import ImageIO
import MapKit
import Photos
import SwiftUI

struct CameraInfo: Equatable {
    var camera: String?
    var lens: String?
    var focalLength: Double?        // in mm, as on a 35 mm camera
    var aperture: Double?
    var shutter: Double?            // seconds
    var iso: Int?

    var isEmpty: Bool { self == CameraInfo() }

    /// `make`, `model`, `lens`: as written by the camera.
    init(make: String? = nil, model: String? = nil, lens: String? = nil, focalLength: Double? = nil, aperture: Double? = nil, shutter: Double? = nil, iso: Int? = nil) {
        func clean(_ s: String?) -> String? { s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\0"))) }.flatMap { $0.isEmpty ? nil : $0 } }
        let make = clean(make), model = clean(model)
        camera = model.map { m in
            // "NIKON CORPORATION" + "NIKON Z 6", "Canon" + "Canon EOS R6": the brand is already there. "SONY" + "ILCE-7M4": it isn't.
            guard let make, make != "Apple", let brand = make.split(separator: " ").first, !m.lowercased().hasPrefix(brand.lowercased()) else { return m }
            return "\(brand == brand.uppercased() && brand.count > 3 ? brand.capitalized : String(brand)) \(m)"
        } ?? make
        self.lens = clean(lens).flatMap { l in
            // "iPhone 16 Pro back triple camera 6.765mm f/1.78" only repeats the camera, the focal length and the aperture
            if l.contains("front") && l.contains("camera") { return String(localized: "Front camera") }
            return model.map { l.hasPrefix($0) } == true || l.contains("back camera") ? nil : l
        }
        func positive(_ x: Double?) -> Double? { x.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        self.focalLength = positive(focalLength); self.aperture = positive(aperture); self.shutter = positive(shutter)
        self.iso = iso.flatMap { $0 > 0 ? $0 : nil }
    }

    /// "24 mm ƒ/1.8"
    var optics: String? {
        let l = [focalLength.map { "\(Int($0.rounded())) mm" }, aperture.map { "ƒ/" + $0.formatted(.number.precision(.fractionLength(0...1)).locale(Format.locale)) }].compactMap { $0 }
        return l.isEmpty ? nil : l.joined(separator: " ")
    }

    /// "1/120 s · ISO 80"
    var exposure: String? {
        let l = [shutter.map { $0 < 0.4 ? "1/\(Int((1 / $0).rounded())) s" : $0.formatted(.number.precision(.fractionLength(0...1)).locale(Format.locale)) + " s" }, iso.map { "ISO \($0)" }].compactMap { $0 }
        return l.isEmpty ? nil : l.joined(separator: " · ")
    }
}

/// A city and its country, as Photos named them.
struct PlaceName: Hashable, Codable {
    var city: String?
    var country: String         // two letters, "FR"

    /// The country, in the language of the app.
    var countryName: String { Self.countryName(country) }
    static func countryName(_ code: String) -> String { Format.locale.localizedString(forRegionCode: code) ?? code }
    var title: String { [city, countryName].compactMap { $0 }.joined(separator: ", ") }
}

extension PhotosMetadata {
    /// Properties that Photos keeps for its own Info panel. They aren't documented, so each one is checked before it is read.
    private static func properties(_ name: String, _ a: PHAsset) -> NSObject? {
        guard PHAsset.instancesRespond(to: NSSelectorFromString(name)) else { return nil }
        let fetch = NSSelectorFromString("fetchPropertySetsIfNeeded")
        if a.responds(to: fetch) { a.perform(fetch) }
        return a.value(forKey: name) as? NSObject
    }

    private static func value(_ o: NSObject, _ key: String) -> Any? { o.responds(to: NSSelectorFromString(key)) ? o.value(forKey: key) : nil }

    /// Camera, lens and settings. Call it off the main thread.
    static func camera(_ a: PHAsset) -> CameraInfo {
        if let d = a as? DemoAsset { return d.camera }
        if let p = properties("photosInfoPanelExtendedProperties", a) {
            func number(_ k: String) -> Double? { (value(p, k) as? NSNumber)?.doubleValue }
            let c = CameraInfo(make: value(p, "cameraMake") as? String, model: value(p, "cameraModel") as? String, lens: value(p, "lensModel") as? String,
                               focalLength: number("focalLengthIn35mm") ?? number("focalLength"), aperture: number("aperture"), shutter: number("shutterSpeed"), iso: number("iso").map { Int($0) })
            if !c.isEmpty { return c }
        }
        return a.mediaType == .image ? cameraFromFile(a) : CameraInfo()
    }

    /// Otherwise, read from the file, if it is on this Mac.
    private static func cameraFromFile(_ a: PHAsset) -> CameraInfo {
        let o = PHImageRequestOptions()
        o.isSynchronous = true
        o.isNetworkAccessAllowed = false
        o.version = .original
        var c = CameraInfo()
        PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in if let s = d.flatMap({ CGImageSourceCreateWithData($0 as CFData, nil) }) { c = camera(s) } }
        return c
    }

    static func camera(_ s: CGImageSource) -> CameraInfo {
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any] else { return CameraInfo() }
        let t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], e = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func number(_ k: CFString) -> Double? { (e[k] as? NSNumber)?.doubleValue }
        return CameraInfo(make: t[kCGImagePropertyTIFFMake] as? String, model: t[kCGImagePropertyTIFFModel] as? String, lens: e[kCGImagePropertyExifLensModel] as? String,
                          focalLength: number(kCGImagePropertyExifFocalLenIn35mmFilm) ?? number(kCGImagePropertyExifFocalLength), aperture: number(kCGImagePropertyExifFNumber), shutter: number(kCGImagePropertyExifExposureTime),
                          iso: (e[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue)
    }

    /// City and country, as Photos already found them. nil if it hasn't yet. Call it off the main thread.
    static func place(_ a: PHAsset) -> PlaceName? {
        if let d = a as? DemoAsset { return d.place?.name }
        guard a.location != nil, let p = properties("photosOneUpProperties", a) else { return nil }
        if let d = value(p, "reverseLocationData") as? Data, let n = place(d) { return n }
        return (value(p, "_locationInfo") as? NSObject).flatMap(place)
    }

    /// Reads the place saved by Photos next to each photo.
    static func place(_ d: Data) -> PlaceName? {
        let read = NSSelectorFromString("infoFromPlistData:")
        guard !d.isEmpty, let c = NSClassFromString("PLRevGeoLocationInfo") as AnyObject?, c.responds(to: read) else { return nil }
        return (c.perform(read, with: d as NSData)?.takeUnretainedValue() as? NSObject).flatMap(place)
    }

    private static func place(_ o: NSObject) -> PlaceName? {
        let a = value(o, "postalAddress") as? CNPostalAddress
        guard let code = [a?.isoCountryCode, value(o, "countryCode") as? String].compactMap({ $0?.uppercased() }).first(where: { $0.count == 2 }) else { return nil }
        return PlaceName(city: a.flatMap { a in [a.city, a.subAdministrativeArea, a.state].first { !$0.isEmpty } }, country: code)
    }
}

extension Format {
    /// "12 MP", "0.9 MP"
    static func megapixels(_ a: PHAsset) -> String { megapixels(a.pixelWidth, a.pixelHeight) }
    static func megapixels(_ w: Int, _ h: Int) -> String {
        let n = Double(w * h) / 1_000_000
        return String(localized: "\(n.formatted(.number.precision(.fractionLength(0...(n < 2 ? 1 : 0))).locale(locale))) MP")
    }

    /// Photos in megapixels; videos as they are usually called.
    static func definition(_ a: PHAsset) -> String {
        guard a.mediaType == .video else { return megapixels(a) }
        let short = min(a.pixelWidth, a.pixelHeight), long = max(a.pixelWidth, a.pixelHeight)
        return long >= 7680 ? "8K" : long >= 3840 ? "4K" : "\(short)p"
    }

    /// "48.86° N, 2.29° E": two decimals, about a kilometer.
    static func coordinate(_ c: CLLocationCoordinate2D) -> String {
        func part(_ x: Double, _ plus: String, _ minus: String) -> String { "\(abs(x).formatted(.number.precision(.fractionLength(2)).locale(locale)))° \(x < 0 ? minus : plus)" }
        return part(c.latitude, String(localized: "N"), String(localized: "S")) + ", " + part(c.longitude, String(localized: "E"), String(localized: "W"))
    }
}

/// Loads the details of a photo off the main thread, and keeps the recent ones.
enum PhotoDetails {
    struct Found { var camera = CameraInfo(); var place: PlaceName? }
    private static let memo = Memo<Found>()

    static func known(_ a: PHAsset) -> Found? { memo.read(a.localIdentifier) }
    static func load(_ a: PHAsset) async -> Found {
        if let f = known(a) { return f }
        let f = await Task.detached(priority: .userInitiated) { autoreleasepool { Found(camera: PhotosMetadata.camera(a), place: PhotosMetadata.place(a)) } }.value
        memo.set(a.localIdentifier, f)
        return f
    }
}

/// Above the photo: is it a good one, what took it, and where.
struct DetailStrip: View {
    let asset: PHAsset
    /// Another key photo, not saved yet: its size is the one that counts.
    var picture: CGImage? = nil
    @State private var found: PhotoDetails.Found?

    var body: some View {
        let f = found ?? PhotoDetails.known(asset) ?? .init()
        // narrow window: the lens settings go first, then the lens
        ViewThatFits(in: .horizontal) {
            strip(f, [f.camera.lens, f.camera.optics])
            strip(f, [f.camera.lens])
            strip(f, [])
        }
        .task(id: asset.localIdentifier) {
            found = PhotoDetails.known(asset)
            let r = await PhotoDetails.load(asset)
            if !Task.isCancelled { found = r }
        }
    }

    private func strip(_ f: PhotoDetails.Found, _ more: [String?]) -> some View {
        HStack(spacing: 10) {
            if let picture { Label(Format.megapixels(picture.width, picture.height), systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold).foregroundStyle(.orange).help(Text(verbatim: Format.pixels(picture.width, picture.height))) }
            else { Text(Format.definition(asset)).fontWeight(.semibold).help("\(asset.pixelWidth) × \(asset.pixelHeight)") }
            if let c = f.camera.camera { Label(c, systemImage: "camera") }
            ForEach(Array(more.compactMap { $0 }.enumerated()), id: \.offset) { Text($0.element).foregroundStyle(.secondary) }
            if let l = asset.location { PlaceButton(coordinate: l.coordinate, name: f.place) }
        }
        .font(.callout).lineLimit(1).fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
    }
}

/// The place, or its coordinates when Photos has no name for it. A click shows it on a map.
struct PlaceButton: View {
    let coordinate: CLLocationCoordinate2D
    let name: PlaceName?
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: { Label(name?.title ?? Format.coordinate(coordinate), systemImage: "mappin.and.ellipse").foregroundStyle(.tint).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("Show on a map")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { PlaceMap(coordinate: coordinate, name: name) }
    }
}

/// A square of map around the photo.
struct PlaceMap: View {
    let coordinate: CLLocationCoordinate2D
    let name: PlaceName?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 6000, longitudinalMeters: 6000))) { Marker(name?.city ?? "", coordinate: coordinate) }
                .mapControls { MapZoomStepper(); MapScaleView() }
                .frame(width: 340, height: 340)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    if let name { Text(name.title).fontWeight(.medium) }
                    Text(Format.coordinate(coordinate)).font(.caption).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
                Spacer()
                if let u = Self.link(coordinate) { Link("Open in Maps", destination: u) }
            }
            .padding(12)
        }
        .frame(width: 340)
    }

    static func link(_ c: CLLocationCoordinate2D) -> URL? { URL(string: "maps://?ll=\(c.latitude),\(c.longitude)&q=\(c.latitude),\(c.longitude)") }
}
