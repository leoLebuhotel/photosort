// Compression: photos to HEIC, videos to HEVC, on the Mac (Apple's hardware encoder).
// Slider: 100 = the untouched original, 0 = the most compressed; never heavier than the original.
// Every result is read back before it is offered: dimensions, metadata, portrait depth, HDR, length of each track, every frame.
// If anything is missing, the item is refused and the original stays.
import Accelerate
import AVFoundation
import CoreImage
import ImageIO
import Photos
import UniformTypeIdentifiers
import VideoToolbox

enum CompressionError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(m) = self { return m }; return nil }
}

/// A ready-made compression setting.
struct Preset: Identifiable {
    let title: String
    let detail: String
    let setting: CompressionSetting
    var id: String { title }
}

/// What is known about a video, to work out the target bitrate.
struct VideoInfo {
    var duration: Double
    var w: Int
    var h: Int
    var fps: Double
    var bitrate: Double          // kbit/s, everything included
    var sound: Bool
}

enum Compressor {
    static let folder: URL = {
        let d = Storage.folder.appendingPathComponent("compressed", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: - Estimates (without downloading anything)

    static func approximateInfo(_ a: PHAsset, _ f: FileSizes) -> VideoInfo {
        let duration = max(a.duration, 0.1)
        return VideoInfo(duration: duration, w: a.pixelWidth, h: a.pixelHeight, fps: a.mediaSubtypes.contains(.videoHighFrameRate) ? 120 : 30,
                          bitrate: Double(f.total - f.hiddenOriginal) * 8 / duration / 1000, sound: true)
    }

    /// Target video bitrate in kbit/s: 4 Mbit/s in the middle of the slider for 1080p at 30 fps, multiplied by 5 every 50 steps.
    /// Never above the original: from half of its bitrate, the slider climbs gently up to 94%.
    static func bitrate(_ i: VideoInfo, _ q: Int, _ maxSide: Int) -> Double {
        let e = maxSide > 0 ? min(1, Double(maxSide) / Double(max(i.w, i.h, 1))) : 1
        let ref = 4000 * pow(Double(i.w * i.h) * e * e * min(i.fps, 240) / (1920 * 1080 * 30), 0.75)
        let unbounded = { (q: Double) in ref * pow(5, (q - 50) / 50) }
        let high = 0.94 * max(i.bitrate - (i.sound ? 160 : 0), 0.5 * i.bitrate) * pow(e * e, 0.75)
        if i.bitrate <= 0 || unbounded(100) <= high { return unbounded(Double(q)) }
        let low = min(high, 0.55 * high)
        var q0 = 50 + 50 * log(low / ref) / log(5)
        if Double(q) <= q0 { return unbounded(Double(q)) }
        q0 = max(0, q0)
        return low * pow(high / low, (Double(q) - q0) / (100 - q0))
    }

    static func estimateVideo(_ i: VideoInfo, _ q: Int, _ maxSide: Int) -> Int64 {
        Int64((bitrate(i, q, maxSide) * 1.03 + (i.sound ? 160 : 0)) * i.duration * 125)
    }

    /// Rough figure for a photo; the exact size is measured in the panel.
    static func estimatePhoto(_ a: PHAsset, _ q: Int, _ maxSide: Int, bytes: Int64) -> Int64 {
        let px = Double(a.pixelWidth * a.pixelHeight)
        let e = maxSide > 0 ? min(1, Double(maxSide) / Double(max(a.pixelWidth, a.pixelHeight, 1))) : 1
        let xs: [Double] = [0, 20, 40, 60, 80, 100], ys: [Double] = [0.18, 0.31, 0.54, 0.89, 1.2, 1.95]
        let k = min(4, Int(Double(q) / 20)), t = (Double(q) - xs[k]) / 20
        let bpp = ys[k] + (ys[k + 1] - ys[k]) * t
        return min(Int64(px * e * e * bpp / 8), Int64(Double(bytes) * 0.92))
    }

    /// Expected size of the whole item, motion included.
    static func estimate(_ a: PHAsset, _ r: CompressionSetting, _ f: FileSizes) -> Int64 {
        if let g = r.keptFile { return f.raw > 0 && f.jpeg > 0 ? (g == .raw ? f.raw : f.jpeg) : f.total }
        if keepsEdit(a, r) {
            let motion = r.removesMotion == true ? 0 : f.motions
            if r.isUntouched { return f.total - f.motions + motion }
            let i = f.bytes(.photo), j = f.bytes(.fullSizePhoto)
            return min(f.total, estimatePhoto(a, r.quality, 0, bytes: i) + estimatePhoto(a, r.quality, 0, bytes: j) + max(0, f.total - i - j - f.motions) + motion)
        }
        let shown = f.total - f.hiddenOriginal
        if a.mediaType == .video, let t = r.trim {
            // the part that stays, with the bitrate it really has
            let part = Int64(Double(shown) * t.share)
            if r.isUntouched { return part }
            var i = approximateInfo(a, f)
            i.bitrate *= t.share * i.duration / max(0.1, t.duration)
            i.duration = t.duration
            return min(part, estimateVideo(i, r.quality, r.maxSide))
        }
        let live = r.removesMotion == true ? 0 : f.live
        if r.keyTime != nil { return min(shown - f.live, keyPhotoBytes) + live }
        if r.isUntouched { return shown - f.live + live }
        if a.mediaType == .video { return min(f.total, estimateVideo(approximateInfo(a, f), r.quality, r.maxSide)) }
        let image = f.jpeg > 0 ? f.jpeg : f.total - f.hiddenOriginal - f.live
        return min(f.total, estimatePhoto(a, r.quality, r.maxSide, bytes: image) + live)
    }

    /// Can the edit still be changed? If so, the original, the edited picture and the adjustments are all kept.
    /// Always for a Live Photo made still, and for a portrait: otherwise its blur would be frozen.
    static func keepsEdit(_ a: PHAsset, _ r: CompressionSetting) -> Bool {
        guard a.mediaType == .image, a.hasAdjustments, r.keptFile == nil else { return false }
        return r.isUntouched ? r.removesMotion == true : a.mediaSubtypes.contains(.photoDepthEffect)
    }

    /// Is the picture of this edit taken from the motion: another key photo, a long exposure? Photos keeps the original still, and a time in the
    /// video. Without the video, it would draw the edit again from the original still: not the picture the person chose.
    /// An edit made in Photos that can't be read counts too. One made in another app never does: Photos keeps its picture as it is.
    static func drawsFromMotion(_ adjustments: URL) -> Bool {
        guard let p = NSDictionary(contentsOf: adjustments), let format = p["adjustmentFormatIdentifier"] as? String else { return true }
        guard format == "com.apple.photo" else { return false }
        guard let d = p["adjustmentData"] as? NSData, let j = try? JSONSerialization.jsonObject(with: d.decompressed(using: .zlib) as Data) as? [String: Any],
              let l = j["adjustments"] as? [[String: Any]] else { return true }
        return l.contains { ["LivePhotoKeyFrame", "AutoLoop"].contains($0["identifier"] as? String) }
    }

    /// The same, for an item in Photos. Only its adjustments are downloaded: a few hundred bytes.
    static func drawsFromMotion(_ a: PHAsset) async throws -> Bool {
        // the files, not what Photos calls it: a photo can still hold a motion that is no longer shown
        guard !(a is DemoAsset), a.hasAdjustments, case let l = PHAssetResource.assetResources(for: a), l.contains(where: { $0.type == .pairedVideo }), let r = l.first(where: { $0.type == .adjustmentData }) else { return false }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: f) }
        try await write(r, f) { _ in }
        return drawsFromMotion(f)
    }

    /// Only videos. Slo-mo, cinematic and spatial ones are never trimmed: what makes them special is stored apart, along the whole video.
    static func canTrim(_ a: PHAsset) -> Bool {
        a.mediaType == .video && a.duration > 0.3 && a.mediaSubtypes.isDisjoint(with: [.videoHighFrameRate, .videoCinematic, .spatialMedia])
    }

    /// Videos: four settings, from the best picture to the lightest. Side 0: the original size.
    static let videoPresets = [CompressionSetting(quality: 70, maxSide: 0), CompressionSetting(quality: 70, maxSide: 1920), CompressionSetting(quality: 60, maxSide: 0), CompressionSetting(quality: 60, maxSide: 1920)]

