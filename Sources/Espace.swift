// Libérer de la place sans rien jeter : l'animation des Live Photos, les originaux cachés, les grosses vidéos, les RAW.
import Photos
import SwiftUI

enum GenreEspace: String, CaseIterable, Identifiable {
    case live, cache, videos, raw
    var id: String { rawValue }
    var titre: String {
        switch self {
        case .live: return String(localized: "Live Photos")
        case .cache: return String(localized: "Edited Items")
        case .videos: return String(localized: "Videos")
        case .raw: return String(localized: "RAW + JPEG")
        }
    }
    var detail: String {
        switch self {
        case .live: return String(localized: "Turn Live Photos into still photos: choose which ones. Only the motion and sound go. The picture stays untouched, and edits and portrait blur can still be changed.")
        case .cache: return String(localized: "Photos keeps a hidden original of everything you edited. Remove it and keep the version you see; the edit can no longer be undone.")
        case .videos: return String(localized: "Make large videos smaller. Choose a setting, then the videos.")
        case .raw: return String(localized: "Photos taken in two files. Keep just one of them, untouched.")
        }
    }
}

struct Espace: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Navigation.self) private var nav
    @AppStorage("compresser1080") private var petites = false
    @State private var genre: GenreEspace = .live
    @State private var choisis: Set<String> = []
    @State private var apercu: PHAsset?
    @State private var preset = 1
    @State private var garde: Garde = .jpeg

    var body: some View {
        let l = liste, total = l.reduce(Int64(0)) { $0 + gain($1) }
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Picker("Kind", selection: $genre) { ForEach(GenreEspace.allCases) { Text($0.titre).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
                Text(genre.detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
                if genre == .videos { Picker("Setting", selection: $preset) { ForEach(Compresseur.reglagesVideo.indices, id: \.self) { Text(Compresseur.titreVideo(Compresseur.reglagesVideo[$0])).tag($0) } }.pickerStyle(.segmented).fixedSize() }
                if genre == .raw { Picker("Keep", selection: $garde) { Text("JPEG").tag(Garde.jpeg); Text("RAW").tag(Garde.raw) }.pickerStyle(.segmented).fixedSize() }
            }
            .padding(.vertical, 16)
            if l.isEmpty {
                ContentUnavailableView("Nothing Here", systemImage: "checkmark.circle", description: Text(genre == .videos && !petites ? "Videos at 1080p or below keep their full quality. You can change this in Settings." : "Nothing to free up in this category."))
            } else {
                ScrollView {
                    Grille(elements: l, choisis: $choisis, apercu: $apercu) { a in Text("Frees \(Format.taille(gain(a)))") }.padding(20)
                }
                HStack(spacing: 12) {
                    Button(choisis.count == l.count ? "Deselect All" : "Select All") { choisis = choisis.count == l.count ? [] : Set(l.map(\.id)) }
                    Text("\(Format.n(l.count, .element)), up to \(Format.taille(total))").foregroundStyle(.secondary)
                    Spacer()
                    let c = l.filter { choisis.contains($0.id) }
                    Button(c.isEmpty ? String(localized: "Add to Review") : String(localized: "Add \(Format.nombre(c.count)) to Review · \(Format.taille(c.reduce(0) { $0 + gain($1) }))")) { ajouter(c) }
                        .buttonStyle(.borderedProminent).disabled(c.isEmpty).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
        .navigationTitle("Free Up Space")
        .navigationSubtitle("")
        .apercu($apercu, l)
        .onChange(of: genre) { choisis = [] }
    }

    /// Les plus gros gains d'abord ; jamais ce qui est protégé, déjà à compresser ou à jeter.
    private var liste: [PHAsset] {
        biblio.fiches.compactMap { id, f -> (PHAsset, Int64)? in
            let possible: Bool = switch genre {
            case .live: f.live > 0 && f.raw == 0
            case .cache: f.cache > 200_000
            case .videos: true
            case .raw: f.raw > 0 && f.jpeg > 0
            }
            guard possible, let a = biblio.asset(id), !biblio.protegee(id), biblio.choix(id) == nil || biblio.choix(id) == .garder else { return nil }
            if genre == .videos && a.mediaType != .video { return nil }
            if genre == .raw && a.hasAdjustments { return nil }
            if genre == .live && f.cache > 0 && !a.hasAdjustments { return nil }
            if genre == .cache && a.mediaSubtypes.contains(.photoDepthEffect) { return nil }     // le flou d'un portrait serait figé
            let g = gain(a)
            return g > max(100_000, f.total / 20) ? (a, g) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }.map(\.0)
    }

    private func reglage(_ a: PHAsset) -> Reglage? {
        switch genre {
        case .live: return .fixe
        case .cache: return .sansOriginal
        case .videos:                                   // 1080p ou moins : seulement si les réglages de l'app le permettent, et sans changer la taille
            let r = Compresseur.reglagesVideo[preset]
            return max(a.pixelWidth, a.pixelHeight) > 1920 ? r : petites ? Reglage(qualite: r.qualite, cote: 0) : nil
        case .raw: return Reglage(qualite: 100, cote: 0, garde: garde)
        }
    }

    private func gain(_ a: PHAsset) -> Int64 {
        guard let r = reglage(a) else { return 0 }
        let f = biblio.fiche(a)
        return max(0, f.total - Compresseur.estimer(a, r, f))
    }

    private func ajouter(_ l: [PHAsset]) {
        biblio.decider(Dictionary(uniqueKeysWithValues: l.compactMap { a in reglage(a).map { (a.id, Decision?.some(Decision(choix: .compresser, reglage: $0))) } }))
        choisis = []
    }
}
