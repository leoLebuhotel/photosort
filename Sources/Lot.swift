// Les photos semblables d'une photo du tri, décidées ensemble : une par une en grand, ou toutes dans une grille ; chacune gardée, à supprimer ou à compresser.
// C'est un brouillon : rien n'est enregistré avant « Suivant », dans la grille. Quitter le groupe ne change rien.
import Photos
import SwiftUI

struct Lot {
    let principale: String              // la photo du tri d'où l'on vient, toujours la première
    let ids: [String]
    let doublons: Bool
    let meilleure: String?
    private let deja: [String: Decision]
    private(set) var choix: [String: Decision]
    private(set) var fixes: Set<String>             // Live Photos dont on retire l'animation, gardées ou compressées
    private var avant: [(choix: [String: Decision], fixes: Set<String>, vue: String?)] = []
    var vue: String? {                  // la photo ouverte en grand ; nil : la grille
        didSet { if let vue { derniere = vue } else { grilleVue = true } }
    }
    private var derniere: String?
    private var grilleVue: Bool

    /// En revenant de la grille : la photo où l'on en était.
    var reprise: String { derniere ?? principale }
    /// On vient d'ouvrir le groupe et rien n'est choisi : en sortir ne perd rien.
    var intact: Bool { !grilleVue && !peutAnnuler }

    /// Tout est gardé au départ, sauf ce qui a déjà un choix.
    init(principale: String, ids: [String], grille: Bool = false, doublons: Bool = false, meilleure: String? = nil, deja: [String: Decision] = [:], fixes: Set<String> = []) {
        self.principale = principale
        self.ids = [principale] + ids.filter { $0 != principale }
        self.doublons = doublons
        self.meilleure = meilleure
        self.deja = deja
        choix = [:]
        self.fixes = fixes
        vue = grille ? nil : principale
        grilleVue = grille
        for id in self.ids { poser(id, deja[id] ?? Decision(choix: .garder)) }
    }

    func etat(_ id: String) -> Choix { choix[id]?.choix ?? .garder }
    var peutAnnuler: Bool { !avant.isEmpty }

    mutating func marquer(_ id: String, _ c: Choix, reglage: Reglage? = nil) {
        avant.append((choix, fixes, vue))
        poser(id, Decision(choix: c, reglage: reglage))
    }

    /// Une photo rendue fixe, image intacte, est une photo gardée sans son animation.
    private mutating func poser(_ id: String, _ d: Decision) {
        choix[id] = d.reglage == .fixe ? Decision(choix: .garder) : d
        guard d.choix == .compresser, let r = d.reglage, r.garde == nil else { return }
        if r.sansLive == true { fixes.insert(id) } else { fixes.remove(id) }
    }

    /// Retire l'animation d'une Live Photo, ou la remet, quel que soit le choix pour l'image.
    mutating func basculerFixe(_ id: String) {
        avant.append((choix, fixes, vue))
        if fixes.remove(id) == nil { fixes.insert(id) }
    }

    /// Le choix complet, animation comprise.
    func final(_ id: String) -> Decision {
        let d = choix[id] ?? Decision(choix: .garder)
        switch d.choix {
        case .jeter: return d
        case .garder: return fixes.contains(id) ? Decision(choix: .compresser, reglage: .fixe) : d
        case .compresser: return fixes.contains(id) ? Decision(choix: .compresser, reglage: (d.reglage ?? Reglage(qualite: 60, cote: 0)).avec(sansLive: true)) : Decision(choix: .compresser, reglage: d.reglage?.avec(sansLive: false))
        }
    }

    /// Tout garder laisse à compresser ce qui l'était.
    mutating func tout(_ c: Choix) {
        avant.append((choix, fixes, vue))
        for id in ids where etat(id) != c && !(c == .garder && etat(id) == .compresser) { choix[id] = Decision(choix: c) }
    }

    mutating func annuler() { if let a = avant.popLast() { (choix, fixes, vue) = a } }

    /// La photo d'après ; après la dernière, la grille.
    mutating func avancer() {
        vue = vue.flatMap { ids.firstIndex(of: $0) }.flatMap { ids.indices.contains($0 + 1) ? ids[$0 + 1] : nil }
        if vue == nil { derniere = nil }
    }