    static func videoTitle(_ r: CompressionSetting) -> String { r.maxSide == 0 ? String(localized: "Original \(r.quality)") : "\(r.maxSide >= 1920 ? "1080p" : "720p") \(r.quality)" }

    /// The ready-made settings, one click away. A video already at 1080p or below only gets those at its own size: the others would be the same.
    static func presets(_ a: PHAsset) -> [Preset] {
        let largest = max(a.pixelWidth, a.pixelHeight)
        if a.mediaType == .video {
            return videoPresets.filter { $0.maxSide < largest }.map { r in
                let e = r.maxSide > 0 ? Double(r.maxSide) / Double(max(1, largest)) : 1
                return Preset(title: videoTitle(r), detail: "\(Int((Double(a.pixelWidth) * e).rounded())) × \(Int((Double(a.pixelHeight) * e).rounded()))", setting: r)
            }
        }
        return [Preset(title: String(localized: "Best Quality"), detail: String(localized: "Every pixel"), setting: CompressionSetting(quality: 85, maxSide: 0)),
                Preset(title: String(localized: "Balanced"), detail: String(localized: "Every pixel"), setting: CompressionSetting(quality: 70, maxSide: 0)),
                Preset(title: String(localized: "Smallest"), detail: String(localized: "12 megapixels at most"), setting: CompressionSetting(quality: 50, maxSide: 4032))]
    }

    /// What won't follow, said before confirming.
    /// `style`, `isFrozen` (an edit that can't be changed without the motion): read from the file, once downloaded.
    /// `newSize`: of another key photo, once it is ready.
    static func losses(_ a: PHAsset, _ r: CompressionSetting, _ f: FileSizes, style: Bool = false, isFrozen: Bool = false, newSize: String? = nil) -> [String] {
        var l: [String] = []
        if r.keyTime != nil {
            let size = Format.pixels(a.pixelWidth, a.pixelHeight)
            l.append(newSize.map { String(localized: "The size of the picture: \($0) instead of \(size)") } ?? String(localized: "The size of the picture (\(size)): the new key photo comes from the motion and is smaller"))
            if a.mediaSubtypes.contains(.photoDepthEffect) { l.append(String(localized: "The portrait blur")) }
        }
        if let g = r.keptFile {
            l.append(g == .jpeg ? String(localized: "The RAW file (\(Format.size(f.raw)))") : String(localized: "The JPEG file (\(Format.size(f.jpeg)))"))
        } else if f.raw > 0 { l.append(String(localized: "The RAW file (\(Format.size(f.raw)))")) }
        if f.hiddenOriginal > 0 && (!keepsEdit(a, r) || isFrozen) { l.append(String(localized: "The version before editing, so the edit can't be undone")) }
        if (r.removesMotion == true || r.keptFile != nil) && f.live > 0 { l.append(String(localized: "The Live Photo's motion and sound")) }
        if let t = r.trim { l.append(String(localized: "What you cut: \(Format.seconds(a.duration - t.duration, of: a.duration)) of \(Format.seconds(a.duration, of: a.duration))")) }
        if !r.isUntouched && (style || r.dropsStyle == true) && !keepsEdit(a, r) { l.append(String(localized: "The Photographic Style, which stays as it looks now but can't be changed later")) }
        if !PhotosMetadata.canWriteText { l.append(String(localized: "Captions and keywords typed in Photos")) }
        return l
    }

    static func name(_ a: PHAsset) -> String {
        if let d = a as? DemoAsset { return d.name }
        let r = PHAssetResource.assetResources(for: a)
        return (r.first { $0.type == .photo || $0.type == .video } ?? r.first)?.originalFilename ?? String(localized: "Item")
    }

    /// The quality in words, from the measured similarity with the original (SSIM, 0 to 100).
    static func grade(_ s: Double) -> (text: String, level: Int) {
        switch s {
        case 97.5...: return (String(localized: "Identical to the eye"), 0)
        case 95.5...: return (String(localized: "Very good"), 0)
        case 92.5...: return (String(localized: "Good, slight loss"), 1)
        case 88...: return (String(localized: "Visible loss"), 2)
        default: return (String(localized: "Poor"), 2)
        }
    }

    static func isRaw(_ r: PHAssetResource) -> Bool { UTType(r.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false }

    /// The two files of a RAW + JPEG photo, whichever one Photos uses as the original.
    struct RawPair {
        let raw: PHAssetResource
        let jpeg: PHAssetResource          // usually a JPEG, sometimes a HEIF
    }

    static func rawPair(_ a: PHAsset) -> RawPair? {
        guard a.mediaType == .image, !(a is DemoAsset) else { return nil }
        let res = PHAssetResource.assetResources(for: a).filter { $0.type == .photo || $0.type == .alternatePhoto }
        guard res.count == 2 else { return nil }
        // the RAW is recognized by its type; if not (camera too recent for macOS), it is the "alternate" file
        guard let raw = res.first(where: isRaw) ?? res.first(where: { $0.type == .alternatePhoto }),
              let jpeg = res.first(where: { $0 !== raw }), !isRaw(jpeg) else { return nil }
        return RawPair(raw: raw, jpeg: jpeg)
    }

    /// Copies the kept file of a RAW + JPEG pair as is (downloaded from iCloud if needed).
    static func extractKept(_ a: PHAsset, _ g: KeptFile, onProgress: @escaping @Sendable (Double) -> Void) async throws -> (file: URL, name: String) {
        guard let p = rawPair(a) else { throw CompressionError.message(String(localized: "This is no longer a RAW + JPEG photo.")) }
        // the two original files ignore the edits made in Photos: keeping one of them would lose the edits
        guard !a.hasAdjustments else { throw CompressionError.message(String(localized: "Edited in Photos: keeping one file would lose the edit.")) }
        let r = g == .raw ? p.raw : p.jpeg
        let ext = (r.originalFilename as NSString).pathExtension
        let f = folder.appendingPathComponent("\(a.localIdentifier.prefix(36))-\(g.rawValue).\(ext.isEmpty ? (g == .raw ? "dng" : "jpg") : ext)")
        try? FileManager.default.removeItem(at: f)
        try await write(r, f, onProgress: onProgress)
        try makeDistinct(f)
        return (f, r.originalFilename)
    }

    /// A few seconds after an item is added, Photos compares its picture with those it already has. If the file is the same to the byte, it links
    /// the new item to the files of the original: the motion that was removed or trimmed, or the RAW that was let go, comes back.
    /// A few neutral bytes at the very end are enough to avoid that; the picture, its information and its depth don't move.
    static func makeDistinct(_ f: URL) throws {
        let h = try FileHandle(forUpdating: f)
        defer { try? h.close() }
        let start = try h.read(upToCount: 12) ?? Data(), mark = Data("PhotoSort-\(UUID().uuidString)".utf8)
        try h.seekToEnd()
        // HEIC and the like: a box that says it is empty. The other formats end where they say they end: what follows isn't read.
        if start.count == 12, start.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) { try h.write(contentsOf: withUnsafeBytes(of: UInt32(8 + mark.count).bigEndian) { Data($0) } + Data("free".utf8)) }
        try h.write(contentsOf: mark)
    }

    // MARK: - Original files (downloaded from iCloud if needed)

    struct Sources {
        var mainFile: URL
        var motion: URL?
        var name: String
        var bytes: Int64
        /// Edited photo: its original, if only that one still has the camera maker's notes.
        var camera: URL? = nil
    }

