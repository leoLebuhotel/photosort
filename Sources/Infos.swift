// Les détails de la photo affichée : albums, lieu, appareil, légende. Pour ne pas regretter avant de jeter.
import ImageIO
import Photos
import SwiftUI

struct Infos: View {
    let asset: PHAsset
    @Environment(Bibliotheque.self) private var biblio
    @State private var nom = ""
    @State private var textes: Textes?

    var body: some View {
        let f = biblio.fiche(asset), albums = biblio.albums(de: asset)
        Form {
            Section {
                rang("Name", nom)
                rang("Date", "\(Format.date(asset.creationDate)) \(Format.heure(asset.creationDate))")
                rang("Dimensions", "\(asset.pixelWidth) × \(asset.pixelHeight)")
                if asset.mediaType == .video { rang("Duration", Format.duree(asset.duration)) }
            }
            Section("Albums") {
                if albums.isEmpty { Text("Not in an album").foregroundStyle(.secondary) }
                ForEach(albums) { Text($0.titre) }
            }
            let noms = biblio.gens.noms.filter { biblio.gens.photos[$0.key]?.contains(asset.localIdentifier) == true }.values.sorted()
            if !noms.isEmpty { Section("People") { Text(noms.formatted(.list(type: .and).locale(Format.langue))) } }
            if let t = textes, !t.vide {
                Section("Caption") {
                    if !t.description.isEmpty { Text(t.description) }
                    if !t.keywords.isEmpty { Text(t.keywords.joined(separator: ", ")).foregroundStyle(.secondary) }
                }
            }
            if let l = asset.location {
                Section("Location") {
                    if let u = URL(string: "maps://?ll=\(l.coordinate.latitude),\(l.coordinate.longitude)&q=\(l.coordinate.latitude),\(l.coordinate.longitude)") { Link("Show in Maps", destination: u) }
                }
            }
            Section("Storage") {
                rang("Total", Format.taille(f.total))
                if f.live > 0 { rang("Live Photo motion", Format.taille(f.live)) }
                if f.raw > 0 { rang("RAW", Format.taille(f.raw)) }
                if f.cache > 0 { rang("Original before editing", Format.taille(f.cache)) }
            }
        }
        .formStyle(.grouped)
        .task(id: asset.localIdentifier) {
            let a = asset
            nom = ""; textes = nil
            let r = await Task.detached { (Compresseur.nom(a), PhotosRecent.textes(a)) }.value
            guard !Task.isCancelled else { return }
            (nom, textes) = r
        }
    }

    private func rang(_ t: LocalizedStringKey, _ v: String) -> some View { LabeledContent(t) { Text(v).textSelection(.enabled) } }
}
