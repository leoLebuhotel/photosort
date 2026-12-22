// Compresser une photo ou une vidéo : trois choix avec leur taille, un aperçu avant / après, et ce qui ne sera pas gardé.
// Au clavier : ← → d'un choix à l'autre, 1 à 9 pour y aller droit, ↑ ↓ pour la qualité dans « Custom », A avant / après, C rideau, R ou J pour ne garder que le RAW ou le JPEG, P aperçu d'une vidéo, Entrée pour valider.
// Le curseur est dans « Custom ». Photos : la qualité affichée est mesurée sur le résultat. Vidéos : pas de note, aucune mesure
// simple n'est fiable (vérifié contre VMAF) ; on compare soi-même avant et après.
import AVFoundation
import Photos
import SwiftUI

struct PanneauCompression: View {
    let asset: PHAsset
    /// Live Photo : retirer l'animation, quel que soit le réglage de l'image (L).
    @State var sansLive = false
    let valider: (Reglage) -> Void
    @Environment(Bibliotheque.self) private var biblio
    @Environment(\.dismiss) private var fermer
    @State private var reglage = Reglage(qualite: 70, cote: 0)
    @State private var perso = false
    @State private var appui = AppuiLive()
    @FocusState private var focus: Bool
    @State private var sources: Compresseur.Sources?
    @State private var telechargement: Double?
    @State private var erreur: String?
    @State private var octets: Int64?              // taille mesurée
    @State private var note: Double?
    @State private var calcul = false
    @State private var avant: CGImage?
    @State private var apres: CGImage?
    @State private var voir = VoirAvantApres.rideau
    @State private var essai: (avant: LecteurVideo, apres: LecteurVideo)?
    @State private var temporaire: URL?
    @State private var style = false               // style photographique réglable, vu dans le fichier
    @State private var appareil: String?           // notes propres au fabricant de l'appareil

    private var video: Bool { asset.mediaType == .video }
    private var fiche: Fiche { biblio.fiche(asset) }
    private var presets: [Preset] { Compresseur.presets(asset) }
    private var prevu: Int64 { octets ?? Compresseur.estimer(asset, reglage, fiche) }
    /// Le style n'est abandonné que s'il a été affiché dans « Won't be kept ».
    private var final: Reglage {
        var r = reglage
        if style && !r.estIntact && r.garde == nil && !Compresseur.gardeRetouche(asset, r) { r.sansStyle = true }
        return r
    }
    private var gain: Int64 { fiche.total - prevu }