    /// The file Photos shows: the edited one if there is one, otherwise the original.
    static func shownFile(video: Bool) -> [PHAssetResourceType] { video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo] }

    static func download(_ a: PHAsset, onProgress: @escaping @Sendable (Double) -> Void) async throws -> Sources {
        let res = PHAssetResource.assetResources(for: a)
        func firstResource(_ t: [PHAssetResourceType]) -> PHAssetResource? { t.lazy.compactMap { t in res.first { $0.type == t } }.first }
        let video = a.mediaType == .video
        guard let p = firstResource(shownFile(video: video)) else { throw CompressionError.message(String(localized: "The original file wasn't found.")) }
        // an edit that Photos didn't save as a file (the speed of a slo-mo, for instance): it would be lost
        if a.hasAdjustments && p.type != (video ? .fullSizeVideo : .fullSizePhoto) { throw CompressionError.message(String(localized: "Its edits couldn't be kept, so it was left untouched.")) }
        let originalName = res.first { $0.type == (video ? .video : .photo) }?.originalFilename ?? p.originalFilename
        let motion = video ? nil : firstResource([.fullSizePairedVideo, .pairedVideo])
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let ext = (p.originalFilename as NSString).pathExtension.isEmpty ? (video ? "mov" : "heic") : (p.originalFilename as NSString).pathExtension
        let f = d.appendingPathComponent("source.\(ext)")
        try await write(p, f) { onProgress($0 * (motion == nil ? 1 : 0.85)) }
        var fa: URL?
        if let motion {
            fa = d.appendingPathComponent("motion.mov")
            try await write(motion, fa!) { onProgress(0.85 + $0 * 0.15) }
        }
        // the edited picture is written by Photos, which drops the notes of the other makers: they are in the original
        var camera: URL?
        if !video, p.type == .fullSizePhoto, ExifBlock.read(f)?.maker != "Apple", !ExifBlock.hasNotes(f), let r = firstResource([.photo]) {
            let g = d.appendingPathComponent("original.\((r.originalFilename as NSString).pathExtension)")
            try await write(r, g) { _ in }
            if ExifBlock.hasNotes(g) { camera = g }
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? 0
        return Sources(mainFile: f, motion: fa, name: originalName, bytes: bytes, camera: camera)
    }

    /// The motion of a Live Photo as Photos plays it, in a temporary file.
    static func motionFile(_ a: PHAsset) async throws -> URL? {
        let l = PHAssetResource.assetResources(for: a)
        guard let r = l.first(where: { $0.type == .fullSizePairedVideo }) ?? l.first(where: { $0.type == .pairedVideo }) else { return nil }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString).mov")
        do { try await write(r, f) { _ in } } catch { try? FileManager.default.removeItem(at: f); throw error }
        return f
    }

    static func write(_ r: PHAssetResource, _ f: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let o = PHAssetResourceRequestOptions()
        o.isNetworkAccessAllowed = true
        o.progressHandler = { onProgress($0) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: r, toFile: f, options: o) { e in
                if let e { c.resume(throwing: e) } else { c.resume() }
            }
        }
    }

    /// One file of an edited photo, to put back as is or compressed.
    struct FilePart: Codable, Equatable {
        let kind: Int              // PHAssetResourceType
        var file: URL
        var name: String
    }

    /// Every file of an edited photo: original, edited picture, adjustments, and motion if it is kept.
    static func downloadEdited(_ a: PHAsset, removesMotion: Bool, onProgress: @escaping @Sendable (Double) -> Void) async throws -> [FilePart] {
        var kinds: [PHAssetResourceType] = [.photo, .fullSizePhoto, .adjustmentData, .adjustmentBasePhoto]
        if !removesMotion { kinds += [.pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo] }
        // the setting the camera chose for a portrait, that Photos goes back to when the edit is undone: no name in PhotoKit, but it takes it
        if let t = PHAssetResourceType(rawValue: 16), PHAssetCreationRequest.supportsAssetResourceTypes((kinds + [t]).map { NSNumber(value: $0.rawValue) }) { kinds.append(t) }
        let res = PHAssetResource.assetResources(for: a), l = kinds.compactMap { g in res.first { $0.type == g } }
        guard [.photo, .fullSizePhoto, .adjustmentData].allSatisfy({ g in l.contains { $0.type == g } }), !res.contains(where: { $0.type == .alternatePhoto }) else {
            throw CompressionError.message(String(localized: "Its edits couldn't be kept, so it was left untouched."))
        }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var p: [FilePart] = []
        do {
            for (k, r) in l.enumerated() {
                let ext = (r.originalFilename as NSString).pathExtension
                let f = d.appendingPathComponent("\(r.type.rawValue).\(ext.isEmpty ? "dat" : ext)")
                try await write(r, f) { onProgress((Double(k) + $0) / Double(l.count)) }
                p.append(FilePart(kind: r.type.rawValue, file: f, name: r.originalFilename))
            }
        } catch { try? FileManager.default.removeItem(at: d); throw error }
        return p
    }

    static func cleanUp(_ s: Sources) {
        try? FileManager.default.removeItem(at: s.mainFile.deletingLastPathComponent())
    }

    // MARK: - Photos

    static func heicQuality(_ q: Int) -> Double { 0.12 + 0.0078 * Double(q) }

    /// Depth and mattes, to copy over; HDR (the gain map) follows with kCGImageDestinationPreserveGainMap.
    private static let auxiliaryTypes: [(String, CFString)] = [
        ("depth", kCGImageAuxiliaryDataTypeDepth), ("depth", kCGImageAuxiliaryDataTypeDisparity), ("portrait", kCGImageAuxiliaryDataTypePortraitEffectsMatte),
        ("skin", kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte), ("hair", kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte),
        ("teeth", kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte), ("glasses", kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte),
        ("sky", kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte),
    ]

    /// What the file holds besides the picture.
    static func extras(_ f: URL) -> Set<String> {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return [] }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        var r = Set(auxiliaryTypes.filter { CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, $0.1) != nil }.map(\.0))
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, kCGImageAuxiliaryDataTypeHDRGainMap) != nil { r.insert("HDR") }
        if #available(macOS 15, *), CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, kCGImageAuxiliaryDataTypeISOGainMap) != nil { r.insert("HDR") }
        if hasStyle(s) { r.insert("style") }
        return r
    }

    /// Adjustable Photographic Style (iPhone 16 and newer). ImageIO knows it is there but can't copy it.
    private static func hasStyle(_ s: CGImageSource) -> Bool {
        guard let p = CGImageSourceCopyProperties(s, nil) as? [CFString: Any], let c = p[kCGImagePropertyFileContentsDictionary] as? [CFString: Any],
              let images = c[kCGImagePropertyImages] as? [[CFString: Any]] else { return false }
        return images.contains { i in (i[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).contains { ($0[kCGImagePropertyAuxiliaryDataType] as? String ?? "").contains("photo:metadata:styles") } }
    }

    // MARK: - Metadata

    /// Date, place, camera, settings, caption, keywords, people…: everything ImageIO reads from the file.
    static func imageMetadata(_ f: URL) -> [String: String] {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return [:] }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        var r: [String: String] = [:]
        let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [String: Any] ?? [:]
        func text(_ x: Any) -> String {
            if let n = x as? NSNumber { return String(format: "%.4g", n.doubleValue) }
            if let l = x as? [Any] { return l.map(text).joined(separator: ",") }
            return String(describing: x).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (name, d) in [("Exif", kCGImagePropertyExifDictionary), ("GPS", kCGImagePropertyGPSDictionary), ("TIFF", kCGImagePropertyTIFFDictionary),
                         ("IPTC", kCGImagePropertyIPTCDictionary), ("Apple", kCGImagePropertyMakerAppleDictionary)] {
            for (k, x) in p[d as String] as? [String: Any] ?? [:] { let t = text(x); if !t.isEmpty { r["\(name).\(k)"] = t } }
        }
        for md in [CGImageSourceCopyMetadataAtIndex(s, i, nil)].compactMap({ $0 }) + xmpPackets(f) {
            CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { path, _ in r["XMP.\(path)"] = ""; return true }
        }
        return r
    }

    /// The XMP blocks of a JPEG, when there are several: ImageIO only reads the last one, and Lightroom settings are often in the first.
    static func xmpPackets(_ f: URL) -> [CGImageMetadata] {
        guard let d = try? Data(contentsOf: f, options: .mappedIfSafe), d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { return [] }
        let header = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        var r: [CGImageMetadata] = [], p = 2
        while p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xDA {           // up to the start of the picture
            let end = p + 2 + (Int(d[p + 2]) << 8 | Int(d[p + 3]))
            guard end > p + 3, end <= d.count else { break }
            if d[p + 1] == 0xE1, d[(p + 4)..<end].starts(with: header), let m = CGImageMetadataCreateFromXMPData(d.subdata(in: (p + 4 + header.count)..<end) as CFData) { r.append(m) }
            p = end
        }
        return r.count > 1 ? r : []
    }

    static func dimensions(_ f: URL) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// Reads the result back: same shape, everything the original had, and a picture that opens.
    /// `accepted`: what the person has seen and agreed to lose.
    static func verify(photo f: URL, original: URL, camera: URL? = nil, maxSide: Int, accepted: Set<String> = []) throws {
        guard let a = dimensions(original), let b = dimensions(f), thumbnail(f, 512) != nil else { throw CompressionError.message(String(localized: "The result can't be read.")) }
        let e = maxSide > 0 ? min(1, Double(maxSide) / Double(max(a.0, a.1))) : 1
        guard abs(Double(a.0) * e - Double(b.0)) <= 2, abs(Double(a.1) * e - Double(b.1)) <= 2 else { throw CompressionError.message(String(localized: "The result doesn't have the right size.")) }
        let lost = extras(original).subtracting(extras(f)).subtracting(accepted)
        if lost.contains("style") { throw CompressionError.message(String(localized: "Its Photographic Style could no longer be changed, so it was left untouched. To accept that, choose Compress again.")) }
        guard lost.isEmpty else { throw CompressionError.message(String(localized: "Something would be lost (\(lost.sorted().joined(separator: ", "))), so it was left untouched.")) }
        let lostInfo = lostInformation(f, original).filter(isEssential) + changedFields(imageMetadata(original), imageMetadata(f))
        guard keepsCameraNotes(f, camera ?? original) else { throw notesError }
        guard lostInfo.isEmpty else { throw CompressionError.message(String(localized: "Some information would be lost (\(lostInfo.prefix(4).joined(separator: ", "))), so it was left untouched.")) }
    }

    static func thumbnail(_ f: URL, _ maxSide: Int = 100_000) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary)
    }

    /// Similarity (SSIM, 0 to 100) at the center of both pictures, at the size of the original.
    static func similarity(_ a: CGImage, _ b: CGImage) -> Double {
        guard let x = GrayImage(a), let y = GrayImage(b, size: (x.w, x.h)) else { return 0 }
        let w = min(2400, x.w), h = min(2400, x.h), ox = (x.w - w) / 2, oy = (x.h - h) / 2
        func crop(_ g: GrayImage) -> GrayImage {
            var o: [Float] = []
            o.reserveCapacity(w * h)
            for y in oy..<(oy + h) { let d = y * g.w + ox; o += g.p[d..<(d + w)] }
            return GrayImage(w: w, h: h, p: o)
        }
        let p = crop(x), q = crop(y)
        let mp = p.blurred(1.5), mq = q.blurred(1.5), pp = (p * p).blurred(1.5), qq = (q * q).blurred(1.5), pq = (p * q).blurred(1.5)
        var s = 0.0
        for k in mp.p.indices {
            let u = Double(mp.p[k]), v = Double(mq.p[k])
            let vu = Double(pp.p[k]) - u * u, vv = Double(qq.p[k]) - v * v, c = Double(pq.p[k]) - u * v
            let high = (2 * u * v + 6.5025) * (2 * c + 58.5225), low = (u * u + v * v + 6.5025) * (vu + vv + 58.5225)
            s += high / low
        }
        return s / Double(mp.p.count) * 100
    }

    @discardableResult
    static func heic(_ src: URL, quality: Double, maxSide: Int, output: URL, exif: [CFString: Any] = [:]) throws -> Int64 {
        guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw CompressionError.message(String(localized: "This photo can't be read.")) }
        // animated GIF, spatial photo: only one of its pictures would survive
        guard CGImageSourceGetCount(s) <= 1 else { throw CompressionError.message(String(localized: "It holds several pictures (animated or spatial), so it was left untouched.")) }
        guard let d = CGImageDestinationCreateWithURL(output as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw CompressionError.message(String(localized: "The file can't be written.")) }
        var o: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImageDestinationPreserveGainMap: true]
        if maxSide > 0 { o[kCGImageDestinationImageMaxPixelSize] = maxSide }
        if !exif.isEmpty { o[kCGImagePropertyExifDictionary] = exif }
        let i = CGImageSourceGetPrimaryImageIndex(s)
        CGImageDestinationAddImageFromSource(d, s, i, o as CFDictionary)
        // the depth and mattes of a portrait don't follow by themselves: without them, the blur can't be changed anymore
        for (_, t) in auxiliaryTypes { if let x = CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, i, t) { CGImageDestinationAddAuxiliaryDataInfo(d, t, x) } }
        guard CGImageDestinationFinalize(d) else { throw CompressionError.message(String(localized: "The file can't be written.")) }
        return (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
    }

    private static let ceilings = Memo<Double>()

    /// The highest HEIC quality that is still lighter than the original (top of the slider, just below 100).
    static func ceiling(_ src: URL, maxSide: Int, bytes: Int64) throws -> Double {
        // already worked out for this file (panel, then compression): saves up to six encodings
        let key = "\(bytes)-\(maxSide)-\(dimensions(src).map { "\($0.0)x\($0.1)" } ?? "")"
        if let x = ceilings.read(key) { return x }
        let maxBytes = Double(bytes) * 0.92
        let trial = folder.appendingPathComponent("ceiling-\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: trial) }
        var a = 0.15, b = heicQuality(100)
        if Double(try heic(src, quality: b, maxSide: maxSide, output: trial)) > maxBytes {
            for _ in 0..<5 {
                let m = (a + b) / 2
                if Double(try heic(src, quality: m, maxSide: maxSide, output: trial)) > maxBytes { b = m } else { a = m }
            }
            b = a
        }
        ceilings.set(key, b)
        return b
    }

    /// Encodes the photo; returns its size.
    static func encodePhoto(_ src: URL, q: Int, maxSide: Int, bytes: Int64, output: URL, exif: [CFString: Any] = [:], camera: URL? = nil) throws -> Int64 {
        let h = try ceiling(src, maxSide: maxSide, bytes: bytes), low = heicQuality(0)
        let quality = h >= heicQuality(100) ? heicQuality(q) : low + (max(h, low) - low) * Double(q) / 100
        try heic(src, quality: quality, maxSide: maxSide, output: output, exif: exif)
        try restoreMetadata(output, with: src)
        try restoreCameraNotes(output, from: src)              // last: nothing may write the file again after this
        if let camera { try restoreCameraNotes(output, from: camera, onlyNotes: true) }
        return CompressionJob.bytes(output)
    }

    /// What Photos knows and the file doesn't say: without a date and time zone, a summer photo compressed in winter would show an hour
    /// early; without its label, a screenshot would no longer be filed with the screenshots.
    static func missingExif(_ f: URL, date: Date?, isScreenshot: Bool) -> [CFString: Any] {
        let m = imageMetadata(f)
        var r: [CFString: Any] = [:]
        if m["Exif.DateTimeOriginal"] == nil, let date {
            r[kCGImagePropertyExifDateTimeOriginal] = timestamp(date, "yyyy:MM:dd HH:mm:ss")
            r[kCGImagePropertyExifOffsetTimeOriginal] = timestamp(date, "xxx")
        }
        if isScreenshot && m["Exif.UserComment"] == nil { r[kCGImagePropertyExifUserComment] = "Screenshot" }
        return r
    }

    /// The local time on that day, as Photos shows it.
    private static func timestamp(_ d: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: d)
    }

    /// When encoding, ImageIO leaves out some of the information (Lightroom settings, labels, rights…): it is put back, without encoding again.
    /// `only`: which parts, by their path; everything by default.
    static func restoreMetadata(_ f: URL, with src: URL, only: @escaping (String) -> Bool = { _ in true }) throws {
        guard !lostInformation(f, src).isEmpty, let o = CGImageSourceCreateWithURL(src as CFURL, nil), let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let before = CGImageSourceCopyMetadataAtIndex(o, CGImageSourceGetPrimaryImageIndex(o), nil), let type = CGImageSourceGetType(s) else { return }
        let md = CGImageSourceCopyMetadataAtIndex(s, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        for block in [before] + xmpPackets(src) {
            CGImageMetadataEnumerateTagsUsingBlock(block, nil, nil) { path, tag in
                if only(path as String), CGImageMetadataCopyTagWithPath(md, nil, path) == nil, let e = CGImageMetadataTagCopyNamespace(tag), let p = CGImageMetadataTagCopyPrefix(tag) {
                    CGImageMetadataRegisterNamespaceForPrefix(md, e, p, nil)
                    CGImageMetadataSetTagWithPath(md, nil, path, tag)
                }
                return true
            }
        }
        let tmp = f.deletingLastPathComponent().appendingPathComponent("metadata-" + f.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let d = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil),
              CGImageDestinationCopyImageSource(d, s, [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil),
              extras(f).subtracting(extras(tmp)).isEmpty, dimensions(tmp).map({ [$0.0, $0.1] }) == dimensions(f).map({ [$0.0, $0.1] }) else { return }     // better the complete picture
        _ = try FileManager.default.replaceItemAt(f, withItemAt: tmp)
    }

    /// What the original says and the result no longer does (apart from file format details).
    static func lostInformation(_ f: URL, _ original: URL) -> [String] {
        let b = imageMetadata(f)
        return imageMetadata(original).keys.filter { b[$0] == nil && !formatSpecific.contains($0) && !$0.hasPrefix("IPTC.Digital") }.sorted()
    }

    /// Specific to the file format, or already said elsewhere (the IPTC date is also in Exif): expected to change from JPEG to HEIC.
    private static let formatSpecific: Set<String> = ["XMP.iio:hasIIM", "IPTC.DateCreated", "IPTC.TimeCreated", "XMP.dc:format", "XMP.tiff:_YCbCrPositioning", "TIFF.TileWidth", "TIFF.TileLength"]

    /// Without these the result is refused: when, where, with what, by whom, what the person wrote, Lightroom settings, and the faces noted in the file.
    private static func isEssential(_ k: String) -> Bool {
        ["Exif.", "GPS.", "TIFF.", "IPTC.", "Apple.", "XMP.dc:", "XMP.crs:", "XMP.mwg-rs:", "XMP.xmp:Rating", "XMP.photoshop:", "XMP.Iptc4xmp"].contains { k.hasPrefix($0) } && !k.hasPrefix("XMP.photoshop:LabelColor")
    }

    /// A date, a place or a camera that would have changed.
    static func changedFields(_ a: [String: String], _ b: [String: String]) -> [String] {
        ["Exif.DateTimeOriginal", "Exif.OffsetTimeOriginal", "Exif.SubsecTimeOriginal", "GPS.Latitude", "GPS.LatitudeRef", "GPS.Longitude", "GPS.LongitudeRef", "TIFF.Make", "TIFF.Model", "Exif.LensModel", "TIFF.Orientation", "Apple.17"]
            .filter { a[$0] != nil && a[$0] != b[$0] }
    }

    /// Identifier that links the picture of a Live Photo to its video.
    static func liveIdentifier(_ f: URL) -> String? {
        guard let s = CGImageSourceCreateWithURL(f as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let apple = p[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return nil }
        return apple["17"] as? String
    }

    // MARK: - Videos

    static func videoInfo(_ f: URL) async throws -> VideoInfo {
        let a = AVURLAsset(url: f)
        guard let v = try await a.loadTracks(withMediaType: .video).first else { throw CompressionError.message(String(localized: "This video can't be read.")) }
        let (size, t, fps) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let r = CGRect(origin: .zero, size: size).applying(t)
        let duration = try await a.load(.duration).seconds
        let sound = !(try await a.loadTracks(withMediaType: .audio)).isEmpty
        let bytes = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? 0
        return VideoInfo(duration: duration, w: Int(abs(r.width)), h: Int(abs(r.height)), fps: Double(fps > 0 ? fps : 30),
                          bitrate: duration > 0 ? Double(bytes) * 8 / duration / 1000 : 0, sound: sound)
    }

    private static let apac: FourCharCode = 0x61706163       // "apac", Apple's spatial audio

    /// Only trims: the part that stays keeps its quality, and the result is never heavier than the original.
    static func trimVideo(_ src: URL, _ t: Trim, output: URL, date: Date? = nil, onProgress: @escaping @Sendable (Double) -> Void = { _ in }, isStopped: @escaping @Sendable () -> Bool = { false }) async throws {
        for rate in [1, 0.85] {          // frames encoded again may weigh a little more than planned
            try await encodeVideo(src, q: 100, maxSide: 0, output: output, trim: t, rate: rate, date: date, onProgress: onProgress, isStopped: isStopped)
            if CompressionJob.bytes(output) < CompressionJob.bytes(src) { return }
        }
        throw CompressionError.message(String(localized: "Once trimmed, it would be heavier than the original, so it was left untouched."))
    }

    /// Reads a spatial audio track in full, and writes it the same way: same channels, same rate, and as many bits as Apple's cameras use.
    private static func spatialSettings(_ f: CMFormatDescription) -> (read: [String: Any], write: [String: Any])? {
        var size = 0
        guard let b = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee, b.mChannelsPerFrame > 0, let l = CMAudioFormatDescriptionGetChannelLayout(f, sizeOut: &size), size > 0 else { return nil }
        let common: [String: Any] = [AVSampleRateKey: b.mSampleRate, AVNumberOfChannelsKey: Int(b.mChannelsPerFrame), AVChannelLayoutKey: Data(bytes: l, count: size)]
        return (common.merging([AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]) { a, _ in a },
                common.merging([AVFormatIDKey: apac, AVEncoderBitRateKey: 96_000 * Int(b.mChannelsPerFrame)]) { a, _ in a })
    }

    /// Encodes to HEVC. `excerpt`: only a few seconds, without sound (preview).
    /// `trim`: only that part is written, with its sound. At quality 100, its frames are copied as they are if the cut allows it, otherwise
    /// encoded again with as many bits as the original had there; everything else is copied.
    static func encodeVideo(_ src: URL, q: Int, maxSide: Int, output: URL, excerpt: CMTimeRange? = nil, trim: Trim? = nil, rate: Double = 1, date: Date? = nil,
                             onProgress: @escaping @Sendable (Double) -> Void, isStopped: @escaping @Sendable () -> Bool = { false }) async throws {
        try? FileManager.default.removeItem(at: output)
        let asset = AVURLAsset(url: src)
        var i = try await videoInfo(src)
        let table = trim == nil ? nil : await FrameTable.read(asset), cut = trim.flatMap { table?.cut($0) }
        if let trim {
            guard let table, let r = cut?.range else { throw CompressionError.message(String(localized: "This video can't be trimmed, so it was left untouched.")) }
            if let t = await Trim.stillTime(asset), t < r.start.seconds - 0.01 || t >= r.end.seconds {
                throw CompressionError.message(String(localized: "The cut leaves out the moment the photo was taken, so it was left untouched."))
            }
            // the bitrate of the part that stays: a quiet moment isn't made heavier than it was
            i.bitrate *= table.trim(from: trim.start, to: trim.end).share * i.duration / max(0.001, r.duration.seconds)
            i.duration = r.duration.seconds
        }
        let isSameQuality = q >= 100, copiesFrames = isSameQuality && cut?.isClean == true
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CompressionError.message(String(localized: "This video can't be read.")) }
        if try await track.load(.mediaCharacteristics).contains(.containsStereoMultiviewVideo) { throw CompressionError.message(String(localized: "Spatial video: it would lose its depth, so it was left untouched.")) }
        let (size, transformation, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let fd = formats.first
        let ext = fd.flatMap { CMFormatDescriptionGetExtensions($0) as? [CFString: Any] } ?? [:]
        let transferFunction = ext[kCMFormatDescriptionExtension_TransferFunction] as? String
        let hdr = transferFunction == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) || transferFunction == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let isTenBit = hdr || ((ext[kCMFormatDescriptionExtension_BitsPerComponent] as? Int) ?? 8) > 8

        let e = maxSide > 0 ? min(1, Double(maxSide) / Double(max(size.width, size.height))) : 1
        var W = Int(size.width * e) / 2 * 2, H = Int(size.height * e) / 2 * 2
        // some cameras record a margin around the picture (the video of a Live Photo, for instance): it stays, with the area to show
        let clean = e == 1 ? ext[kCMFormatDescriptionExtension_CleanAperture] as? [String: Any] : nil
        if clean != nil || isSameQuality, let coded = fd.map(CMVideoFormatDescriptionGetDimensions) { W = Int(coded.width); H = Int(coded.height) }
        let kbps = isSameQuality ? min(400_000, rate * (cut?.bitrate ?? i.bitrate * 1000) / 1000) : bitrate(i, q, maxSide)

        let reader = try AVAssetReader(asset: asset), part = cut?.range ?? excerpt, startTime = part?.start ?? .zero
        if let part { reader.timeRange = part }
        let isFullRange = ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool ?? false       // videos from some apps: the same blacks and whites
        let format = isTenBit ? (isFullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                         : (isFullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: copiesFrames ? nil : [kCVPixelBufferPixelFormatTypeKey as String: format])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        var colorProperties: [String: Any] = [:]
        if let p = ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String { colorProperties[AVVideoColorPrimariesKey] = p }
        if let t = transferFunction { colorProperties[AVVideoTransferFunctionKey] = t }
        if let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String { colorProperties[AVVideoYCbCrMatrixKey] = m }
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(kbps * 1000),
                AVVideoExpectedSourceFrameRateKey: Int(i.fps.rounded()),
                AVVideoProfileLevelKey: isTenBit ? (kVTProfileLevel_HEVC_Main10_AutoLevel as String) : (kVTProfileLevel_HEVC_Main_AutoLevel as String),
                AVVideoAllowFrameReorderingKey: true,
            ] as [String: Any],
        ]
        if colorProperties.count == 3 { videoSettings[AVVideoColorPropertiesKey] = colorProperties }
        if let clean {
            let keys = [(AVVideoCleanApertureWidthKey, kCMFormatDescriptionKey_CleanApertureWidth), (AVVideoCleanApertureHeightKey, kCMFormatDescriptionKey_CleanApertureHeight),
                        (AVVideoCleanApertureHorizontalOffsetKey, kCMFormatDescriptionKey_CleanApertureHorizontalOffset), (AVVideoCleanApertureVerticalOffsetKey, kCMFormatDescriptionKey_CleanApertureVerticalOffset)]
            videoSettings[AVVideoCleanApertureKey] = Dictionary(uniqueKeysWithValues: keys.compactMap { k, x in clean[x as String].map { (k, $0) } })
        }
        let videoInput = copiesFrames ? AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fd) : AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.transform = transformation
        // the same clock as the original: once rounded, the times of very close frames merge and frames disappear
        videoInput.mediaTimeScale = try await track.load(.naturalTimeScale)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.metadata = try await track.load(.metadata)        // the lens and its aperture are stored in the track, not in the file
        guard writer.canAdd(videoInput) else { throw CompressionError.message(String(localized: "This video can't be encoded.")) }
        writer.add(videoInput)
        let adaptor = e < 1 ? AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]) : nil

        // sound: copied as is if it is AAC, otherwise converted to stereo AAC
        var audioOutput: AVAssetReaderTrackOutput?, audioInput: AVAssetWriterInput?
        var inputsByTrack = [track.trackID: videoInput]          // each track of the original and its copy
        if excerpt == nil {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            var aac: AVAssetTrack?
            for p in tracks {
                let f = try await p.load(.formatDescriptions).first
                if let f, CMFormatDescriptionGetMediaSubType(f) == kAudioFormatMPEG4AAC { aac = p; break }
            }
            if let p = aac ?? tracks.first {
                let f = try await p.load(.formatDescriptions).first
                if aac != nil || isSameQuality {
                    audioOutput = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                    audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: f)
                } else {
                    audioOutput = AVAssetReaderTrackOutput(track: p, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000])
                    audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000, AVEncoderBitRateKey: 160_000])
                }
                audioInput!.expectsMediaDataInRealTime = false
                if reader.canAdd(audioOutput!) && writer.canAdd(audioInput!) { reader.add(audioOutput!); writer.add(audioInput!); inputsByTrack[p.trackID] = audioInput! } else { audioOutput = nil; audioInput = nil }
            }
        }

        // the other information along the video (motion, faces, orientation…), copied as is
        var passthrough: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        if excerpt == nil {
            // spatial audio (iPhone 16 and newer): one more track, next to the stereo one
            for p in try await asset.loadTracks(withMediaType: .audio) {
                guard let f = try await p.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(f) == apac else { continue }
                // it can only be read from one of its complete packets, more than a second apart: cut at the start, it is encoded again
                let isCopied = startTime <= CMTime(value: 1, timescale: 2000), again = isCopied ? nil : spatialSettings(f)
                guard isCopied || again != nil else { throw CompressionError.message(String(localized: "Its spatial audio couldn't be kept, so it was left untouched.")) }
                let o = AVAssetReaderTrackOutput(track: p, outputSettings: again?.read)
                let x = AVAssetWriterInput(mediaType: .audio, outputSettings: again?.write, sourceFormatHint: isCopied ? f : nil)
                x.expectsMediaDataInRealTime = false
                guard let audioInput, reader.canAdd(o), writer.canAdd(x) else { throw CompressionError.message(String(localized: "Its spatial audio couldn't be kept, so it was left untouched.")) }
                x.marksOutputTrackAsEnabled = try await p.load(.isEnabled)
                audioInput.marksOutputTrackAsEnabled = !x.marksOutputTrackAsEnabled
                reader.add(o); writer.add(x)
                inputsByTrack[p.trackID] = x
                let g = AVAssetWriterInputGroup(inputs: [audioInput, x], defaultInput: x.marksOutputTrackAsEnabled ? x : audioInput)
                if writer.canAdd(g) { writer.add(g) }
                passthrough.append((o, x))
            }
            for t in [AVMediaType.timecode, .metadata] { for p in try await asset.loadTracks(withMediaType: t) {
                guard let f = try await p.load(.formatDescriptions).first else { continue }
                let o = AVAssetReaderTrackOutput(track: p, outputSettings: nil)
                let x = AVAssetWriterInput(mediaType: t, outputSettings: nil, sourceFormatHint: f)
                x.expectsMediaDataInRealTime = false
                x.marksOutputTrackAsEnabled = try await p.load(.isEnabled)
                guard reader.canAdd(o), writer.canAdd(x) else { continue }
                reader.add(o); writer.add(x)
                inputsByTrack[p.trackID] = x
                passthrough.append((o, x))
            } }
            // the same links between tracks: which information describes which track, which stereo replaces the spatial audio
            for p in try await asset.load(.tracks) {
                guard let x = inputsByTrack[p.trackID] else { continue }
                for link in try await p.load(.availableTrackAssociationTypes) {
                    for target in try await p.loadAssociatedTracks(ofType: link) {
                        if let y = inputsByTrack[target.trackID], x.canAddTrackAssociation(withTrackOf: y, type: link.rawValue) { x.addTrackAssociation(withTrackOf: y, type: link.rawValue) }
                    }
                }
            }
        }

        // date, place, camera… taken from the original
        var meta = try await asset.load(.metadata)
        if let date, !meta.contains(where: { $0.identifier == .quickTimeMetadataCreationDate }) {        // same reason as `missingExif`
            let m = AVMutableMetadataItem()
            m.identifier = .quickTimeMetadataCreationDate
            m.value = timestamp(date, "yyyy-MM-dd'T'HH:mm:ssxx") as NSString
            m.dataType = kCMMetadataBaseDataType_UTF8 as String
            meta.append(m)
        }
        writer.metadata = meta

        guard reader.startReading() else { throw reader.error ?? CompressionError.message(String(localized: "This video can't be read.")) }
        guard writer.startWriting() else { throw writer.error ?? CompressionError.message(String(localized: "This video can't be encoded.")) }
        writer.startSession(atSourceTime: startTime)
        let duration = (part?.duration ?? CMTime(seconds: i.duration, preferredTimescale: 600)).seconds

        var transferSession: VTPixelTransferSession?
        if adaptor != nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transferSession)
            // without the margin, if there is one
            if let transferSession { VTSessionSetProperty(transferSession, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_CropSourceToCleanAperture) }
        }

        // a copied track gives its samples on its own clock, a decoded one on that of the video
        var shifts: [ObjectIdentifier: CMTime] = [:]
        for o in [videoOutput, audioOutput].compactMap({ $0 }) + passthrough.map(\.0) where cut != nil && o.outputSettings == nil {
            if let m = try await o.track.load(.segments).first(where: { !$0.isEmpty })?.timeMapping { shifts[ObjectIdentifier(o)] = m.target.start - m.source.start }
        }
        let shift = shifts
        /// The next samples to write: all of them, or only those of the part that stays.
        @Sendable func pull(_ o: AVAssetReaderTrackOutput) -> [CMSampleBuffer]? {
            while let b = o.copyNextSampleBuffer() {
                guard let cut else { return [b] }
                let l = cut.pieces(b, of: o.track.mediaType, shift: shift[ObjectIdentifier(o)] ?? .zero)
                if !l.isEmpty { return l }
            }
            return nil
        }

        let images = FrameCounter()
        await withTaskGroup(of: Void.self) { g in
            for (o, x) in passthrough {
                g.addTask {
                    await pump(x) {
                        guard !isStopped(), let l = pull(o) else { return false }
                        return l.allSatisfy(x.append)
                    }
                }
            }
            g.addTask {
                await pump(videoInput) {
                    if isStopped() { return false }
                    guard let b = pull(videoOutput)?.first else { return false }
                    if CMSampleBufferGetNumSamples(b) > 0 { images.record(CMSampleBufferGetPresentationTimeStamp(b).seconds) }
                    let t = CMSampleBufferGetPresentationTimeStamp(b)
                    if duration > 0 { onProgress(min(1, (t - startTime).seconds / duration)) }
                    if let adaptor, let transferSession, let src = CMSampleBufferGetImageBuffer(b), let pool = adaptor.pixelBufferPool {
                        var dst: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst)
                        guard let dst else { return false }
                        VTPixelTransferSessionTransferImage(transferSession, from: src, to: dst)
                        CVBufferPropagateAttachments(src, dst)
                        CVBufferRemoveAttachment(dst, kCVImageBufferCleanApertureKey)
                        guard cut != nil else { return adaptor.append(dst, withPresentationTime: t) }
                        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(b), presentationTimeStamp: t, decodeTimeStamp: .invalid), f: CMFormatDescription?, o: CMSampleBuffer?
                        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: dst, formatDescriptionOut: &f)
                        guard let f else { return false }
                        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: dst, formatDescription: f, sampleTiming: &timing, sampleBufferOut: &o)
                        return o.map(videoInput.append) ?? false
                    }
                    return videoInput.append(b)
                }
            }
            if let audioInput, let audioOutput {
                g.addTask {
                    await pump(audioInput) {
                        if isStopped() { return false }
                        guard let l = pull(audioOutput) else { return false }
                        return l.allSatisfy(audioInput.append)
                    }
                }
            }
        }
        if isStopped() {
            reader.cancelReading(); writer.cancelWriting()
            throw CancellationError()
        }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? CompressionError.message(String(localized: "This video can't be read.")) }
        if let cut { writer.endSession(atSourceTime: cut.range.end) }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CompressionError.message(String(localized: "This video can't be encoded.")) }

        if excerpt == nil {
            // the encoder writes the time of the compression; some software only reads that date
            let takenAt = try await meta.first { $0.identifier == .quickTimeMetadataCreationDate }?.load(.dateValue)
            if let s = takenAt.map({ UInt64(max(0, $0.timeIntervalSince1970 + MovieDates.since1904)) }) ?? MovieDates.read(src) {
                try MovieDates.write(s, in: output)
                guard let l = MovieDates.all(output), !l.isEmpty, l.allSatisfy({ $0 == s }) else { throw CompressionError.message(String(localized: "Its internal date couldn't be kept, so it was left untouched.")) }
            }
        }
        if excerpt == nil { try await verify(video: output, original: asset, images: images.value, sound: audioInput != nil, cut: cut, isStopped: isStopped) }
    }

    /// Reads the whole result back: each track has its full length, and every frame decodes.
    /// `cut`: the part that was to stay. Then nothing else may be left in the file, not even hidden, and it must begin and end on the same pictures.
    static func verify(video f: URL, original: AVURLAsset, images: Int, sound: Bool, cut: FrameTable.Cut? = nil, isStopped: @escaping @Sendable () -> Bool = { false }) async throws {
        let n = AVURLAsset(url: f)
        for t in [AVMediaType.video, .audio] where t == .video || sound {
            guard let a = try await original.loadTracks(withMediaType: t).first, let b = try await n.loadTracks(withMediaType: t).first else { throw CompressionError.message(String(localized: "The result is incomplete.")) }
            var expected = try await a.load(.timeRange)
            if let cut { expected = expected.intersection(cut.range) }
            let da = expected.duration.seconds, db = try await b.load(.timeRange).duration.seconds
            guard abs(da - db) <= (cut == nil ? max(0.3, 0.01 * da) : 0.1) else { throw CompressionError.message(String(localized: "The result is incomplete.")) }
        }
        let audioTracks = try await original.loadTracks(withMediaType: .audio), keptTracks = try await n.loadTracks(withMediaType: .audio)
        for p in audioTracks {
            guard let f = try await p.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(f) == apac else { continue }
            let kept = try await keptTracks.last?.load(.timeRange).duration.seconds ?? 0
            guard keptTracks.count >= 2, cut.map({ abs($0.range.duration.seconds - kept) < 0.15 }) ?? true else { throw CompressionError.message(String(localized: "Its spatial audio couldn't be kept, so it was left untouched.")) }
        }
        // when, where, with which camera and which lens: the same rule as for photos
        let before = try await information(original), after = try await information(n)
        let lost = before.keys.filter { before[$0] != after[$0] }.sorted()
        guard lost.isEmpty else { throw CompressionError.message(String(localized: "Some information would be lost (\(lost.prefix(4).joined(separator: ", "))), so it was left untouched.")) }
        guard let p = try await n.loadTracks(withMediaType: .video).first else { return }
        let l = try AVAssetReader(asset: n)
        let o = AVAssetReaderTrackOutput(track: p, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        o.alwaysCopiesSampleData = false
        l.add(o)
        let decoded: Int = await Task.detached(priority: .utility) {
            var k = 0
            guard l.startReading() else { return -1 }
            while !isStopped(), let b = o.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(b) != nil { k += 1 } }
            if isStopped() { l.cancelReading() }
            return l.status == .failed ? -1 : k
        }.value
        if isStopped() { throw CancellationError() }
        guard decoded >= images - 1, decoded > 0 else { throw CompressionError.message(String(localized: "The result is incomplete.")) }
        if let cut { try await verify(n, cut, original) }
    }

    /// The checks of a trimmed video.
    private static func verify(_ n: AVURLAsset, _ cut: FrameTable.Cut, _ original: AVURLAsset) async throws {
        let hidden = try await Trim.hidden(n)
        // sound: less than a tenth of a second, the silent packets that start a decoder and the end of the last packet
        guard hidden.video < 0.002, hidden.sound < 0.1 else { throw CompressionError.message(String(localized: "Part of what was cut could still be read in the file, so it was left untouched.")) }
        func frame(_ a: AVURLAsset, _ t: CMTime) async throws -> CGImage {
            let g = AVAssetImageGenerator(asset: a)
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 640, height: 640)
            return try await g.image(at: t).image
        }
        let tick = CMTime(value: 1, timescale: 1000)
        for t in [cut.range.start, max(cut.range.start, cut.times.last!)] {
            let same = similarity(try await frame(original, t + tick), try await frame(n, t - cut.range.start + tick))
            guard same > 80 else { throw CompressionError.message(String(localized: "The result doesn't start or end at the right moment, so it was left untouched.")) }
        }
        if let i = try await contentIdentifier(original), i != (try await contentIdentifier(n)) { throw CompressionError.message(String(localized: "The Live Photo's motion couldn't be kept, so it was left untouched.")) }
        if let before = await Trim.stillTime(original) {
            guard let after = await Trim.stillTime(n), abs(before - cut.range.start.seconds - after) < 0.01 else { throw CompressionError.message(String(localized: "The Live Photo's motion couldn't be kept, so it was left untouched.")) }
        }
    }

    /// Identifier that links the video of a Live Photo to its picture.
    static func contentIdentifier(_ a: AVAsset) async throws -> String? {
        for m in try await a.load(.metadata) where m.identifier == .quickTimeMetadataContentIdentifier { return try await m.load(.stringValue) }
        return nil
    }

    /// What a video says about itself: date, place, camera, software, lens, orientation. Title and caption may be updated: not included here.
    static func information(_ a: AVURLAsset) async throws -> [String: String] {
        var r: [String: String] = [:]
        let movieKeys: [AVMetadataIdentifier: String] = [.quickTimeMetadataCreationDate: "date", .quickTimeMetadataLocationISO6709: "location", .quickTimeUserDataLocationISO6709: "location",
                                                    .quickTimeMetadataMake: "camera", .quickTimeMetadataModel: "model", .quickTimeMetadataSoftware: "software"]
        for m in try await a.load(.metadata) { if let i = m.identifier, let name = movieKeys[i], let v = try await m.load(.stringValue) { r[name] = v } }
        guard let p = try await a.loadTracks(withMediaType: .video).first else { return r }
        for m in try await p.load(.metadata) { if let i = m.identifier?.rawValue, i.contains("lens"), let v = try await m.load(.stringValue) { r["lens" + (i.contains("model") ? "" : " " + i)] = v } }
        let t = try await p.load(.preferredTransform)
        r["orientation"] = "\(Int(t.a)) \(Int(t.b)) \(Int(t.c)) \(Int(t.d))"
        return r
    }

    /// Feeds the samples of a track to the encoder, at its own pace.
    private static func pump(_ input: AVAssetWriterInput, _ next: @escaping () -> Bool) async {
        let queue = DispatchQueue(label: "pump-\(UUID().uuidString)")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let finished = LockedFlag()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData && !finished.isActive {
                    if !next() {
                        finished.isActive = true
                        input.markAsFinished()
                        c.resume()
                        return
                    }
                }
            }
        }
    }
}

