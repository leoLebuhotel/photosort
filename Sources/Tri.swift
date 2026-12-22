// Le tri : une photo à la fois, en grand. ← jeter, → garder, ↓ compresser, ↑ annuler ; RAW + JPEG : R ou J pour n'en garder qu'un, → pour les deux ; Espace ou Z : agrandir (vidéo : pause).
// Un choix compte tout de suite, sans attendre la fin de l'animation : on peut aller aussi vite que l'on veut.
import Photos
import SwiftUI

/// Quand faire une pause : rien, un nombre d'éléments, une durée ou une place à libérer.
enum Objectif: String, CaseIterable, Identifiable {
    case aucun, n25, n100, minutes10, go5
    var id: String { rawValue }
    var titre: String {
        switch self {
        case .aucun: return String(localized: "No Goal")
        case .n25: return String(localized: "25 Items")
        case .n100: return String(localized: "100 Items")
        case .minutes10: return String(localized: "10 Minutes")
        case .go5: return String(localized: "Free Up 5 GB")
        }
    }
}

struct Tri: View {
    let source: Source
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Navigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var calme
    @AppStorage("objectif") private var objectif: Objectif = .aucun

    @State private var file: [String] = []
    @State private var position = 0
    @State private var prete = false
    @State private var decale: CGSize = .zero
    @State private var partants: [Partant] = []
    @State private var zoom = false
    @State private var debutZoom: CGPoint?
    @State private var compare: PHAsset?
    @State private var lot: Lot?                       // la photo et ses semblables, décidées ensemble
    @State private var survol: String?                 // dans la grille : la photo sous le pointeur, celle que visent les touches
    @State private var principales: Set<String> = []   // photos décidées avec leurs semblables : on y revient en annulant
    @State private var compression: PHAsset?
    @State private var album: PHAsset?
    @State private var survolLive = false              // pointeur sur « LIVE » : l'animation joue, sans le son
    @State private var appui = AppuiLive()             // L maintenue : elle joue, avec le son
    @State private var fixes: Set<String> = []         // Live Photos dont on retire l'animation, quel que soit le choix qui suit
    @State private var message: String?
    @State private var lecture = LecteurVideo()
    @State private var cle = UUID()
    @State private var seance = Seance()
    @State private var pause = false
    @FocusState private var focus: Bool
    private let seuil: CGFloat = 110

    /// Une photo qui s'en va, pendant que la suivante est déjà là.
    private struct Partant: Identifiable { let id = UUID(); let asset: PHAsset; let sens: Choix }
    private struct Seance { var debut = Date(); var jetes = 0, gardes = 0, compresses = 0; var place: Int64 = 0; var n: Int { jetes + gardes + compresses } }

    private var sousTitre: String {
        guard courant != nil else { return "" }
        if let lot {
            let n = Format.nombre(lot.ids.count)
            guard let i = lot.vue.flatMap({ lot.ids.firstIndex(of: $0) }) else { return lot.doublons ? String(localized: "This photo and its duplicates: \(n)") : String(localized: "This photo and the similar ones: \(n)") }
            return String(localized: "Similar photo \(Format.nombre(i + 1)) of \(n)")
        }
        let n = Format.n(reste, .element)
        return suggestion == nil ? "\(n) · \(nav.filtre.ordre.titre)" : n
    }

    private var suggestion: Raison? { if case let .suggestion(r) = source { r } else { nil } }
    private var parPersonne: Bool { if case .personnes = source { true } else { false } }
    private func sortir() { nav.destination = suggestion != nil ? .suggestions : parPersonne ? .personnes : .accueil }

    /// Les suggestions gardent leur ordre : les plus sûres d'abord. Le filtre et l'ordre du tri ne s'y appliquent pas.
    private func charger() -> [String] { suggestion.map { analyse.suggestions($0, biblio) } ?? biblio.file(source, nav.filtre) }

    /// La photo du tri, celle dont c'est le tour.
    private var principale: PHAsset? { position < file.count ? biblio.asset(file[position]) : nil }
    /// La photo affichée en grand : celle du tri, ou celle que l'on a ouverte dans la grille.
    private var courant: PHAsset? { lot?.vue.flatMap { biblio.asset($0) } ?? principale }
    private var surGrille: Bool { lot != nil && lot?.vue == nil }
    /// Celle que visent les touches et les menus.
    private var cible: PHAsset? { surGrille ? survol.flatMap { biblio.asset($0) } : courant }
    private var reste: Int { max(0, file.count - position) }

