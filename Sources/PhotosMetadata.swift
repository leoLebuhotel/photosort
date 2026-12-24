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

    /// Is all of it in the new item? What can't be read back counts as lost.
    func isKept(in n: PhotoText?) -> Bool {
        isEmpty || n.map { $0.title == title && $0.description == description && Set(keywords).isSubset(of: $0.keywords) } == true
    }
}

enum PhotosMetadata {
    static let canReadText = PHAsset.instancesRespond(to: NSSelectorFromString("extendedMetadata"))
    static let canWriteText = PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("setCaption:"))
        && PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("addKeyword:"))
    private static let canReadTitle = PHAsset.instancesRespond(to: NSSelectorFromString("title"))
    private static let canWriteTitle = PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("setTitle:"))
    private static let canReadSize = PHAssetResource.instancesRespond(to: NSSelectorFromString("dataSize"))

    /// Title, caption and keywords; nil if this version of macOS gives none of them. Call it off the main thread.
    static func text(_ a: PHAsset) -> PhotoText? {
        guard !(a is DemoAsset) else { return nil }
        let title = canReadTitle ? a.value(forKey: "title") as? String ?? "" : ""
        guard canReadText, let m = a.value(forKey: "extendedMetadata") as? NSObject else { return title.isEmpty ? nil : PhotoText(title: title) }
        return PhotoText(title: title, description: m.value(forKey: "caption") as? String ?? "", keywords: (m.value(forKey: "keywords") as? [String] ?? []).sorted())
    }

    /// Call it inside a change block.
    static func apply(_ t: PhotoText, to r: PHAssetChangeRequest) {
        if canWriteTitle, !t.title.isEmpty { r.setValue(t.title, forKey: "title") }
        guard canWriteText else { return }
        if !t.description.isEmpty { r.setValue(t.description, forKey: "caption") }
        for k in t.keywords { r.perform(NSSelectorFromString("addKeyword:"), with: k) }
    }

    static func bytes(_ r: PHAssetResource) -> Int64 {
        if canReadSize, let n = r.value(forKey: "dataSize") as? NSNumber { return n.int64Value }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }
}
