// Another key photo for a Live Photo: one of the frames of its motion becomes its picture, with the date, place and camera of the original.
// The motion can stay, linked to its new picture, or go away. A frame has fewer pixels than a photo: this is said before confirming.
import AVFoundation
import ImageIO
import Photos
import UniformTypeIdentifiers

extension Compressor {
    /// A photo edited in Photos is left alone: its edit was made for the original picture.
    static func canChooseKeyPhoto(_ a: PHAsset, _ f: FileSizes) -> Bool {
        a.mediaType == .image && a.mediaSubtypes.contains(.photoLive) && f.live > 0 && f.raw == 0 && !a.hasAdjustments
    }

    /// About what a frame weighs once written, before it is known: 1440 × 1920 on recent iPhones, from 200 to 800 KB.
    static let keyPhotoBytes: Int64 = 500_000

    /// Reads frames exactly, and in full: the video of a Live Photo has a margin that players hide. With it, a frame has the same framing as the photo.
    static func frameReader(_ a: AVAsset) -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: a)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        g.appliesPreferredTrackTransform = true
        g.apertureMode = .encodedPixels
        return g
    }

    /// The frame on screen at this moment. `t` is the start of a frame: a millisecond later, rounding can't give the one before.
    static func frame(_ g: AVAssetImageGenerator, at t: Double) async throws -> CGImage { try await g.image(at: CMTime(seconds: t + 0.001, preferredTimescale: 60_000)).image }

    /// Writes this frame as a photo, with everything the original says about itself, then reads it back.
    static func writeKeyPhoto(_ image: CGImage, original: URL, output: URL, date: Date?) throws {
        guard let s = CGImageSourceCreateWithURL(original as CFURL, nil) else { throw CompressionError.message(String(localized: "This photo can't be read.")) }
        guard let d = CGImageDestinationCreateWithURL(output as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw CompressionError.message(String(localized: "The file can't be written.")) }
        let all = CGImageSourceCopyPropertiesAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), nil) as? [CFString: Any] ?? [:]
        var p = all.filter { [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary].contains($0.key) }
        // what describes the pixels of the original isn't true anymore; the frame is already upright
        var exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        for k in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifSubjectArea, kCGImagePropertyExifColorSpace] { exif[k] = nil }
        for k in [kCGImagePropertyTIFFOrientation, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { tiff[k] = nil }
        exif.merge(missingExif(original, date: date, isScreenshot: false)) { a, _ in a }
        p[kCGImagePropertyExifDictionary] = exif; p[kCGImagePropertyTIFFDictionary] = tiff
        p[kCGImagePropertyOrientation] = 1
        p[kCGImageDestinationLossyCompressionQuality] = 0.9
        CGImageDestinationAddImage(d, image, p as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw CompressionError.message(String(localized: "The file can't be written.")) }
        // what the person wrote; not the faces noted in the file, nor its settings: they were for the original picture
        try restoreMetadata(output, with: original) { path in ["dc:", "photoshop:", "Iptc4xmp", "xmpRights:", "xmp:Rating", "lr:"].contains { path.hasPrefix($0) } }

        try restoreCameraNotes(output, from: original, onlyNotes: true)
        guard keepsCameraNotes(output, original) else { throw notesError }

        guard let r = thumbnail(output), r.width == image.width, r.height == image.height, similarity(image, r) > 90 else { throw CompressionError.message(String(localized: "The result can't be read.")) }
        let lost = changedFields(imageMetadata(original), imageMetadata(output)).filter { $0 != "TIFF.Orientation" }
        guard lost.isEmpty else { throw CompressionError.message(String(localized: "Some information would be lost (\(lost.prefix(4).joined(separator: ", "))), so it was left untouched.")) }
    }
}

extension CompressionJob {
    /// The new picture and, if it stays, the motion that goes with it.
    nonisolated static func newKeyPhoto(_ s: Compressor.Sources, at t: Double, keepsMotion: Bool, _ uuid: String, date: Date?) async throws -> (photo: URL, motion: URL?) {
        guard let v = s.motion else { throw CompressionError.message(String(localized: "The frame you chose wasn't found, so it was left untouched.")) }
        let f = Compressor.folder.appendingPathComponent("\(uuid).heic")
        try? FileManager.default.removeItem(at: f)
        do {
            let image = try await Compressor.frame(Compressor.frameReader(AVURLAsset(url: v)), at: t)
            try await Task.detached(priority: .utility) { try Compressor.writeKeyPhoto(image, original: s.mainFile, output: f, date: date) }.value
            return (f, keepsMotion ? try await copyMotion(s, uuid, with: f, stillTime: t) : nil)
        } catch { try? FileManager.default.removeItem(at: f); throw error }
    }
}