/// The internal dates of a MOV or MP4 file (movie and tracks), in seconds since 1904, and the moment of the picture in the video of a Live Photo.
/// Written in place, without moving a byte.
enum MovieDates {
    static let since1904: TimeInterval = 2_082_844_800

    /// The date of the movie; 0 if the original has none.
    static func read(_ f: URL) -> UInt64? {
        guard let h = try? FileHandle(forReadingFrom: f), let (_, d) = try? moov(h), let c = dateFields(d).first else { return nil }
        return readInt(d, c.offset, c.bytes)
    }

    /// The dates of the movie and of each of its tracks.
    static func all(_ f: URL) -> [UInt64]? {
        guard let h = try? FileHandle(forReadingFrom: f), let (_, d) = try? moov(h) else { return nil }
        return dateFields(d).map { readInt(d, $0.offset, $0.bytes) }
    }

    static func write(_ s: UInt64, in f: URL) throws {
        let h = try FileHandle(forUpdating: f)
        defer { try? h.close() }
        guard let (start, d) = try moov(h) else { return }
        for c in dateFields(d) where c.bytes == 8 || s <= UInt64(UInt32.max) {
            let o = (0..<c.bytes).map { UInt8(truncatingIfNeeded: s >> UInt64(8 * (c.bytes - 1 - $0))) }
            try h.seek(toOffset: start + UInt64(c.offset))
            try h.write(contentsOf: Data(o + o))            // creation, then modification
        }
    }