    var body: some View {
        Group {
            if let a = courant {
                if pause { bilanSeance } else if let lot, lot.vue == nil { grille(lot) } else { scene(a) }
            } else if prete { fini }
        }
        .navigationTitle(biblio.titre(source))
        .navigationSubtitle(sousTitre)
        .toolbar { outils }
        .inspector(isPresented: Binding(get: { nav.infos && courant != nil && !surGrille }, set: { nav.infos = $0 })) {
            if let a = courant { Infos(asset: a).inspectorColumnWidth(min: 220, ideal: 260, max: 340) }
        }
        .focusable()
        .focused($focus)
        .focusEffectDisabled()
        .onKeyPress(phases: .all, action: touche)
        .overlay(alignment: .top) {
            if let message { Text(message).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(14).transition(.opacity).allowsHitTesting(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appui.arreter() }
        .onChange(of: appui.joue) { if appui.joue && (zoom || compare != nil) { fermer() } }
        .sheet(item: $compression, onDismiss: { focus = true }) { a in
            PanneauCompression(asset: a, sansLive: estFixe(a)) { r in choisir(.compresser, reglage: r, sur: a) }
        }
        .sheet(item: $album, onDismiss: { focus = true }) { a in ChoixAlbum(asset: a) { montrer($0) } }
        .onAppear {
            nav.brancher(cle) { faire($0) }
            if !prete { preparer() }
            DispatchQueue.main.async { focus = true }
        }
        .onDisappear { quitterLot(); nav.debrancher(cle); Images.oublier(); lecture.fermer() }
        .onChange(of: nav.filtre) { if suggestion == nil { preparer() } }
        .onChange(of: biblio.l.tous.count) { completer() }
        .onChange(of: biblio.retour.n) { revenir(biblio.retour.ids) }
        .onChange(of: position) { prechauffer() }
        .onChange(of: principale?.localIdentifier) { quitterLot() }
        .task(id: message) {
            guard message != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { message = nil } }
        }
    }

    // MARK: - La photo

    private func scene(_ a: PHAsset) -> some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor).ignoresSafeArea()
            if let compare {
                Comparer(a: a, b: compare, titre: compare.localIdentifier == lot?.principale ? "Main Photo" : "The similar one", bas: 176, etat: lot.map { l in { l.etat($0) } }) { self.compare = nil }
            } else if zoom && a.mediaType == .image {
                PhotoZoomable(asset: a, debut: debutZoom)
            } else {
                carte(a)
            }
            ForEach(partants) { p in
                Depart(asset: p.asset, sens: p.sens) { partants.removeAll { $0.id == p.id } }.padding(marges).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { commandes(a).padding(.bottom, 16).padding(.horizontal, 16) }
        .overlay(alignment: .topTrailing) {
            if (zoom || compare != nil) {
                Button { fermer() } label: { Image(systemName: "xmark").padding(4) }.buttonStyle(.bordered).buttonBorderShape(.circle).padding(14).help("Close (Esc)").accessibilityLabel("Close")
            }
        }
        .clipped()
    }

    private let marges = EdgeInsets(top: 16, leading: 24, bottom: 96, trailing: 24)

    private func carte(_ a: PHAsset) -> some View {
        GeometryReader { g in
            let t = cadre(a, g.size)
            ZStack {
                if a.mediaType == .video { VueVideo(asset: a, lecture: lecture) }
                else {
                    VueImage(asset: a)
                    if a.mediaSubtypes.contains(.photoLive) { VueLive(asset: a, joue: survolLive || appui.joue, son: appui.joue).opacity(survolLive || appui.joue ? 1 : 0).allowsHitTesting(false) }
                }
            }
            .frame(width: t.width, height: t.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .overlay { Etiquette(decale: decale, seuil: seuil) }
            .overlay(alignment: .topLeading) { badges(a).padding(10) }
            .offset(decale)
            .rotationEffect(.degrees(calme ? 0 : Double(decale.width / 60)), anchor: .bottom)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { p in agrandir(CGPoint(x: p.x / max(1, t.width), y: p.y / max(1, t.height))) }
            .gesture(glisser)
            .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification > 1.15 { agrandir($0.startAnchor.point) } })
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .padding(marges)
        .background { DeuxDoigts { x, fini in glisserDeuxDoigts(x, fini) } }
        .id(a.localIdentifier)
    }

    /// La place exacte de la photo : pas de bandes noires autour d'un portrait.
    private func cadre(_ a: PHAsset, _ s: CGSize) -> CGSize {
        let l = CGFloat(max(1, a.pixelWidth)), h = CGFloat(max(1, a.pixelHeight)), e = min(s.width / l, s.height / h)
        return CGSize(width: max(1, l * e), height: max(1, h * e))
    }

    private func badges(_ a: PHAsset) -> some View {
        HStack(spacing: 6) {
            if a.mediaSubtypes.contains(.photoLive) {
                Group { if estFixe(a) { Label("Still Photo", systemImage: "livephoto.slash").foregroundStyle(.orange) } else { Label("LIVE", systemImage: "livephoto") } }
                    .onHover { survolLive = $0 }.help("Hold the pointer here to play the Live Photo, or hold L to hear it too")
            }
            if biblio.fiche(a).raw > 0 { Text("RAW") }
            if biblio.estFavori(a) { Image(systemName: "heart.fill").accessibilityLabel("Favorite") }
        }
        .font(.caption.weight(.semibold))
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .opacity(a.mediaSubtypes.contains(.photoLive) || biblio.fiche(a).raw > 0 || biblio.estFavori(a) ? 1 : 0)
    }

    // MARK: - Les commandes, posées sur la photo

    private func commandes(_ a: PHAsset) -> some View {
        VStack(spacing: 10) {
            if a.mediaType == .video && compare == nil { CommandesVideo(lecture: lecture) }
            if let lot { bandeLot(lot) } else if !semblables(a).isEmpty && !zoom { bande(a) }
            // fenêtre étroite : la date s'efface d'abord
            ViewThatFits(in: .horizontal) { boutons(a, date: true); boutons(a, date: false) }
        }
    }

