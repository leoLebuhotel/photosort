// The details of the photo on screen: albums, place, camera, caption. So as not to regret a deletion.
import ImageIO
import Photos
import SwiftUI

struct InfoPanel: View {
    let asset: PHAsset
    @Environment(Library.self) private var library
    @State private var name = ""
    @State private var photoText: PhotoText?
    @State private var details: PhotoDetails.Found?

    var body: some View {
        let f = library.sizes(asset), albums = library.albums(of: asset)
        Form {
            Section {
                row("Name", name)
                row("Date", "\(Format.date(asset.creationDate)) \(Format.time(asset.creationDate))")
                row("Dimensions", "\(asset.pixelWidth) × \(asset.pixelHeight) · \(Format.definition(asset))")
                if asset.mediaType == .video { row("Duration", Format.duration(asset.duration)) }
            }
            if let c = details?.camera, !c.isEmpty {
                Section("Camera") {
                    if let x = c.camera { row("Camera", x) }
                    if let x = c.lens { row("Lens", x) }
                    if let x = c.optics { row("Focal length and aperture", x) }
                    if let x = c.exposure { row("Exposure", x) }
                }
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
                    PlaceButton(coordinate: l.coordinate, name: details?.place)
                    if details?.place != nil { Text(Format.coordinate(l.coordinate)).foregroundStyle(.secondary).textSelection(.enabled) }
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
            name = ""; photoText = nil; details = PhotoDetails.known(asset)
            let r = await Task.detached { (Compressor.name(a), PhotosMetadata.text(a)) }.value
            let d = await PhotoDetails.load(a)
            guard !Task.isCancelled else { return }
            details = d
            (name, photoText) = r
        }
    }

    private func row(_ t: LocalizedStringKey, _ v: String) -> some View { LabeledContent(t) { Text(v).textSelection(.enabled) } }
}