    /// Live Photo: from now on its picture is the frame shown at this moment, in seconds. The camera also notes how the photo lines up with
    /// the video, to go smoothly from one to the other: with a frame of the video itself, there is nothing to line up.
    /// Does nothing if the file is laid out in another way: the moment is a detail, the link between the two is elsewhere.
    static func setStillTime(_ t: Double, in f: URL) throws {
        let h = try FileHandle(forUpdating: f)
        defer { try? h.close() }
        guard let (start, d) = try moov(h), case let movie = boxes(d, 0..<d.count), let header = movie["mvhd"]?.first else { return }
        let scale = readInt(d, header.lowerBound + (d[header.lowerBound] == 1 ? 20 : 12), 4), name = Array("com.apple.quicktime.still-image-time".utf8)
        for track in movie["trak"] ?? [] where Data(d[track]).range(of: Data(name)) != nil {
            let l = boxes(d, track)
            guard let th = l["tkhd"]?.first, let list = l["edts"]?.first.flatMap({ boxes(d, $0)["elst"]?.first }) else { continue }
            // the track waits (an empty piece), then holds a single sample: the wait gives the moment
            let n = d[list.lowerBound] == 1 ? 8 : 4, m = d[th.lowerBound] == 1 ? 8 : 4, wait = list.lowerBound + 8, length = th.lowerBound + (m == 8 ? 28 : 20)
            guard readInt(d, list.lowerBound + 4, 4) == 2, d[(wait + n)..<(wait + 2 * n)].allSatisfy({ $0 == 0xFF }) else { continue }
            let old = readInt(d, wait, n), new = UInt64((t * Double(scale)).rounded())
            for (place, size, v) in [(wait, n, new), (length, m, readInt(d, length, m) - old + new)] {
                try h.seek(toOffset: start + UInt64(place))
                try h.write(contentsOf: Data((0..<size).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * (size - 1 - $0))) }))
            }
            guard let table = l["mdia"]?.first.flatMap({ boxes(d, $0)["minf"]?.first }).flatMap({ boxes(d, $0)["stbl"]?.first }).map({ boxes(d, $0) }), let sizes = table["stsz"]?.first,
                  let place = table["stco"]?.first.map({ readInt(d, $0.lowerBound + 8, 4) }) ?? table["co64"]?.first.map({ readInt(d, $0.lowerBound + 8, 8) }) else { continue }
            let one = Int(readInt(d, sizes.lowerBound + 4, 4)), size = one > 0 ? one : Int(readInt(d, sizes.lowerBound + 12, 4))
            guard size < 10_000 else { continue }
            try h.seek(toOffset: place)
            let sample = [UInt8](try h.read(upToCount: size) ?? Data())
            var p = 0
            while p + 8 <= sample.count, case let e = Int(readInt(sample, p, 4)), e >= 8, p + e <= sample.count {
                if e == 8 + 72 {                // the alignment: nine numbers, a 3 × 3 matrix
                    try h.seek(toOffset: place + UInt64(p + 8))
                    try h.write(contentsOf: Data((0..<9).flatMap { k in withUnsafeBytes(of: (k % 4 == 0 ? 1.0 : 0.0).bitPattern.bigEndian) { Array($0) } }))
                }
                p += e
            }
        }
    }

    /// What is inside a block, by name: the content of each one, without its header.
    private static func boxes(_ d: [UInt8], _ r: Range<Int>) -> [String: [Range<Int>]] {
        var l: [String: [Range<Int>]] = [:], p = r.lowerBound
        while p + 8 <= r.upperBound {
            let t = Int(readInt(d, p, 4))
            guard t >= 8, p + t <= r.upperBound else { break }
            l[String(decoding: d[p + 4..<p + 8], as: UTF8.self), default: []].append(p + 8..<p + t)
            p += t
        }
        return l
    }

    private static func readInt(_ d: [UInt8], _ i: Int, _ n: Int) -> UInt64 { d[i..<i + n].reduce(0) { $0 << 8 | UInt64($1) } }

    /// The "moov" block, which describes the movie, and its place in the file.
    private static func moov(_ h: FileHandle) throws -> (UInt64, [UInt8])? {
        let end = try h.seekToEnd()
        var p: UInt64 = 0
        while p + 8 <= end {
            try h.seek(toOffset: p)
            let e = [UInt8](try h.read(upToCount: 16) ?? Data())
            guard e.count >= 8 else { return nil }
            var t = readInt(e, 0, 4), headerSize: UInt64 = 8
            if t == 1 { guard e.count == 16 else { return nil }; t = readInt(e, 8, 8); headerSize = 16 } else if t == 0 { t = end - p }
            guard t >= headerSize, t <= end - p else { return nil }
            if e[4..<8].elementsEqual("moov".utf8) {
                guard t < 500_000_000 else { return nil }
                try h.seek(toOffset: p + headerSize)
                return (p + headerSize, [UInt8](try h.read(upToCount: Int(t - headerSize)) ?? Data()))
            }
            p += t
        }
        return nil
    }

    /// Where the dates are: mvhd for the movie, tkhd and mdhd for each track.
    private static func dateFields(_ d: [UInt8]) -> [(offset: Int, bytes: Int)] {
        var r: [(offset: Int, bytes: Int)] = []
        func walk(_ a: Int, _ b: Int) {
            var p = a
            while p + 8 <= b {
                let t = Int(readInt(d, p, 4)), name = String(decoding: d[p + 4..<p + 8], as: UTF8.self)
                guard t >= 8, p + t <= b else { return }
                switch name {
                case "trak", "mdia": walk(p + 8, p + t)
                case "mvhd", "tkhd", "mdhd": if t >= 32 { r.append((p + 12, d[p + 8] == 1 ? 8 : 4)) }
                default: break
                }
                p += t
            }
        }
        walk(0, d.count)
        return r
    }
}

/// A flag shared between a task and the screen.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var isActive: Bool {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

/// Counts the frames that can be seen: in some videos they are less than 3 thousandths of a second apart, and
/// the encoder merges them without changing anything on screen.
final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0, lastTime = -1.0
    var value: Int { lock.withLock { n } }
    func record(_ t: Double) { lock.withLock { if n == 0 || abs(t - lastTime) >= 0.003 { n += 1 }; lastTime = t } }
}

final class Memo<V>: @unchecked Sendable {
    private let lock = NSLock()
    private var d: [String: V] = [:]
    func read(_ k: String) -> V? { lock.withLock { d[k] } }
    func set(_ k: String, _ v: V) { lock.withLock { d[k] = v } }
}