    private func boutons(_ a: PHAsset, date: Bool) -> some View {
            let marque = lot?.etat(a.localIdentifier)       // dans le groupe : le choix actuel de cette photo
            return HStack(spacing: 8) {
                BoutonChoix("Delete", "trash", .red, "←", actif: marque == .jeter) { choisir(.jeter) }
                BoutonChoix("Compress", "arrow.down.right.and.arrow.up.left", marque == .compresser ? .blue : .primary, "↓", actif: marque == .compresser) { faire(.compresser) }
                    .disabled(biblio.protegee(a.localIdentifier))
                    .help(biblio.protegee(a.localIdentifier) ? "Protected: never compressed" : "Compress (↓)")
                if separable(a) == nil {
                    BoutonChoix("RAW", "r.square", .primary, Action.raw.touche.uppercased()) { faire(.raw) }.help("Keep only the RAW, delete the JPEG")
                    BoutonChoix("JPEG", "photo", .primary, Action.jpeg.touche.uppercased()) { faire(.jpeg) }.help("Keep only the JPEG, delete the RAW")
                }
                if a.mediaSubtypes.contains(.photoLive) && biblio.fiche(a).raw == 0 {
                    let fixe = estFixe(a)
                    BoutonChoix(fixe ? "Live Removed" : "Remove Live", fixe ? "livephoto.slash" : "livephoto", fixe ? .orange : .primary, Action.live.touche.uppercased(), actif: fixe) { faire(.live) }
                        .disabled(biblio.protegee(a.localIdentifier))
                        .help(fixe ? "The motion will be removed. Click to keep it (L)." : "Remove the motion, keep the picture (L). Hold L to watch it, with sound.")
                }
                BoutonChoix("Keep", "checkmark", .green, "→", actif: marque == .garder) { choisir(.garder) }
                if date {
                    Divider().frame(height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.date(a.creationDate)).font(.callout.weight(.medium))
                        Text([Format.heure(a.creationDate), Format.taille(biblio.taille(a))].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).fixedSize().padding(.horizontal, 6)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 2)
    }

    /// Peut-on n'en garder que le RAW ou le JPEG ? nil si oui, sinon pourquoi.
    private func separable(_ a: PHAsset) -> String? {
        let f = biblio.fiche(a)
        if f.raw == 0 || f.jpeg == 0 { return String(localized: "Not a RAW + JPEG photo") }
        if biblio.protegee(a.localIdentifier) { return String(localized: "Protected: never compressed") }
        return a.hasAdjustments ? String(localized: "Edited in Photos: keeping one file would lose the edit.") : nil
    }

    /// L'animation de cette Live Photo sera-t-elle retirée ?
    private func estFixe(_ a: PHAsset) -> Bool { (lot?.fixes ?? fixes).contains(a.localIdentifier) }

    /// L : retire l'animation, ou la remet. Rien n'est enregistré avant le choix qui suit : garder, ou compresser.
    private func basculerLive(_ a: PHAsset) {
        let id = a.localIdentifier
        guard a.mediaSubtypes.contains(.photoLive) else { return montrer(String(localized: "Not a Live Photo")) }
        if biblio.protegee(id) { return montrer(String(localized: "Protected: never compressed")) }
        if biblio.fiche(a).raw > 0 { return montrer(String(localized: "RAW photo: keep only the RAW or the JPEG instead")) }
        if lot != nil { lot?.basculerFixe(id) } else if fixes.remove(id) == nil { fixes.insert(id) }
        montrer(estFixe(a) ? String(localized: "The motion will be removed, the picture stays") : String(localized: "The motion is kept"))
    }

    private func taireLive() { appui.arreter(); survolLive = false }

    private func semblables(_ a: PHAsset) -> [PHAsset] {
        let id = a.localIdentifier
        let g = analyse.t.doublonDe[id].map { analyse.t.doublons[$0].ids } ?? analyse.t.groupeDe[id].map { analyse.t.groupes[$0].ids } ?? []
        return g.filter { $0 != id }.compactMap { biblio.asset($0) }
    }

    /// Sous la photo : un seul bouton, qui les ouvre une par une. Les flèches, elles, ne concernent que la photo affichée.
    private func bande(_ a: PHAsset) -> some View {
        let s = semblables(a), tousJetes = s.allSatisfy { biblio.choix($0) == .jeter }, montrees = s.prefix(8)
        return Button { ouvrirLot() } label: {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(montrees, id: \.localIdentifier) { vignette($0, biblio.choix($0), cote: 44) }
                    if s.count > montrees.count { Text(verbatim: "+\(s.count - montrees.count)").font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(analyse.t.doublonDe[a.localIdentifier] == nil ? "Similar photos: \(Format.nombre(s.count))" : "Duplicates: \(Format.nombre(s.count))").font(.callout.weight(.medium))
                    if tousJetes { Label("The others are marked to delete", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    else { Text("Go through them one by one").font(.caption).foregroundStyle(.secondary) }
                }
                Image(systemName: "square.stack").foregroundStyle(.secondary)
                Text(Action.semblables.touche.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Go through this photo and all the similar ones, one by one. \(Action.grille.touche.uppercased()) shows them in a grid.")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    /// Une photo du groupe est affichée : les autres restent à portée de clic, avec leur choix.
    private func bandeLot(_ l: Lot) -> some View {
        HStack(spacing: 10) {
            Button { faire(.grille) } label: {
                HStack(spacing: 6) {
                    Label("Grid", systemImage: "square.grid.2x2")
                    Text(Action.grille.touche.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
            .help("See them all at once, in a grid")
            ViewThatFits(in: .horizontal) {
                vignettes(l)
                ScrollViewReader { r in
                    ScrollView(.horizontal, showsIndicators: false) { vignettes(l) }
                        .onAppear { r.scrollTo(l.vue, anchor: .center) }
                        .onChange(of: l.vue) { withAnimation(calme ? nil : .default) { r.scrollTo(l.vue, anchor: .center) } }
                }
                .frame(height: 54)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func vignettes(_ l: Lot) -> some View {
        HStack(spacing: 5) {
            ForEach(elements(l)) { x in
                let ici = x.localIdentifier == l.vue
                Button { ouvrir(x) } label: {
                    vignette(x, l.etat(x.localIdentifier), cote: 48)
                        .overlay { if ici { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).id(x.localIdentifier)
                .accessibilityLabel(Format.description(x)).accessibilityAddTraits(ici ? .isSelected : [])
            }
        }
        .padding(.vertical, 3)
    }

    private func vignette(_ x: PHAsset, _ c: Choix?, cote: CGFloat) -> some View {
        VueImage(asset: x, remplir: true, reseau: false).frame(width: cote, height: cote)
            .opacity(c == .jeter ? 0.45 : 1)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) { Pastille(choix: c) }
    }

    // MARK: - Les semblables, ensemble

    private func elements(_ l: Lot) -> [PHAsset] { l.ids.compactMap { biblio.asset($0) } }

    private func grille(_ l: Lot) -> some View {
        GrilleLot(lot: l, elements: elements(l), survol: $survol, ouvrir: { ouvrir($0) }, joue: appui.joue) { a, c in
            focus = true
            if c == .compresser { compression = a } else { choisir(c, sur: a) }
        } fixer: { basculerLive($0); focus = true } tout: { c in lot?.tout(c); focus = true } uneParUne: { faire(.grille) } quitter: { quitterLot() } valider: { validerLot() }
    }

    /// Les semblables, une par une comme dans le tri ; ou toutes à la fois, en grille.
    private func ouvrirLot(grille: Bool = false) {
        focus = true
        guard let a = principale, lot == nil else { return }
        let s = semblables(a), id = a.localIdentifier
        guard !s.isEmpty else { return montrer(String(localized: "No similar photo")) }
        let double = analyse.t.doublonDe[id]
        let g = double.map { analyse.t.doublons[$0] } ?? analyse.t.groupeDe[id].map { analyse.t.groupes[$0] }
        fermer()
        survol = nil
        Images.prechauffer([a] + s, pixels: grille ? 1024 : 2048)
        lot = Lot(principale: id, ids: s.map(\.localIdentifier), grille: grille, doublons: double != nil, meilleure: g?.meilleure, deja: biblio.decisions, fixes: fixes)
        nav.annulerBrouillon = { annuler() }
    }

    private func ouvrir(_ a: PHAsset) {
        focus = true
        lot?.vue = a.localIdentifier
        survol = nil
        taireLive(); debutZoom = nil; decale = .zero
        if compare != nil { compare = autre(a) }
    }

    private func retourGrille() { fermer(); taireLive(); decale = .zero; lot?.vue = nil }

    /// G : de l'une à l'autre façon de voir le groupe, là où l'on en était. Les choix ne changent pas.
    private func basculerGrille() {
        guard let lot else { return ouvrirLot(grille: true) }
        if surGrille { if let a = biblio.asset(lot.reprise) ?? principale { ouvrir(a) } } else { retourGrille() }
    }

    /// Sans rien enregistrer : les choix suivants ne concernent plus que la photo du tri.
    private func quitterLot() {
        guard lot != nil else { return }
        fermer()
        taireLive(); decale = .zero
        survol = nil
        lot = nil
        nav.annulerBrouillon = nil
    }

    private func validerLot() {
        guard let l = lot, let a = principale else { return }
        let m = l.decisions(presents: Set(elements(l).map(\.localIdentifier)), raison: suggestion)
        quitterLot()
        principales.insert(a.localIdentifier)
        biblio.decider(m.mapValues { Optional($0) })       // en une fois : une seule annulation les ramène toutes
        for (id, d) in m { if let x = biblio.asset(id) { compter(x, d) } }
        // déjà gardées, revues ensemble : elles ne repassent pas une à une
        if voulu != nil { let ids = Set(l.ids); file = file.enumerated().filter { $0.offset <= position || !ids.contains($0.element) }.map(\.element) }
        avancer()
        if atteint { pause = true }
    }

    /// Avec laquelle comparer : la photo principale, ou la suivante du groupe si c'est elle qui est affichée.
    private func autre(_ a: PHAsset) -> PHAsset? {
        guard let lot, a.localIdentifier != lot.principale else { return semblables(a).first }
        return biblio.asset(lot.principale)
    }

    /// Dans le groupe, l'annulation ne défait que ses propres choix.
    private func annuler() {
        guard lot != nil else { return biblio.annuler() }
        fermer()
        withAnimation(calme ? nil : .easeOut(duration: 0.15)) { lot?.annuler() }
    }

    @ToolbarContentBuilder private var outils: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let lot { Button { reculer() } label: { Label("Back", systemImage: "chevron.left") }.help(surGrille || lot.intact ? "Back to the main photo (Esc)" : "Back to the grid (Esc)") }
            else if parPersonne { Button { sortir() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to People (Esc)") }
            else if suggestion == nil { Button { sortir() } label: { Label("Home", systemImage: "chevron.left") }.help("Back to Home (Esc)") }
            else { Button { sortir() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to Suggestions (Esc)") }
        }
        ToolbarItem(placement: .primaryAction) {
            let b = biblio.bilan
            Button { nav.destination = .revue } label: {
                HStack(spacing: 5) {
                    // seulement des éléments à compresser : pas de corbeille
                    if b.aSupprimer == 0 && b.aCompresser > 0 { Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundStyle(.blue) }
                    else { Image(systemName: "trash").foregroundStyle(b.aSupprimer > 0 ? .red : .secondary) }
                    Text(Format.taille(b.place)).fontWeight(.semibold)
                    Text("(\(Format.nombre(b.nombre)))").foregroundStyle(.secondary)
                }
                .monospacedDigit().fixedSize().padding(.horizontal, 4)
            }
            .help(attente(b)).accessibilityLabel(attente(b))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { annuler() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!(lot?.peutAnnuler ?? biblio.peutAnnuler)).help("Undo the last choice (↑ or ⌘Z)")
            if suggestion == nil { FiltreBouton(annees: Set(biblio.mois.map(\.annee)).sorted(by: >), objectif: $objectif) }
            let fav = courant.map { biblio.estFavori($0) } ?? false
            Button { faire(.favori) } label: { Label(fav ? "Remove from Favorites" : "Favorite", systemImage: fav ? "heart.fill" : "heart") }
                .help("Favorite in Photos (F)").disabled(courant == nil || surGrille)
            Button { faire(.album) } label: { Label("Add to Album", systemImage: "rectangle.stack.badge.plus") }.help("Add to an album (A)").disabled(courant == nil || surGrille)
            Button { faire(.zoom) } label: { Label("Zoom", systemImage: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") }.help("Zoom (Z or Space)").disabled(courant?.mediaType != .image || surGrille)
            Button { nav.infos.toggle() } label: { Label("Info", systemImage: "info.circle") }.help("Show or hide details (I)").disabled(surGrille)
        }
    }

    /// Ce que cache le total en haut : la part des suppressions, et celle de la compression.
    private func attente(_ b: Bilan) -> String {
        String(localized: "\(Format.taille(b.place)) will be freed: \(Format.taille(b.octetsSupprimes)) by deleting (\(Format.nombre(b.aSupprimer))), about \(Format.taille(b.gain)) by compressing (\(Format.nombre(b.aCompresser))). Click to review.")
    }

    // MARK: - Fin et pause

    private var filtre: Bool { suggestion == nil && nav.filtre.actif }

    private var fini: some View {
        ContentUnavailableView {
            Label(filtre ? "Nothing Matches" : "All Sorted", systemImage: filtre ? "line.3.horizontal.decrease.circle" : "checkmark.circle")
        } description: {
            Text(filtre ? "Nothing left here with the current filter." : "Everything here has a decision.")
        } actions: {
            if filtre { Button("Clear Filter") { nav.filtre = Filtre(ordre: nav.filtre.ordre) } }
            if suggestion != nil { Button("Other Suggestions") { sortir() } }
            if biblio.bilan.nombre > 0 { Button("Review \(Format.n(biblio.bilan.nombre, .element))") { nav.destination = .revue }.buttonStyle(.borderedProminent) }
        }
    }

    private var bilanSeance: some View {
        ContentUnavailableView {
            Label("Goal Reached", systemImage: "flag.checkered")
        } description: {
            Text("\(Format.nombre(seance.jetes)) to delete, \(Format.nombre(seance.compresses)) to compress, \(Format.nombre(seance.gardes)) kept. \(Format.taille(seance.place)) will be freed once you confirm.")
        } actions: {
            Button("Keep Going") { pause = false; seance = Seance(); focus = true }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button("Review") { nav.destination = .revue }
        }
    }

    // MARK: - Gestes

    private var glisser: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { decale = CGSize(width: $0.translation.width, height: max(-10, $0.translation.height * 0.6)) }
            .onEnded { v in
                let x = v.predictedEndTranslation.width
                if v.translation.height > seuil && abs(v.translation.width) < seuil { lacher(); faire(.compresser) }
                else if v.translation.width > seuil || x > 420 { choisir(.garder) }
                else if v.translation.width < -seuil || x < -420 { choisir(.jeter) }
                else { lacher() }
            }
    }

    private func glisserDeuxDoigts(_ x: CGFloat, _ fini: Bool) {
        guard !zoom, compare == nil, compression == nil else { return }
        decale = CGSize(width: x, height: 0)
        guard fini else { return }
        if x > seuil { choisir(.garder) } else if x < -seuil { choisir(.jeter) } else { lacher() }
    }

    private func lacher() { withAnimation(calme ? nil : .spring(duration: 0.3, bounce: 0.3)) { decale = .zero } }

    private func agrandir(_ p: CGPoint?) {
        guard courant?.mediaType == .image else { return }
        debutZoom = p
        zoom = true
    }

    private func fermer() { zoom = false; compare = nil; focus = true }

    private func touche(_ k: KeyPress) -> KeyPress.Result {
        if k.estLive { appui.touche(k.phase) { faire(.live) }; return .handled }
        guard k.phase == .down, k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        switch k.key {
        case .leftArrow: choisir(.jeter)
        case .rightArrow: choisir(.garder)
        case .downArrow: faire(.compresser)
        case .upArrow: annuler()
        case .space: if surGrille { if let a = cible ?? principale { ouvrir(a) } } else { faire(courant?.mediaType == .video ? .lecture : .zoom) }
        case .return: if surGrille { validerLot() } else { return .ignored }
        case .escape: reculer()
        default:
            if surGrille, let lot, let n = Int(k.characters), n >= 1 {
                let l = elements(lot)
                if n <= l.count { let id = l[n - 1].localIdentifier; self.lot?.marquer(id, lot.etat(id) == .jeter ? .garder : .jeter) }
                return .handled
            }
            let t = k.characters.lowercased()
            guard !t.isEmpty, let a = Action.reglables.first(where: { $0.touche == t }) else { return .ignored }
            faire(a)
        }
        return .handled
    }

    /// Un pas en arrière : le zoom, puis la grille, puis la photo du tri, puis l'accueil.
    private func reculer() { if zoom || compare != nil { fermer() } else if lot != nil { reculerLot() } else { sortir() } }

    /// Des choix sont faits : la grille les montre, à valider ou à laisser. Sinon, on ressort directement.
    private func reculerLot() { if surGrille || lot?.intact == true { quitterLot() } else { retourGrille() } }

    private func faire(_ a: Action) {
        guard !pause else { return }
        if a == .semblables { return lot == nil ? ouvrirLot() : reculerLot() }
        if a == .grille { return basculerGrille() }
        guard let c = cible else { return }
        if surGrille && [.zoom, .comparer, .infos, .lecture, .son].contains(a) {     // depuis la grille : d'abord l'ouvrir en grand
            ouvrir(c)
            if a == .infos { nav.infos = true; return }
            if a != .comparer { return }
        }
        switch a {
        case .jeter: choisir(.jeter)
        case .garder: choisir(.garder)
        case .compresser: if !biblio.protegee(c.localIdentifier) { compression = c } else { montrer(String(localized: "Protected: never compressed")) }
        case .raw, .jpeg: if let non = separable(c) { montrer(non) } else { choisir(.compresser, reglage: .seul(a == .raw ? .raw : .jpeg)) }
        case .favori: favori(c)
        case .album: album = c
        case .zoom: if zoom { fermer() } else { agrandir(nil) }
        case .comparer: if compare != nil { fermer() } else { zoom = false; compare = autre(c); if compare == nil { montrer(String(localized: "No similar photo")) } }
        case .semblables, .grille: break
        case .infos: nav.infos.toggle()
        case .live: basculerLive(c)
        case .lecture: lecture.basculer()
        case .son: lecture.muet.toggle()
        }
    }

    private func favori(_ a: PHAsset) {
        let devient = !biblio.estFavori(a)
        Task {
            do {
                try await biblio.basculerFavori(a)
                montrer(devient ? String(localized: "Added to Favorites") : String(localized: "Removed from Favorites"))
            } catch { montrer(error.localizedDescription) }
        }
    }

    private func montrer(_ m: String) { withAnimation { message = m } }

    // MARK: - Choix

    private func choisir(_ c: Choix, reglage: Reglage? = nil, sur: PHAsset? = nil) {
        guard let a = sur ?? cible, !pause else { return }
        let id = a.localIdentifier
        if surGrille { lot?.marquer(id, c, reglage: reglage); return }
        if !calme { partants.append(Partant(asset: a, sens: c)) }
        decale = .zero
        zoom = false; compare = nil; taireLive()
        if lot != nil {
            lot?.marquer(id, c, reglage: reglage)
            lot?.avancer()
            return
        }
        // elle a des semblables que l'on garde : elle n'était pas mauvaise, le modèle ne doit pas l'apprendre
        let raison: Raison? = c != .jeter ? nil : semblables(a).contains { biblio.choix($0) != .jeter } ? .semblable : suggestion
        // sans animation : gardée, l'image reste intacte ; compressée, le panneau l'a déjà pris en compte
        let fixe = c == .garder && fixes.contains(id)
        if c == .compresser, let r = reglage, r.garde == nil { if r.sansLive == true { fixes.insert(id) } else { fixes.remove(id) } }
        let d = Decision(choix: fixe ? .compresser : c, reglage: fixe ? .fixe : reglage, raison: raison)
        biblio.decider(id, d)
        compter(a, d)
        avancer()
        if atteint { pause = true }
    }

    private func compter(_ a: PHAsset, _ d: Decision) {
        seance.place += biblio.gain(a, d)
        switch d.choix {
        case .jeter: seance.jetes += 1
        case .garder: seance.gardes += 1
        case .compresser: seance.compresses += 1
        }
    }

    private var atteint: Bool {
        switch objectif {
        case .aucun: return false
        case .n25: return seance.n >= 25
        case .n100: return seance.n >= 100
        case .minutes10: return Date().timeIntervalSince(seance.debut) >= 600
        case .go5: return seance.place >= 5_000_000_000
        }
    }

    private var voulu: Choix? { source == .gardees ? .garder : nil }

    /// La suivante qui attend encore un choix (une autre page a pu décider entre-temps).
    private func avancer(depuis: Int? = nil) {
        var p = depuis ?? position + 1
        while p < file.count, biblio.asset(file[p]) == nil || biblio.choix(file[p]) != voulu { p += 1 }
        position = p
    }

    private func preparer() {
        quitterLot()
        file = charger()
        position = 0
        prete = true
        zoom = false; compare = nil; decale = .zero
        prechauffer()
    }

    /// De nouvelles photos sont arrivées, ou certaines ont disparu : la photo affichée ne bouge pas.
    private func completer() {
        let ici = position < file.count ? file[position] : nil, deja = Set(file)
        let neuves = charger().filter { !deja.contains($0) }
        file = file.filter { biblio.asset($0) != nil } + neuves
        if let ici, let p = file.firstIndex(of: ici) { position = p } else { avancer(depuis: min(position, file.count)) }
    }

    private func revenir(_ ids: [String]) {
        quitterLot()
        if let p = ids.first(where: { principales.contains($0) }).flatMap({ file.firstIndex(of: $0) }), biblio.choix(file[p]) == voulu {
            principales.remove(file[p])
            withAnimation(calme ? nil : .easeOut(duration: 0.15)) { position = p }
            pause = false
        } else if let p = ids.compactMap({ file.firstIndex(of: $0) }).min(), biblio.choix(file[p]) == voulu {
            withAnimation(calme ? nil : .easeOut(duration: 0.15)) { position = p }
            pause = false
        } else { avancer(depuis: position) }
        zoom = false; compare = nil
    }

    /// Les 6 suivantes, dont 2 vidéos au plus : on peut enchaîner vite sans attendre.
    private func prechauffer() {
        let l = file.dropFirst(position + 1).prefix(6).compactMap { biblio.asset($0) }
        Images.prechauffer(l, pixels: 2048)
        lecture.preparer(Array(l.filter { $0.mediaType == .video }.prefix(2)))
    }
}

extension PHAsset: @retroactive Identifiable { public var id: String { localIdentifier } }

extension UnitPoint { var point: CGPoint { CGPoint(x: x, y: y) } }

// MARK: - Pièces

private struct BoutonChoix: View {
    let titre: LocalizedStringKey, icone: String, couleur: Color, touche: String, action: () -> Void
    var actif = false       // c'est déjà le choix de cette photo
    init(_ t: LocalizedStringKey, _ i: String, _ c: Color, _ k: String, actif: Bool = false, _ a: @escaping () -> Void) { titre = t; icone = i; couleur = c; touche = k; self.actif = actif; action = a }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icone).foregroundStyle(couleur).fontWeight(.semibold)
                Text(titre)
                Text(touche).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
        }
        .buttonStyle(.bordered).controlSize(.large)
        .overlay { if actif { RoundedRectangle(cornerRadius: 8).strokeBorder(couleur, lineWidth: 2).allowsHitTesting(false) } }
        .accessibilityAddTraits(actif ? .isSelected : [])
    }
}

/// Ce que l'on est en train de choisir en glissant.
private struct Etiquette: View {
    let decale: CGSize
    let seuil: CGFloat

    var body: some View {
        let (t, i, c, f): (LocalizedStringKey, String, Color, CGFloat) =
            decale.height > abs(decale.width) ? ("Compress", "arrow.down.right.and.arrow.up.left", .blue, decale.height)
            : decale.width > 0 ? ("Keep", "checkmark", .green, decale.width) : ("Delete", "trash", .red, -decale.width)
        Label(t, systemImage: i)
            .font(.title2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(c, in: Capsule())
            .opacity(min(1, max(0, f - 12) / seuil))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// La photo déjà décidée finit de sortir, sans bloquer la suivante.
private struct Depart: View {
    let asset: PHAsset
    let sens: Choix
    let fini: () -> Void
    @State private var parti = false

    var body: some View {
        VueImage(asset: asset, reseau: false)
            .offset(x: parti ? (sens == .garder ? 700 : sens == .jeter ? -700 : 0) : 0, y: parti && sens == .compresser ? 500 : 0)
            .opacity(parti ? 0 : 1)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeIn(duration: 0.2)) { parti = true } completion: { fini() } }
    }
}

/// Petit rond sur une miniature : gardée, à supprimer, ou à compresser.
struct Pastille: View {
    let choix: Choix?
    var taille: CGFloat = 15
    var body: some View {
        if let choix {
            let (i, c, t): (String, Color, LocalizedStringKey) = switch choix {
            case .garder: ("checkmark.circle.fill", .green, "Kept")
            case .jeter: ("trash.circle.fill", .red, "To delete")
            case .compresser: ("arrow.down.right.and.arrow.up.left.circle.fill", .blue, "To compress")
            }
            Image(systemName: i).font(.system(size: taille)).symbolRenderingMode(.palette).foregroundStyle(.white, c).padding(2).accessibilityLabel(t)
        }
    }
}

/// Deux photos côte à côte ; le zoom de l'une suit l'autre.
struct Comparer: View {
    let a: PHAsset, b: PHAsset
    var titre: LocalizedStringKey = "The similar one"
    var bas: CGFloat = 110                  // la place des commandes, sous les photos
    var etat: ((String) -> Choix?)?         // le choix en cours dans le groupe, pas encore enregistré
    let fermer: () -> Void
    @Environment(Bibliotheque.self) private var biblio
    @State private var partage = ZoomPartage()

    var body: some View {
        HStack(spacing: 12) {
            cote(a, "This one")
            cote(b, titre)
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: bas, trailing: 16))
    }

    private func cote(_ x: PHAsset, _ t: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            PhotoZoomable(asset: x, partage: partage)
            HStack(spacing: 6) {
                Text(t).fontWeight(.medium)
                Text("\(Format.date(x.creationDate)) \(Format.heure(x.creationDate)) · \(x.pixelWidth) × \(x.pixelHeight) · \(Format.taille(biblio.taille(x)))").foregroundStyle(.secondary)
                Pastille(choix: etat?(x.localIdentifier) ?? biblio.choix(x))
            }
            .font(.caption).lineLimit(1)
        }
    }
}

/// Glisser à deux doigts sur le trackpad, comme pour tourner une page.
private struct DeuxDoigts: NSViewRepresentable {
    let action: (CGFloat, Bool) -> Void

    final class Vue: NSView {
        var action: ((CGFloat, Bool) -> Void)?
        private var ecoute: Any?
        private var x: CGFloat = 0, suit = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let ecoute { NSEvent.removeMonitor(ecoute) }
            ecoute = nil
            guard window != nil else { return }
            ecoute = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window === self.window, e.momentumPhase.isEmpty, self.bounds.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
                if e.phase == .began { self.x = 0; self.suit = false }
                if e.phase == .changed {
                    if !self.suit && abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.5 { self.suit = true }
                    if self.suit { self.x += e.scrollingDeltaX; self.action?(self.x, false); return nil }
                }
                if (e.phase == .ended || e.phase == .cancelled) && self.suit { self.suit = false; self.action?(e.phase == .ended ? self.x : 0, true); return nil }
                return e
            }
        }
        deinit { if let ecoute { NSEvent.removeMonitor(ecoute) } }
    }

    func makeNSView(context: Context) -> Vue { let v = Vue(); v.action = action; return v }
    func updateNSView(_ v: Vue, context: Context) { v.action = action }
}

/// Filtre, ordre et objectif de la séance.
struct FiltreBouton: View {
    let annees: [Int]
    @Binding var objectif: Objectif
    @Environment(Navigation.self) private var nav
    @State private var ouvert = false

    var body: some View {
        @Bindable var nav = nav
        Button { ouvert.toggle() } label: { Label("Filter", systemImage: nav.filtre.actif ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
            .help("Filter, order and goal")
            .popover(isPresented: $ouvert, arrowEdge: .bottom) {
                Form {
                    Picker("Show", selection: $nav.filtre.media) { ForEach(Media.allCases) { Text($0.titre).tag($0) } }.pickerStyle(.segmented)
                    Picker("Order", selection: $nav.filtre.ordre) { ForEach(Ordre.allCases) { Text($0.titre).tag($0) } }
                    Picker("Year", selection: $nav.filtre.annee) {
                        Text("Any").tag(Int?.none)
                        ForEach(annees.filter { $0 > 0 }, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                    }
                    Picker("Size", selection: $nav.filtre.tailleMin) {
                        Text("Any").tag(Int64(0))
                        ForEach([5, 20, 100, 500].map { Int64($0) * 1_000_000 }, id: \.self) { Text("Over \(Format.taille($0))").tag($0) }
                    }
                    if Reconnaissance.possible {
                        Picker("Faces", selection: $nav.filtre.visages) {
                            Text("Any").tag(NombreVisages?.none)
                            ForEach(NombreVisages.allCases) { Text($0.titre).tag(NombreVisages?.some($0)) }
                        }
                    }
                    Toggle("Not in an album", isOn: $nav.filtre.horsAlbum)
                    Toggle("Hide favorites", isOn: $nav.filtre.sansFavoris)
                    Divider()
                    Picker("Goal", selection: $objectif) { ForEach(Objectif.allCases) { Text($0.titre).tag($0) } }
                    if nav.filtre.actif { Button("Clear Filter") { nav.filtre = Filtre(ordre: nav.filtre.ordre) } }
                }
                .padding(18).frame(width: 320)
            }
    }
}