    var body: some View {
        VStack(spacing: 0) {
            image.frame(height: 380)
            VStack(alignment: .leading, spacing: 14) {
                choix
                if perso { detail }
                if fiche.live > 0 && reglage.garde == nil { animation }
                resultat
                let p = Compresseur.pertes(asset, reglage, fiche, style: style, appareil: appareil)
                if !p.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Won't be kept", systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.medium)).foregroundStyle(.orange)
                        ForEach(p, id: \.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if video && essai == nil { Text(perso ? "← → choose · ↑ ↓ quality · P preview · Return to confirm" : "← → choose · P preview · Return to confirm") }
                        else { Text(perso ? "← → choose · ↑ ↓ quality · A before and after · Return to confirm" : "← → choose · A before and after · Return to confirm") }
                        Text("Nothing changes until you confirm in Review.")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { fermer() }.keyboardShortcut(.cancelAction)
                    Button(reglage.sansLive == true && reglage.estIntact ? "Make Still" : "Compress") { fermer(); valider(final) }.keyboardShortcut(.defaultAction).disabled(gain < fiche.total / 20)
                }
            }
            .padding(20)
        }
        .frame(width: 720)
        .focusable().focused($focus).focusEffectDisabled()
        .onKeyPress(phases: .all, action: touche)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appui.arreter() }
        .onChange(of: sansLive) { suivreLive() }
        .onAppear {
            DispatchQueue.main.async { focus = true }
            if let p = video ? presets.first : presets.dropFirst().first ?? presets.first { reglage = p.reglage.avec(sansLive: sansLive) }
            else { reglage = Reglage(qualite: 70, cote: 0).avec(sansLive: sansLive); perso = true }
        }
        .task { if !video { await preparer() } }
        .task(id: reglage) { octets = nil; note = nil; if video { arreterEssai() } else { await mesurer() } }
        .onDisappear {
            arreterEssai()
            appui.arreter()
            if let sources { Compresseur.nettoyer(sources) }
            if let temporaire { try? FileManager.default.removeItem(at: temporaire) }
        }
    }

    // MARK: - Au clavier

    private func touche(_ k: KeyPress) -> KeyPress.Result {
        if fiche.live > 0 && k.estLive { appui.touche(k.phase) { if reglage.garde == nil { sansLive.toggle() } }; return .handled }
        guard k.phase != .up, k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let maintenue = k.phase == .repeat       // ↓ encore enfoncée depuis le tri : elle ne doit rien changer ici
        switch k.key {
        case .leftArrow, .rightArrow: if !maintenue { aller(k.key == .leftArrow ? -1 : 1) }
        case .upArrow, .downArrow: if perso { reglage.qualite = min(99, max(0, reglage.qualite + (k.key == .upArrow ? 5 : -5))) }
        default:
            if maintenue { return .ignored }
            if k.characters.lowercased() == "a" { voir = voir == .avant ? .apres : .avant }
            else if k.characters.lowercased() == "c" { voir = .rideau }
            else if let g = ["r": Garde.raw, "j": .jpeg][k.characters.lowercased()], let o = options.first(where: { $0.reglage?.garde == g }) { prendre(o) }
            else if k.characters.lowercased() == "p", video, essai == nil, !calcul { Task { await essayer() } }
            else if let n = Int(k.characters), options.indices.contains(n - 1) { prendre(options[n - 1]) }
            else { return .ignored }
        }
        return .handled
    }

    private func aller(_ n: Int) {
        let i = options.firstIndex { actif($0) } ?? 0
        prendre(options[min(options.count - 1, max(0, i + n))])
    }

    // MARK: - Aperçu

    private var image: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let essai, let a = essai.avant.lecteur, let b = essai.apres.lecteur {
                AvantApres(paire: .videos(a, b, CGSize(width: asset.pixelWidth, height: asset.pixelHeight)), mode: voir)
                    .onAppear { for l in [a, b] { l.seek(to: .zero); l.play() } }
            }
            else if let avant { AvantApres(paire: .images(avant, apres), mode: apres == nil ? .avant : voir) }
            else { VueImage(asset: asset).padding(12) }
            if asset.mediaSubtypes.contains(.photoLive) { VueLive(asset: asset, joue: appui.joue, son: true).opacity(appui.joue ? 1 : 0).allowsHitTesting(false) }
            if let t = telechargement, t < 1 { JaugeICloud(progres: t) } else if calcul { ProgressView().padding(14).background(.regularMaterial, in: Circle()) }
        }
        .overlay(alignment: .bottom) {
            HStack {
                if apres != nil || essai != nil {
                    Picker("Show", selection: $voir) {
                        Text("Before").tag(VoirAvantApres.avant); Text("Curtain").tag(VoirAvantApres.rideau); Text("After").tag(VoirAvantApres.apres)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().help("Before or after (A), curtain (C). Double-click the picture to zoom in.")
                } else if video {
                    Button("Preview 3 Seconds") { Task { await essayer() } }.disabled(calcul).help("Compresses a short piece to compare, and to get a precise size")
                }
            }
            .padding(10)
        }
    }

    // MARK: - Réglages

    /// Un des choix côte à côte. Sans réglage : « Custom ».
    private struct Option: Identifiable { let titre: String, detail: String; var octets: Int64?; var reglage: Reglage?; var id: String { titre } }

    private var options: [Option] {
        var l = presets.map { Option(titre: $0.titre, detail: $0.detail, octets: Compresseur.estimer(asset, $0.reglage.avec(sansLive: sansLive), fiche), reglage: $0.reglage) }
        if fiche.raw > 0 && fiche.jpeg > 0 && !asset.hasAdjustments {
            l.append(Option(titre: String(localized: "JPEG Only"), detail: String(localized: "Untouched"), octets: fiche.jpeg, reglage: .seul(.jpeg)))
            l.append(Option(titre: String(localized: "RAW Only"), detail: String(localized: "Untouched"), octets: fiche.raw, reglage: .seul(.raw)))
        }
        if fiche.live > 0 && fiche.raw == 0 {
            l.append(Option(titre: String(localized: "Still Photo"), detail: String(localized: "Picture untouched"), octets: Compresseur.estimer(asset, .fixe, fiche), reglage: .fixe))
        }
        l.append(Option(titre: String(localized: "Custom"), detail: String(localized: "Your settings")))
        return l
    }

    private func actif(_ o: Option) -> Bool { o.reglage.map { !perso && egal($0) } ?? perso }

    private func prendre(_ o: Option) {
        perso = o.reglage == nil
        if o.reglage == .fixe { sansLive = true }
        if let r = o.reglage { reglage = r.avec(sansLive: sansLive) } else if reglage.estIntact { reglage = Reglage(qualite: 70, cote: 0).avec(sansLive: sansLive) }
        focus = true
    }

    /// L'animation remise : une photo « fixe » n'aurait plus rien à alléger, on revient au réglage conseillé.
    private func suivreLive() {
        if !sansLive, reglage.intact == true, let o = options.dropFirst().first { prendre(o) } else { reglage = reglage.avec(sansLive: sansLive) }
    }

    private var animation: some View {
        HStack(spacing: 10) {
            Toggle("Remove the Live Photo motion (\(Format.taille(fiche.live)))", isOn: $sansLive).toggleStyle(.checkbox)
            Spacer()
            Text("L to remove · hold L to watch, with sound").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var choix: some View {
        HStack(spacing: 10) { ForEach(options) { o in bouton(o.titre, o.detail, o.octets, actif(o)) { prendre(o) } } }
    }

    private func egal(_ r: Reglage) -> Bool { reglage.qualite == r.qualite && reglage.cote == r.cote && reglage.garde == r.garde && reglage.intact == r.intact }

    private func bouton(_ t: String, _ d: String, _ o: Int64?, _ actif: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(t).fontWeight(.medium)
                Text(d).font(.caption).foregroundStyle(.secondary)
                Text(o.map { Format.taille($0) } ?? " ").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity).padding(.vertical, 9).padding(.horizontal, 4)
            .background(actif ? Color.accentColor.opacity(0.14) : .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(actif ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(actif ? .isSelected : [])
    }

    private var detail: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("Quality")
                HStack {
                    Slider(value: Binding(get: { Double(reglage.qualite) }, set: { reglage.qualite = Int($0.rounded()) }), in: 0...99).accessibilityLabel("Quality")
                    Text("\(reglage.qualite)").monospacedDigit().frame(width: 28, alignment: .trailing)
                }
            }
            GridRow {
                Text("Size")
                Picker("Size", selection: $reglage.cote) {
                    Text("Original").tag(0)
                    if video { if max(asset.pixelWidth, asset.pixelHeight) > 1920 { Text(verbatim: "1080p").tag(1920) }; Text(verbatim: "720p").tag(1280) }
                    else { Text("12 megapixels").tag(4032); Text("5 megapixels").tag(2560) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }

    private var resultat: some View {
        HStack(spacing: 8) {
            Text(Format.taille(fiche.total)).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("becomes")
            Text((octets == nil ? "≈ " : "") + Format.taille(prevu)).fontWeight(.semibold)
            if fiche.total > 0 && gain > 0 { Text("−\(Int((Double(gain) / Double(fiche.total) * 100).rounded())) %").foregroundStyle(.green) }
            Spacer()
            if let erreur { Label(erreur, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2) }
            else if gain < fiche.total / 20 { Text("Already small: nothing to gain").foregroundStyle(.secondary) }
            else if reglage.garde != nil || reglage.estIntact { Text("Picture unchanged") }
            else if video { Text(essai == nil ? "Preview to compare" : "Compare before and after").foregroundStyle(.secondary) }
            else if let note {
                let n = Compresseur.note(note)
                Label(n.texte, systemImage: ["checkmark.seal.fill", "checkmark.circle", "exclamationmark.triangle"][n.niveau]).foregroundStyle([Color.green, .primary, .orange][n.niveau])
            }
        }
        .monospacedDigit().font(.title3)
    }

    // MARK: - Mesures

    private func preparer() async {
        if let d = asset as? ElementDemo { avant = d.image(2400); await mesurer(); return }
        do {
            let s = try await Compresseur.telecharger(asset) { p in DispatchQueue.main.async { telechargement = p } }
            telechargement = nil
            if Task.isCancelled { return Compresseur.nettoyer(s) }
            sources = s
            (avant, style, appareil) = await Task.detached(priority: .userInitiated) {
                (Compresseur.vignette(s.principal), Compresseur.contenu(s.principal).contains("style"), Compresseur.notesAppareil(s.principal))
            }.value
            await mesurer()
        } catch {
            telechargement = nil
            erreur = error.localizedDescription
        }
    }

    private func mesurer() async {
        guard !reglage.estIntact, reglage.garde == nil, let avant else { return }
        try? await Task.sleep(for: .milliseconds(300))      // on attend que le curseur s'arrête
        if Task.isCancelled { return }
        let r = reglage, s = sources, live = r.sansLive == true ? 0 : fiche.live
        calcul = true
        defer { if !Task.isCancelled { calcul = false } }
        let f = Compresseur.dossier.appendingPathComponent("apercu-\(UUID().uuidString).heic")
        do {
            let (o, im, n) = try await Task.detached(priority: .userInitiated) { () throws -> (Int64, CGImage?, Double?) in
                var src = s?.principal, t = s?.octets ?? 0
                if src == nil {                                  // démonstration : l'image dessinée
                    let u = f.deletingPathExtension().appendingPathExtension("src.heic")
                    guard let d = CGImageDestinationCreateWithURL(u as CFURL, "public.heic" as CFString, 1, nil) else { return (0, nil, nil) }
                    CGImageDestinationAddImage(d, avant, [kCGImageDestinationLossyCompressionQuality: 0.97] as CFDictionary)
                    CGImageDestinationFinalize(d)
                    src = u; t = Atelier.octets(u)
                }
                let o = try Compresseur.encoderPhoto(src!, q: r.qualite, cote: r.cote, octets: t, sortie: f)
                let im = Compresseur.vignette(f)
                if s == nil { try? FileManager.default.removeItem(at: src!) }
                return (o, im, im.map { Compresseur.ressemblance(avant, $0) })
            }.value
            if Task.isCancelled { try? FileManager.default.removeItem(at: f); return }
            if let temporaire { try? FileManager.default.removeItem(at: temporaire) }
            temporaire = f
            octets = s == nil || Compresseur.gardeRetouche(asset, r) ? nil : o + live        // retouche gardée : deux images, la taille reste estimée
            apres = im
            note = n
            erreur = nil
        } catch { if !Task.isCancelled { erreur = error.localizedDescription } }
    }

    private func arreterEssai() { essai?.avant.arreter(); essai?.apres.arreter(); essai = nil }

    /// Trois secondes au milieu de la vidéo : la taille devient précise, et l'on peut comparer.
    private func essayer() async {
        calcul = true
        defer { calcul = false }
        do {
            let s: Compresseur.Sources
            if let sources { s = sources } else {
                s = try await Compresseur.telecharger(asset) { p in DispatchQueue.main.async { telechargement = p } }
                telechargement = nil
                sources = s
            }
            let i = try await Compresseur.infos(s.principal), L = min(3, i.duree), r = reglage
            let plage = CMTimeRange(start: CMTime(seconds: max(0, i.duree / 2 - L / 2), preferredTimescale: 600), duration: CMTime(seconds: L, preferredTimescale: 600))
            let f = Compresseur.dossier.appendingPathComponent("apercu-\(UUID().uuidString).mov")
            try await Compresseur.encoderVideo(s.principal, q: r.qualite, cote: r.cote, sortie: f, extrait: plage, avance: { _ in })
            guard r == reglage else { try? FileManager.default.removeItem(at: f); return }
            let reel = Double(Atelier.octets(f)) / L, vise = Compresseur.debit(i, r.qualite, r.cote) * 125
            octets = min(fiche.total, Int64((vise * 1.03 * min(3, max(0.3, reel / vise)) + (i.son ? 160 * 125 : 0)) * i.duree))
            if let temporaire { try? FileManager.default.removeItem(at: temporaire) }
            temporaire = f
            let a = LecteurVideo(), b = LecteurVideo()
            let ia = AVPlayerItem(asset: await AVMutableComposition.morceau(s.principal, plage) ?? AVURLAsset(url: s.principal))
            a.lire(ia, duree: L); b.lire(AVPlayerItem(url: f), duree: L)
            essai = (a, b)
        } catch {
            telechargement = nil
            erreur = error.localizedDescription
        }
    }
}

extension AVMutableComposition {
    static func morceau(_ u: URL, _ plage: CMTimeRange) async -> AVMutableComposition? {
        let c = AVMutableComposition(), a = AVURLAsset(url: u)
        guard let o = try? await a.loadTracks(withMediaType: .video).first, let t = c.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? t.insertTimeRange(plage, of: o, at: .zero)) != nil else { return nil }
        t.preferredTransform = (try? await o.load(.preferredTransform)) ?? .identity
        return c
    }
}
