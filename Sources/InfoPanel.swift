// The details of the photo on screen: albums, place, camera, caption. So as not to regret a deletion.
import ImageIO
import Photos
import SwiftUI

struct InfoPanel: View {
    let asset: PHAsset
    @Environment(Library.self) private var library
    @State private var name = ""
    @State private var photoText: PhotoText?

    var body: some View {
        let f = library.sizes(asset), albums = library.albums(of: asset)
        Form {
            Section {
                row("Name", name)
                row("Date", "\(Format.date(asset.creationDate)) \(Format.time(asset.creationDate))")
                row("Dimensions", "\(asset.pixelWidth) × \(asset.pixelHeight)")
                if asset.mediaType == .video { row("Duration", Format.duration(asset.duration)) }
            }
            Section("Albums") {
                if albums.isEmpty { Text("Not in an album").foregroundStyle(.secondary) }
                ForEach(albums) { Text($0.title) }
            }
            let names = library.peopleIndex.names.filter { library.peopleIndex.photos[$0.key]?.contains(asset.localIdentifier) == true }.values.sorted()
            if !names.isEmpty { Section("People") { Text(names.formatted(.list(type: .and).locale(Format.locale))) } }
            if let t = photoText, !t.isEmpty {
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
                row("Total", Format.size(f.total))
                if f.live > 0 { row("Live Photo motion", Format.size(f.live)) }
                if f.raw > 0 { row("RAW", Format.size(f.raw)) }
                if f.hiddenOriginal > 0 { row("Original before editing", Format.size(f.hiddenOriginal)) }
            }
        }
        .formStyle(.grouped)
        .task(id: asset.localIdentifier) {
            let a = asset
            name = ""; photoText = nil
            let r = await Task.detached { (Compressor.name(a), PhotosMetadata.text(a)) }.value
            guard !Task.isCancelled else { return }
            (name, photoText) = r
        }
    }

    private func row(_ t: LocalizedStringKey, _ v: String) -> some View { LabeledContent(t) { Text(v).textSelection(.enabled) } }
}
