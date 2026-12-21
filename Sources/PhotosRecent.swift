// Ce que Photos sait faire depuis macOS 27 : légende, mots-clés et taille des fichiers, officiellement.
// Les outils installés ici sont ceux de macOS 26 : les fonctions sont donc appelées par leur nom, après avoir vérifié
// qu'elles existent. Documentation : developer.apple.com/documentation/photos/phassetextendedmetadata
import Photos

/// Titre, légende et mots-clés saisis dans Photos.
struct Textes: Codable, Equatable {
    var title: String = ""
    var description: String = ""
    var keywords: [String] = []
    var vide: Bool { title.isEmpty && description.isEmpty && keywords.isEmpty }
}

enum PhotosRecent {
    static let litTextes = PHAsset.instancesRespond(to: NSSelectorFromString("extendedMetadata"))
    static let ecritTextes = PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("setCaption:"))
        && PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString("addKeyword:"))
    private static let litTaille = PHAssetResource.instancesRespond(to: NSSelectorFromString("dataSize"))

    /// Légende et mots-clés ; nil si cette version de macOS ne les donne pas. À appeler hors du fil principal.
    static func textes(_ a: PHAsset) -> Textes? {
        guard litTextes, !(a is ElementDemo), let m = a.value(forKey: "extendedMetadata") as? NSObject else { return nil }
        return Textes(description: m.value(forKey: "caption") as? String ?? "", keywords: (m.value(forKey: "keywords") as? [String] ?? []).sorted())
    }

    /// À appeler dans un bloc de modification.
    static func poser(_ t: Textes, sur r: PHAssetChangeRequest) {
        guard ecritTextes else { return }
        if !t.description.isEmpty { r.setValue(t.description, forKey: "caption") }
        for k in t.keywords { r.perform(NSSelectorFromString("addKeyword:"), with: k) }
    }

    static func octets(_ r: PHAssetResource) -> Int64 {
        if litTaille, let n = r.value(forKey: "dataSize") as? NSNumber { return n.int64Value }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }
}
