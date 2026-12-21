// Photos semblables et doublons, un groupe à la fois. La photo conseillée est à gauche, en grand, toujours visible.
// Seules celles qui lui ressemblent vraiment sont proposées à la suppression ; les autres restent.
// ↓ ou Entrée : valider ; → : tout garder ; ← : tout jeter ; 1…9 : changer une photo ; Espace : comparer en grand.
import Photos
import SwiftUI

struct Groupes: View {
    let doublons: Bool
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Navigation.self) private var nav
    @State private var liste: [Groupe] = []
    @State private var position = 0
    @State private var garder: Set<String> = []
    @State private var compare: PHAsset?
    @State private var survol: String?
    @State private var faits: [Int: [String]] = [:]
    @AppStorage("visages") private var visages = true
    @FocusState private var focus: Bool

    private var groupe: Groupe? { position < liste.count ? liste[position] : nil }
    private func elements(_ g: Groupe) -> [PHAsset] { ([g.meilleure] + g.ids.filter { $0 != g.meilleure }).compactMap { biblio.asset($0) } }

    var body: some View {
        Group {
            if let g = groupe { scene(g) } else if analyse.comparaison || (analyse.enCours && liste.isEmpty) {
                ContentUnavailableView { ProgressView() } description: { Text("Looking for photos that look alike…") }
            } else {
                ContentUnavailableView {
                    Label(doublons ? "No Duplicates Left" : "No Similar Photos Left", systemImage: "checkmark.circle")
                } description: { Text("New photos are checked automatically.") } actions: {
                    if biblio.bilan.nombre > 0 { Button("Review \(Format.n(biblio.bilan.nombre, .element))") { nav.destination = .revue }.buttonStyle(.borderedProminent) }
                }
            }
        }
        .navigationTitle(doublons ? Text("Duplicates") : Text("Similar Photos"))
        .navigationSubtitle(groupe == nil ? "" : String(localized: "Group \(Format.nombre(position + 1)) of \(Format.nombre(liste.count))"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { biblio.annuler() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!biblio.peutAnnuler).help("Undo the last choice (↑ or ⌘Z)")
                Toggle(isOn: $visages) { Label("Faces", systemImage: "face.smiling") }.help("Show faces close up")
            }
        }
        .focusable().focused($focus).focusEffectDisabled()
        .onKeyPress(phases: .down, action: touche)
        .onAppear { preparer(); DispatchQueue.main.async { focus = true } }
        .onChange(of: analyse.comparaison) { if !analyse.comparaison { completer() } }
        .onChange(of: biblio.retour.n) { revenir() }
    }

    private func scene(_ g: Groupe) -> some View {
        let l = elements(g)
        return VStack(spacing: 0) {
            if let compare, let premiere = l.first {
                Comparer(a: premiere, b: compare) { self.compare = nil }.padding(.bottom, -90)
            } else {
                GeometryReader { geo in
                    HStack(alignment: .top, spacing: 14) {
                        if let a = l.first { tuile(a, 1, g, grande: true).frame(width: geo.size.width * (l.count == 2 ? 0.5 : 0.46)) }
                        ScrollView {
                            let c = l.count <= 3 ? 1 : l.count <= 7 ? 2 : 3
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: c), spacing: 12) {
                                ForEach(Array(l.dropFirst().enumerated()), id: \.element.localIdentifier) { i, a in
                                    tuile(a, i + 2, g, grande: false).frame(height: c == 1 ? (geo.size.height - 12 * CGFloat(l.count - 2)) / CGFloat(max(1, l.count - 1)) - 2 : max(170, (geo.size.width * 0.5 / CGFloat(c)) * 0.86))
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            barre(g, l)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func tuile(_ a: PHAsset, _ n: Int, _ g: Groupe, grande: Bool) -> some View {
        let id = a.localIdentifier, garde = garder.contains(id)
        return Button { basculer(id) } label: {
            VStack(spacing: 6) {
                VueImage(asset: a)
                    .opacity(garde ? 1 : 0.45)
                    .overlay(alignment: .bottomTrailing) { if visages && a.mediaType == .image, let v = analyse.visages(id).max(by: { $0.h < $1.h }), v.h > 0.03 { VueVisage(asset: a, visage: v).frame(width: grande ? 110 : 56, height: grande ? 110 : 56).padding(6) } }
                HStack(spacing: 6) {
                    Image(systemName: garde ? "checkmark.circle.fill" : "trash.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, garde ? .green : .red).font(.title3)
                    Text(garde ? "Keep" : "Delete").fontWeight(.medium)
                    if id == g.meilleure { Text("Best").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(.tint.opacity(0.18), in: Capsule()) }
                    if biblio.estFavori(a) { Image(systemName: "heart.fill").foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if grande || n < 10 { Text(verbatim: grande ? "\(Format.heure(a.creationDate)) · \(a.pixelWidth) × \(a.pixelHeight) · \(Format.taille(biblio.taille(a)))" : "\(n)").foregroundStyle(.secondary).lineLimit(1) }
                }
                .font(.callout)
            }
            .padding(8)
            .background(garde ? AnyShapeStyle(.background) : AnyShapeStyle(.red.opacity(0.08)), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(garde ? Color.green.opacity(0.7) : .red.opacity(0.35), lineWidth: garde ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { survol = id } }
        .accessibilityLabel(Format.description(a) + (id == g.meilleure ? ", " + String(localized: "Best") : ""))
        .accessibilityValue(garde ? "Keep" : "Delete")
        .accessibilityHint("Switches between keep and delete")
    }

    private func barre(_ g: Groupe, _ l: [PHAsset]) -> some View {
        let jetes = l.filter { !garder.contains($0.localIdentifier) }, o = jetes.reduce(Int64(0)) { $0 + biblio.taille($1) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.date(l.first?.creationDate)).font(.callout.weight(.medium))
                if garder.isEmpty { Label("Nothing is kept", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                else { Text(jetes.isEmpty ? String(localized: "Everything is kept") : String(localized: "Keep \(Format.nombre(l.count - jetes.count)), delete \(Format.nombre(jetes.count)) · \(Format.taille(o))")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Compare") { comparer() }.help("Compare in full size (Space)").disabled(l.count < 2)
            Button("Keep All") { tout(garder: true) }.help("Keep the whole group (→)")
            Button("Confirm") { valider() }.buttonStyle(.borderedProminent).help("Confirm this group (↓ or Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Actions

    private func touche(_ k: KeyPress) -> KeyPress.Result {
        guard k.modifiers.isDisjoint(with: [.command, .option, .control]), let g = groupe else { return .ignored }
        switch k.key {
        case .downArrow, .return: valider()
        case .rightArrow: tout(garder: true)
        case .leftArrow: tout(garder: false)
        case .upArrow: biblio.annuler()
        case .space: comparer()
        case .escape: if compare == nil { return .ignored }; compare = nil
        default:
            guard let n = Int(k.characters), n >= 1 else { return .ignored }
            let l = elements(g)
            if n <= l.count { basculer(l[n - 1].localIdentifier) }
        }
        return .handled
    }

    private func comparer() {
        guard compare == nil, let g = groupe else { compare = nil; return }
        let l = elements(g).dropFirst()
        compare = l.first { $0.localIdentifier == survol } ?? l.first
    }

    private func basculer(_ id: String) { if garder.contains(id) { garder.remove(id) } else { garder.insert(id) } }

    private func tout(garder g: Bool) {
        guard let x = groupe else { return }
        garder = g ? Set(x.ids) : []
        valider()
    }

    private func valider() {
        guard let g = groupe else { return }
        let l = elements(g).map(\.localIdentifier)
        // l'exemplaire qui reste est vérifié dans Photos juste avant la suppression des autres
        let ref = garder.contains(g.meilleure) ? g.meilleure : l.first { garder.contains($0) }
        var m: [String: Decision?] = [:]
        for id in l {
            if garder.contains(id) { if biblio.choix(id) != .compresser { m[id] = Decision(choix: .garder) } }
            else { m[id] = Decision(choix: .jeter, raison: doublons ? .doublon : .semblable, reference: ref) }
        }
        faits[position] = l
        biblio.decider(m)
        compare = nil
        position += 1
        proposer()
    }

    private func preparer() {
        liste = analyse.groupesAVoir(biblio, doublons: doublons).sorted { gain($0) > gain($1) }
        position = 0
        faits = [:]
        proposer()
    }

    /// Une analyse vient de finir : les groupes déjà passés et celui à l'écran ne bougent pas.
    private func completer() {
        if liste.isEmpty { return preparer() }
        let vus = Set(liste.prefix(position + 1).flatMap(\.ids))
        liste = Array(liste.prefix(position + 1)) + analyse.groupesAVoir(biblio, doublons: doublons).filter { vus.isDisjoint(with: $0.ids) }.sorted { gain($0) > gain($1) }
    }

    private func gain(_ g: Groupe) -> Int64 { g.proches.reduce(0) { $0 + (biblio.asset($1).map { biblio.taille($0) } ?? 0) } }

    private func proposer() {
        guard let g = groupe else { garder = []; return }
        garder = Set(g.ids.filter { !g.proches.contains($0) || biblio.choix($0) == .garder || biblio.choix($0) == .compresser })
        Images.prechauffer(liste.dropFirst(position + 1).prefix(1).flatMap { elements($0) }, pixels: 1024)
    }

    private func revenir() {
        let ids = Set(biblio.retour.ids)
        guard let p = faits.filter({ !ids.isDisjoint(with: $0.value) }).keys.max() else { return }
        faits[p] = nil
        position = p
        compare = nil
        proposer()
    }
}

/// Le visage le plus grand, de près : yeux fermés et flou se voient tout de suite.
struct VueVisage: View {
    let asset: PHAsset
    let visage: Visage
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill) } else { Color.clear }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { if image != nil { RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.8), lineWidth: 1.5) } }
        .shadow(color: .black.opacity(image == nil ? 0 : 0.3), radius: 4)
        .accessibilityHidden(true)
        .task(id: asset.localIdentifier) {
            let a = asset, v = visage
            image = nil
            let im = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let i = Images.locale(a, cote: 2048) else { return nil }
                let L = Double(i.width), H = Double(i.height), c = max(v.l * L, v.h * H) * 1.5
                return i.cropping(to: CGRect(x: v.x * L - c / 2, y: (1 - v.y) * H - c / 2, width: c, height: c).intersection(CGRect(x: 0, y: 0, width: L, height: H)))
            }.value
            if !Task.isCancelled { image = im }
        }
    }
}