    /// Ce qui sera enregistré. Une photo supprimée retient celle qui reste : Photo Sort vérifie qu'elle est encore là juste avant de supprimer.
    func decisions(presents: Set<String>, raison: Raison? = nil) -> [String: Decision] {
        let l = ids.filter { presents.contains($0) }, gardees = l.filter { etat($0) == .garder }
        let reste = gardees.first { $0 == meilleure } ?? gardees.first ?? l.first { etat($0) == .compresser }
        var m: [String: Decision] = [:]
        for id in l {
            var d = final(id)
            if d.choix == .jeter {
                // aucune ne reste : elle est jetée pour elle-même
                d.raison = reste == nil ? (id == principale ? raison : nil) : doublons ? .doublon : .semblable
                d.reference = reste
            } else if id != principale, let x = deja[id], x.choix == d.choix, x.reglage == d.reglage { continue }
            m[id] = d
        }
        return m
    }
}

/// La grille : toutes les photos à la fois. Sous chacune, son choix ; un clic sur l'image l'ouvre en grand.
struct GrilleLot: View {
    let lot: Lot
    let elements: [PHAsset]
    @Binding var survol: String?
    let ouvrir: (PHAsset) -> Void
    let joue: Bool                      // L maintenue : la Live Photo sous le pointeur joue
    let marquer: (PHAsset, Choix) -> Void
    let fixer: (PHAsset) -> Void
    let tout: (Choix) -> Void
    let uneParUne: () -> Void
    let quitter: () -> Void
    let valider: () -> Void
    @Environment(Bibliotheque.self) private var biblio

