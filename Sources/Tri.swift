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
    @State private var lies: Set<String> = []          // semblables choisies : elles suivront le choix de la photo affichée
    @State private var ancre: String?                  // pour choisir une suite avec ⇧
    @State private var principales: Set<String> = []   // photos affichées quand d'autres ont suivi : on y revient en annulant
    @State private var compression: PHAsset?
    @State private var album: PHAsset?
    @State private var joueLive = false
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
        let n = Format.n(reste, .element)
        return suggestion == nil ? "\(n) · \(nav.filtre.ordre.titre)" : n
    }

    private var suggestion: Raison? { if case let .suggestion(r) = source { r } else { nil } }
    private func sortir() { nav.destination = suggestion == nil ? .accueil : .suggestions }

    /// Les suggestions gardent leur ordre : les plus sûres d'abord. Le filtre et l'ordre du tri ne s'y appliquent pas.
    private func charger() -> [String] { suggestion.map { analyse.suggestions($0, biblio) } ?? biblio.file(source, nav.filtre) }

    private var courant: PHAsset? { position < file.count ? biblio.asset(file[position]) : nil }
    private var reste: Int { max(0, file.count - position) }

    var body: some View {
        Group {
            if let a = courant {
                if pause { bilanSeance } else { scene(a) }
            } else if prete { fini }
        }
        .navigationTitle(biblio.titre(source))
        .navigationSubtitle(sousTitre)
        .toolbar { outils }
        .inspector(isPresented: Binding(get: { nav.infos && courant != nil }, set: { nav.infos = $0 })) {
            if let a = courant { Infos(asset: a).inspectorColumnWidth(min: 220, ideal: 260, max: 340) }
        }
        .focusable()
        .focused($focus)
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: touche)
        .sheet(item: $compression, onDismiss: { focus = true }) { a in
            PanneauCompression(asset: a) { r in choisir(.compresser, reglage: r) }
        }
        .sheet(item: $album, onDismiss: { focus = true }) { a in ChoixAlbum(asset: a) { montrer($0) } }
        .onAppear {
            nav.brancher(cle) { faire($0) }
            if !prete { preparer() }
            DispatchQueue.main.async { focus = true }
        }
        .onDisappear { nav.debrancher(cle); Images.oublier() }
        .onChange(of: nav.filtre) { if suggestion == nil { preparer() } }
        .onChange(of: biblio.l.tous.count) { completer() }
        .onChange(of: biblio.retour.n) { revenir(biblio.retour.ids) }
        .onChange(of: position) { lies = []; ancre = nil; prechauffer() }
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
                Comparer(a: a, b: compare) { self.compare = nil }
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
        .overlay(alignment: .top) {
            if let message { Text(message).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(14).transition(.opacity) }
        }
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
                    if a.mediaSubtypes.contains(.photoLive) { VueLive(asset: a, joue: joueLive).opacity(joueLive ? 1 : 0).allowsHitTesting(false) }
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
                Label("LIVE", systemImage: "livephoto").onHover { joueLive = $0 }.help("Hold the pointer here to play the Live Photo (L)")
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
            if !semblables(a).isEmpty && !zoom { bande(a) }
            // fenêtre étroite : la date s'efface d'abord
            ViewThatFits(in: .horizontal) { boutons(a, date: true); boutons(a, date: false) }
        }
    }

    private func boutons(_ a: PHAsset, date: Bool) -> some View {
            HStack(spacing: 8) {
                if !lies.isEmpty {
                    Text("\(Format.nombre(lies.count + 1)) photos").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(Color.accentColor, in: Capsule())
                        .help("Delete or Keep applies to this photo and the selected similar ones")
                }
                BoutonChoix("Delete", "trash", .red, "←") { choisir(.jeter) }
                BoutonChoix("Compress", "arrow.down.right.and.arrow.up.left", .primary, "↓") { faire(.compresser) }
                    .disabled(biblio.protegee(a.localIdentifier))
                    .help(biblio.protegee(a.localIdentifier) ? "Protected: never compressed" : "Compress (↓)")
                if separable(a) == nil {
                    BoutonChoix("RAW", "r.square", .primary, Action.raw.touche.uppercased()) { faire(.raw) }.help("Keep only the RAW, delete the JPEG")
                    BoutonChoix("JPEG", "photo", .primary, Action.jpeg.touche.uppercased()) { faire(.jpeg) }.help("Keep only the JPEG, delete the RAW")
                }
                BoutonChoix("Keep", "checkmark", .green, "→") { choisir(.garder) }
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

    private func semblables(_ a: PHAsset) -> [PHAsset] {
        let id = a.localIdentifier
        let g = analyse.t.doublonDe[id].map { analyse.t.doublons[$0].ids } ?? analyse.t.groupeDe[id].map { analyse.t.groupes[$0].ids } ?? []
        return g.filter { $0 != id }.compactMap { biblio.asset($0) }
    }

    private func bande(_ a: PHAsset) -> some View {
        let s = semblables(a), tousJetes = s.allSatisfy { biblio.choix($0) == .jeter }
        return HStack(spacing: 6) {
            if tousJetes {
                Label("The others are marked to delete", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            } else {
                Text(analyse.t.doublonDe[a.localIdentifier] == nil ? "Similar" : "Duplicate").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(s.prefix(12), id: \.localIdentifier) { x in miniature(x, s.prefix(12).map(\.localIdentifier)) }
            if s.count > 1 {
                let tous = Set(s.filter { biblio.choix($0) != .jeter }.map(\.localIdentifier))
                if !tous.isEmpty { Button(lies == tous ? "Deselect All" : "Select All") { lies = lies == tous ? [] : tous; focus = true }.buttonStyle(.link).font(.caption).help("Select or deselect all the similar photos (S)") }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    /// Clic : la choisir (⇧ clic : toute une suite), elle suivra alors le choix de la photo affichée. Double-clic : comparer. Croix : la jeter tout de suite.
    private func miniature(_ x: PHAsset, _ ordre: [String]) -> some View {
        let id = x.localIdentifier, choisie = lies.contains(id), jetee = biblio.choix(x) == .jeter
        return Button { lier(id, ordre) } label: {
            VueImage(asset: x, remplir: true, reseau: false).frame(width: 54, height: 54)
                .opacity(jetee ? 0.4 : 1)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { if choisie { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3) } }
                .overlay(alignment: .bottomTrailing) {
                    if choisie { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor).padding(2) }
                    else { Pastille(choix: biblio.choix(x)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { lies.remove(id); compare = x })
        .help("Click to select, ⇧-click for several: they follow your next choice. Double-click to compare (C).")
        .accessibilityLabel(Format.description(x)).accessibilityAddTraits(choisie ? .isSelected : [])
        .accessibilityAction(named: "Compare") { compare = x }
        .overlay(alignment: .topTrailing) {
            Button { basculerJetee(x) } label: {
                Image(systemName: jetee ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill").font(.system(size: 16)).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, jetee ? Color.gray : .red).contentShape(Circle())
            }
            .buttonStyle(.plain).offset(x: 5, y: -5)
            .help(jetee ? "Don't delete this one" : "Delete this one")
            .accessibilityLabel(jetee ? "Don't delete this one" : "Delete this one")
        }
    }

    private func lier(_ id: String, _ ordre: [String]) {
        focus = true
        if NSEvent.modifierFlags.contains(.shift), let ancre, let i = ordre.firstIndex(of: ancre), let j = ordre.firstIndex(of: id) {
            lies.formUnion(ordre[min(i, j)...max(i, j)])
            return
        }
        ancre = id
        if lies.remove(id) == nil { lies.insert(id) }
    }

    /// La croix : jette une semblable sans quitter la photo affichée. Un second clic revient dessus.
    private func basculerJetee(_ x: PHAsset) {
        focus = true
        let id = x.localIdentifier
        lies.remove(id)
        if biblio.choix(x) == .jeter { biblio.decider(id, nil); return }
        biblio.decider(id, Decision(choix: .jeter, raison: .semblable))
        seance.jetes += 1; seance.place += biblio.taille(x)
    }

    @ToolbarContentBuilder private var outils: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if suggestion == nil { Button { sortir() } label: { Label("Home", systemImage: "chevron.left") }.help("Back to Home (Esc)") }
            else { Button { sortir() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to Suggestions (Esc)") }
        }
        ToolbarItem(placement: .primaryAction) {
            let b = biblio.bilan
            Button { nav.destination = .revue } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash").foregroundStyle(b.aSupprimer > 0 ? .red : .secondary)
                    Text(Format.taille(b.octetsSupprimes)).fontWeight(.semibold)
                    Text("(\(Format.nombre(b.aSupprimer)))").foregroundStyle(.secondary)
                }
                .monospacedDigit().fixedSize().padding(.horizontal, 4)
            }
            .help("Waiting to be deleted: \(Format.taille(b.octetsSupprimes)), \(Format.n(b.aSupprimer, .element)). Click to review.")
            .accessibilityLabel("Waiting to be deleted: \(Format.taille(b.octetsSupprimes)), \(Format.n(b.aSupprimer, .element)). Click to review.")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { biblio.annuler() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!biblio.peutAnnuler).help("Undo the last choice (↑ or ⌘Z)")
            if suggestion == nil { FiltreBouton(annees: Set(biblio.mois.map(\.annee)).sorted(by: >), objectif: $objectif) }
            let fav = courant.map { biblio.estFavori($0) } ?? false
            Button { faire(.favori) } label: { Label(fav ? "Remove from Favorites" : "Favorite", systemImage: fav ? "heart.fill" : "heart") }
                .help("Favorite in Photos (F)").disabled(courant == nil)
            Button { faire(.album) } label: { Label("Add to Album", systemImage: "rectangle.stack.badge.plus") }.help("Add to an album (A)").disabled(courant == nil)
            Button { faire(.zoom) } label: { Label("Zoom", systemImage: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") }.help("Zoom (Z or Space)").disabled(courant?.mediaType != .image)
            Button { nav.infos.toggle() } label: { Label("Info", systemImage: "info.circle") }.help("Show or hide details (I)")
        }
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
        guard k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        switch k.key {
        case .leftArrow: choisir(.jeter)
        case .rightArrow: choisir(.garder)
        case .downArrow: faire(.compresser)
        case .upArrow: biblio.annuler()
        case .space: faire(courant?.mediaType == .video ? .lecture : .zoom)
        case .escape: if zoom || compare != nil { fermer() } else { sortir() }
        default:
            let t = k.characters.lowercased()
            guard !t.isEmpty, let a = Action.reglables.first(where: { $0.touche == t }) else { return .ignored }
            faire(a)
        }
        return .handled
    }

    private func faire(_ a: Action) {
        guard let c = courant, !pause else { return }
        switch a {
        case .jeter: choisir(.jeter)
        case .garder: choisir(.garder)
        case .compresser: if !biblio.protegee(c.localIdentifier) { compression = c } else { montrer(String(localized: "Protected: never compressed")) }
        case .raw, .jpeg: if let non = separable(c) { montrer(non) } else { choisir(.compresser, reglage: .seul(a == .raw ? .raw : .jpeg)) }
        case .favori: favori(c)
        case .album: album = c
        case .zoom: if zoom { fermer() } else { agrandir(nil) }
        case .comparer: if compare != nil { fermer() } else { zoom = false; compare = semblables(c).first; if compare == nil { montrer(String(localized: "No similar photo")) } }
        case .semblables:
            let s = Set(semblables(c).filter { biblio.choix($0) != .jeter }.map(\.localIdentifier))
            if s.isEmpty { montrer(String(localized: "No similar photo")) } else { lies = lies == s ? [] : s }
        case .infos: nav.infos.toggle()
        case .live: joueLive.toggle()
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

    private func choisir(_ c: Choix, reglage: Reglage? = nil) {
        guard let a = courant, !pause else { return }
        let id = a.localIdentifier
        // elle a des semblables que l'on garde : elle n'était pas mauvaise, le modèle ne doit pas l'apprendre
        // un niveau de compression ne vaut que pour la photo affichée ; RAW ou JPEG seul vaut aussi pour les semblables choisies qui ont les deux
        let suivent = semblables(a).filter { lies.contains($0.localIdentifier) && (c != .compresser || reglage?.garde != nil && separable($0) == nil) }
        let raison: Raison? = c == .jeter && semblables(a).contains { biblio.choix($0) != .jeter && !lies.contains($0.localIdentifier) } ? .semblable : c == .jeter ? suggestion : nil
        if !calme { partants.append(Partant(asset: a, sens: c)) }
        decale = .zero
        zoom = false; compare = nil; joueLive = false
        var m: [String: Decision?] = [id: Decision(choix: c, reglage: reglage, raison: raison)]
        for x in suivent { m[x.localIdentifier] = Decision(choix: c, reglage: reglage, raison: c == .jeter ? raison ?? .semblable : nil) }
        if !suivent.isEmpty { principales.insert(id) }
        lies = []; ancre = nil
        biblio.decider(m)               // en une fois : une seule annulation les ramène toutes
        let o = biblio.taille(a) + suivent.reduce(0) { $0 + biblio.taille($1) }
        switch c {
        case .jeter: seance.jetes += 1 + suivent.count; seance.place += o
        case .garder: seance.gardes += 1 + suivent.count
        case .compresser:
            seance.compresses += 1 + suivent.count
            for x in [a] + suivent { seance.place += max(0, biblio.taille(x) - Compresseur.estimer(x, reglage ?? Reglage(qualite: 60, cote: 0), biblio.fiche(x))) }
        }
        avancer()
        if atteint { pause = true }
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
        // une semblable jetée d'ici avec sa croix : on reste sur la photo affichée
        if let c = courant, biblio.choix(c) == voulu, !ids.contains(c.localIdentifier), Set(ids).isSubset(of: semblables(c).map(\.localIdentifier)) { return }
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

    /// Les 6 suivantes : on peut enchaîner vite sans attendre.
    private func prechauffer() { Images.prechauffer(file.dropFirst(position + 1).prefix(6).compactMap { biblio.asset($0) }, pixels: 2048) }
}

extension PHAsset: @retroactive Identifiable { public var id: String { localIdentifier } }

extension UnitPoint { var point: CGPoint { CGPoint(x: x, y: y) } }

// MARK: - Pièces

private struct BoutonChoix: View {
    let titre: LocalizedStringKey, icone: String, couleur: Color, touche: String, action: () -> Void
    init(_ t: LocalizedStringKey, _ i: String, _ c: Color, _ k: String, _ a: @escaping () -> Void) { titre = t; icone = i; couleur = c; touche = k; action = a }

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
    let fermer: () -> Void
    @Environment(Bibliotheque.self) private var biblio
    @State private var partage = ZoomPartage()

    var body: some View {
        HStack(spacing: 12) {
            cote(a, "This one")
            cote(b, "The similar one")
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: 110, trailing: 16))
    }

    private func cote(_ x: PHAsset, _ t: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            PhotoZoomable(asset: x, partage: partage)
            HStack(spacing: 6) {
                Text(t).fontWeight(.medium)
                Text("\(Format.date(x.creationDate)) \(Format.heure(x.creationDate)) · \(x.pixelWidth) × \(x.pixelHeight) · \(Format.taille(biblio.taille(x)))").foregroundStyle(.secondary)
                Pastille(choix: biblio.choix(x))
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
