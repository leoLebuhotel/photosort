// What Photos can do since macOS 27: caption, keywords and file sizes, officially.
// The tools used here are those of macOS 26, so the functions are called by name, after checking
// that they exist. Documentation: developer.apple.com/documentation/photos/phassetextendedmetadata
import Photos

/// Title, caption and keywords typed in Photos.
struct PhotoText: Codable, Equatable {
    var title: String = ""
    var description: String = ""
    var keywords: [String] = []
    var isEmpty: Bool { title.isEmpty && description.isEmpty && keywords.isEmpty }
}

enum PhotosMetadata {
    static let canReadText = PHAsset.instancesRespond(to: NSSelectorFromString("extendedMetadata"))
    static let canWriteText = PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("setCaption:"))
        && PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("addKeyword:"))
    private static let canReadSize = PHAssetResource.instancesRespond(to: NSSelectorFromString("dataSize"))

    /// Caption and keywords; nil if this version of macOS doesn't give them. Call it off the main thread.
    static func text(_ a: PHAsset) -> PhotoText? {
        guard canReadText, !(a is DemoAsset), let m = a.value(forKey: "extendedMetadata") as? NSObject else { return nil }
        return PhotoText(description: m.value(forKey: "caption") as? String ?? "", keywords: (m.value(forKey: "keywords") as? [String] ?? []).sorted())
    }

    /// Call it inside a change block.
    static func apply(_ t: PhotoText, to r: PHAssetChangeRequest) {
        guard canWriteText else { return }
        if !t.description.isEmpty { r.setValue(t.description, forKey: "caption") }
        for k in t.keywords { r.perform(NSSelectorFromString("addKeyword:"), with: k) }
    }

    static func bytes(_ r: PHAssetResource) -> Int64 {
        if canReadSize, let n = r.value(forKey: "dataSize") as? NSNumber { return n.int64Value }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }
}