    private let ecart: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Choose Keep or Delete under each photo. Click a photo to see it in full.").font(.callout).foregroundStyle(.secondary)
                Button(action: uneParUne) {
                    HStack(spacing: 6) {
                        Label("One by One", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                        Text(Action.grille.touche.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .help("See them one by one, in full")
            }
            .padding(.top, 12).padding(.horizontal, 20)
            GeometryReader { g in
                let zone = CGSize(width: g.size.width - 40, height: g.size.height - 28), (c, h) = disposition(zone)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ecart), count: c), spacing: ecart) {
                        ForEach(Array(elements.enumerated()), id: \.element.localIdentifier) { i, a in tuile(a, i + 1).frame(height: h) }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            barre
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    /// Les photos aussi grandes que possible, toutes visibles ; s'il y en a trop, on fait défiler.
    private func disposition(_ s: CGSize) -> (Int, CGFloat) {
        let n = max(1, elements.count), forme = elements.first.map { CGFloat(max(1, $0.pixelWidth)) / CGFloat(max(1, $0.pixelHeight)) } ?? 1
        var mieux: (c: Int, h: CGFloat, taille: CGFloat) = (1, 0, 0)
        for c in 1...n {
            let l = (s.width - ecart * CGFloat(c - 1)) / CGFloat(c), rangs = (n + c - 1) / c
            let h = (s.height - ecart * CGFloat(rangs - 1)) / CGFloat(rangs)
            if l < 285 && c > 1 { break }
            let t = min((l - 16) / forme, h - 60)
            if t > mieux.taille { mieux = (c, h, t) }
        }
        if mieux.taille >= 150 { return (mieux.c, mieux.h) }
        return (max(1, Int((s.width + ecart) / (285 + ecart))), 270)
    }

    private func tuile(_ a: PHAsset, _ n: Int) -> some View {
        let id = a.localIdentifier, e = lot.etat(id), live = a.mediaSubtypes.contains(.photoLive), fixe = lot.fixes.contains(id), couleur: Color = e == .garder ? .green : e == .jeter ? .red : .blue
        return VStack(spacing: 8) {
            Button { ouvrir(a) } label: {
                VueImage(asset: a)
                    .opacity(e == .jeter ? 0.4 : 1)
                    .overlay { if joue && survol == id && live { VueLive(asset: a, joue: true, son: true).allowsHitTesting(false) } }
                    .overlay(alignment: .topLeading) { marques(a, n).padding(4) }
                    .overlay(alignment: .topTrailing) {
                        if survol == id { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.bold)).padding(7).background(.regularMaterial, in: Circle()).padding(4) }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("See this photo in full, with every sorting command (Space)")
            .accessibilityLabel(Format.description(a))
            HStack(spacing: 6) {
                BoutonEtat("Delete", "trash", .red, e == .jeter) { marquer(a, .jeter) }
                BoutonEtat("Keep", "checkmark", .green, e == .garder) { marquer(a, .garder) }
                BoutonEtat(nil, "arrow.down.right.and.arrow.up.left", .blue, e == .compresser) { marquer(a, .compresser) }
                    .disabled(biblio.protegee(id))
                    .help(biblio.protegee(id) ? "Protected: never compressed" : "Compress (↓)").accessibilityLabel("Compress")
                if live && biblio.fiche(a).raw == 0 {
                    BoutonEtat(nil, fixe ? "livephoto.slash" : "livephoto", .orange, fixe) { fixer(a) }
                        .disabled(biblio.protegee(id))
                        .help(fixe ? "The motion will be removed. Click to keep it (L)." : "Remove the motion, keep the picture (L). Hold L to watch it, with sound.")
                        .accessibilityLabel("Remove Live Photo Motion")
                }
            }
        }
        .padding(8)
        .background(e == .jeter ? AnyShapeStyle(.red.opacity(0.08)) : AnyShapeStyle(.background), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(couleur.opacity(0.75), lineWidth: 2).allowsHitTesting(false))
        .onHover { if $0 { survol = id } else if survol == id { survol = nil } }
    }

    private func marques(_ a: PHAsset, _ n: Int) -> some View {
        let id = a.localIdentifier
        return HStack(spacing: 5) {
            if n < 10 { Text(verbatim: "\(n)").foregroundStyle(.secondary) }
            if id == lot.principale { Text("Main Photo") }
            if id == lot.meilleure { Text("Best") }
            if biblio.fiche(a).raw > 0 { Text("RAW") }
            if a.mediaType == .video { Text(Format.duree(a.duration)) }
            if biblio.estFavori(a) { Image(systemName: "heart.fill").accessibilityLabel("Favorite") }
        }
        .font(.caption.weight(.semibold)).lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
    }

    private var barre: some View {
        let jetes = elements.filter { lot.etat($0.localIdentifier) == .jeter }, o = elements.reduce(Int64(0)) { $0 + biblio.gain($1, lot.final($1.localIdentifier)) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if jetes.count == elements.count { Label("Nothing is kept", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                else { Text(jetes.isEmpty ? String(localized: "Everything is kept") : String(localized: "Keep \(Format.nombre(elements.count - jetes.count)), delete \(Format.nombre(jetes.count)) · \(Format.taille(o))")) }
                Text("Nothing is decided until you click Next Photo.").font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Main Photo Only") { quitter() }.help("Leave the similar photos as they are and decide only on the main photo (Esc)")
            Divider().frame(height: 22)
            Button("Delete All") { tout(.jeter) }
            Button("Keep All") { tout(.garder) }
            Button("Next Photo") { valider() }.buttonStyle(.borderedProminent).help("Save these choices and go to the next photo (Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }
}

/// Un choix sous une photo : rempli de sa couleur quand c'est celui de la photo.
private struct BoutonEtat: View {
    let titre: LocalizedStringKey?, icone: String, couleur: Color, actif: Bool, action: () -> Void
    init(_ t: LocalizedStringKey?, _ i: String, _ c: Color, _ a: Bool, _ f: @escaping () -> Void) { titre = t; icone = i; couleur = c; actif = a; action = f }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icone).fontWeight(.semibold).foregroundStyle(actif ? .white : couleur)
                if let titre { Text(titre).fontWeight(actif ? .semibold : .regular) }
            }
            .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal: titre == nil, vertical: true)
            .frame(maxWidth: titre == nil ? nil : .infinity)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .foregroundStyle(actif ? .white : .primary)
            .background(actif ? AnyShapeStyle(couleur) : AnyShapeStyle(.quaternary.opacity(0.6)), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(actif ? .isSelected : [])
    }
}
