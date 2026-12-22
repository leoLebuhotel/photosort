// Affichage des photos et vidéos. Si l'original n'est que sur iCloud, il est téléchargé à la demande
// et une jauge montre l'avancement. On ne demande jamais plus de pixels que l'écran n'en affiche.
import AVFoundation
import Photos
import PhotosUI
import SwiftUI

enum Images {
    static let gestionnaire: PHCachingImageManager = {
        let g = PHCachingImageManager()
        g.allowsCachingHighQualityImages = false
        return g
    }()

    static func options(reseau: Bool = true) -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic     // une version floue tout de suite, la nette ensuite
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = reseau
        return o
    }

    /// Prépare les prochaines photos, pour qu'il n'y ait pas d'attente.
    static func prechauffer(_ l: [PHAsset], pixels: CGFloat) {
        let photos = l.filter { !($0 is ElementDemo) }
        guard !photos.isEmpty else { return }
        gestionnaire.startCachingImages(for: photos, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFit, options: options())
    }

    static func oublier() { gestionnaire.stopCachingImagesForAllAssets() }

    /// Image locale, sans rien télécharger. À appeler hors du fil principal.
    static func locale(_ a: PHAsset, cote: CGFloat) -> CGImage? {
        if let d = a as? ElementDemo { return d.image(Int(cote)) }
        let o = PHImageRequestOptions()
        o.isSynchronous = true
        o.resizeMode = .exact
        o.isNetworkAccessAllowed = false
        var cg: CGImage?
        for mode in [PHImageRequestOptionsDeliveryMode.highQualityFormat, .fastFormat] where cg == nil {
            o.deliveryMode = mode
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: cote, height: cote), contentMode: .aspectFit, options: o) { i, _ in cg = i?.cg }
        }
        return cg
    }

    /// L'image entière, en vraie taille, téléchargée au besoin : pour le zoom.
    static func entiere(_ a: PHAsset, avance: @escaping @Sendable (Double) -> Void = { _ in }) async -> CGImage? {
        if let d = a as? ElementDemo { return await Task.detached { d.image(max(d.pixelWidth, d.pixelHeight)) }.value }
        let o = PHImageRequestOptions()
        o.deliveryMode = .highQualityFormat
        o.isNetworkAccessAllowed = true
        o.progressHandler = { p, _, _, _ in avance(p) }
        return await withCheckedContinuation { c in
            PHImageManager.default().requestImage(for: a, targetSize: PHImageManagerMaximumSize, contentMode: .default, options: o) { i, _ in c.resume(returning: i?.cg) }
        }
    }
}

/// Une demande d'image en cours, que l'on peut annuler sans risque même si la réponse arrive en même temps.
private final class Demande: @unchecked Sendable {
    private let l = NSLock()
    private var id: PHImageRequestID?
    private var suite: CheckedContinuation<Void, Never>?
    private var finie = false

    func attendre(_ c: CheckedContinuation<Void, Never>) {
        l.lock(); defer { l.unlock() }
        if finie { c.resume() } else { suite = c }
    }
    func poser(_ i: PHImageRequestID) {
        l.lock(); let f = finie; id = i; l.unlock()
        if f { Images.gestionnaire.cancelImageRequest(i) }
    }
    func finir(annuler: Bool = false) {
        l.lock()
        let s = suite, i = id
        suite = nil; finie = true
        l.unlock()
        if annuler, let i { Images.gestionnaire.cancelImageRequest(i) }
        s?.resume()
    }
}

/// Une photo (ou l'image d'une vidéo), chargée depuis le Mac ou iCloud, à la taille où elle est affichée.
struct VueImage: View {
    let asset: PHAsset
    var remplir = false
    var reseau = true
    @Environment(\.displayScale) private var echelle
    @State private var image: ImagePlateforme?
    @State private var progres: Double?
    @State private var echec = false
    @State private var pour: String?

    var body: some View {
        GeometryReader { g in
            ZStack {
                if let image, pour == asset.localIdentifier {
                    Image(plateforme: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: remplir ? .fill : .fit)
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                } else if remplir {
                    Rectangle().fill(.quaternary)
                }
                if let progres, progres < 1 {
                    JaugeICloud(progres: progres, petite: g.size.width < 200)
                } else if echec && image == nil {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.secondary)
                        .help("This photo couldn't be loaded. Check your internet connection.")
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .task(id: "\(asset.localIdentifier)|\(pixels(g.size))") { await charger(pixels(g.size)) }
        }
        .accessibilityElement()
        .accessibilityLabel(Format.description(asset))
        .accessibilityAddTraits(.isImage)
    }

    /// Côté le plus long en pixels, arrondi par paliers pour ne pas recharger à chaque redimensionnement.
    private func pixels(_ t: CGSize) -> CGFloat {
        min(3072, max(128, (max(t.width, t.height) * echelle / 256).rounded(.up) * 256))
    }

    private func charger(_ pixels: CGFloat) async {
        let id = asset.localIdentifier
        progres = nil; echec = false
        if pour != id { image = nil; pour = id }
        if let d = asset as? ElementDemo {
            let cg = await Task.detached(priority: .userInitiated) { d.image(Int(pixels)) }.value
            if !Task.isCancelled, let cg { image = ImagePlateforme(cg: cg) }
            return
        }
        let demande = Demande()
        let o = Images.options(reseau: reseau)
        o.progressHandler = { p, _, _, _ in DispatchQueue.main.async { if pour == id { progres = p } } }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                demande.attendre(c)
                demande.poser(Images.gestionnaire.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFit, options: o) { img, info in
                    let degradee = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let annulee = (info?[PHImageCancelledKey] as? Bool) ?? false
                    DispatchQueue.main.async {
                        if pour == id, !annulee {
                            if let img { image = img }
                            if !degradee { progres = nil; echec = image == nil }
                        }
                        if !degradee || annulee { demande.finir() }
                    }
                })
            }
        } onCancel: { demande.finir(annuler: true) }
    }
}

struct JaugeICloud: View {
    let progres: Double
    var petite = false
    var body: some View {
        VStack(spacing: 8) {
            ProgressView(value: progres).progressViewStyle(.circular).controlSize(petite ? .small : .regular)
            if !petite { Text("Downloading from iCloud…").font(.callout) }
        }
        .padding(petite ? 6 : 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Vidéo

/// Lecture d'une vidéo : lancée toute seule, sans le son, en boucle, avec une barre pour s'y déplacer.
@MainActor
@Observable
final class LecteurVideo {
    private(set) var lecteur: AVPlayer?
    private(set) var progres: Double?
    var duree: Double = 0
    var temps: Double = 0
    var enPause = false
    var muet = true { didSet { lecteur?.isMuted = muet } }
    /// La vue qui montre la vidéo. Celle d'avant finit de sortir alors que la suivante est déjà là : elle ne doit plus rien arrêter.
    private(set) var vue: UUID?
    @ObservationIgnored private var cle = ""
    /// Les vidéos vues ou préparées, en pause : elles partent tout de suite, sans être redemandées à iCloud.
    @ObservationIgnored private var pretes: [(cle: String, lecteur: AVPlayer)] = []
    @ObservationIgnored private var demandes: [String: PHImageRequestID] = [:]
    @ObservationIgnored private var suivantes: Set<String> = []
    @ObservationIgnored private var boucle: NSObjectProtocol?
    @ObservationIgnored private var suivi: Any?

    /// Change si la vidéo est retouchée.
    static func cle(_ a: PHAsset) -> String { "\(a.localIdentifier)|\(a.modificationDate?.timeIntervalSince1970 ?? 0)" }

    func charger(_ a: PHAsset, vue v: UUID) {
        arreter()
        vue = v; cle = Self.cle(a)
        duree = a.duration; temps = 0; enPause = false
        if let l = pretes.first(where: { $0.cle == cle })?.lecteur, l.currentItem?.status != .failed { lire(l, duree: a.duration) } else { demander(a) }
        trier()
    }

    /// Les prochaines vidéos, demandées d'avance : une vidéo qui n'est que sur iCloud a déjà commencé à arriver quand on y vient.
    func preparer(_ l: [PHAsset]) {
        suivantes = Set(l.map(Self.cle))
        for a in l where !pretes.contains(where: { $0.cle == Self.cle(a) }) { demander(a) }
        trier()
    }

    private func demander(_ a: PHAsset) {
        let k = Self.cle(a), d = a.duration
        guard demandes[k] == nil, !(a is ElementDemo) else { return }
        let o = PHVideoRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .automatic
        o.progressHandler = { p, _, _, _ in DispatchQueue.main.async { if self.cle == k { self.progres = p } } }
        demandes[k] = PHImageManager.default().requestPlayerItem(forVideo: a, options: o) { i, _ in DispatchQueue.main.async { self.recevoir(i, k, duree: d) } }
    }

    func recevoir(_ item: AVPlayerItem?, _ k: String, duree d: Double) {
        demandes[k] = nil
        if cle == k { progres = nil }
        guard let item, cle == k || suivantes.contains(k) else { return }
        let l = AVPlayer(playerItem: item)
        pretes = pretes.filter { $0.cle != k }.suffix(5) + [(k, l)]
        if cle == k { lire(l, duree: d) }
    }

    /// Ce que l'on n'attend plus ne ralentit pas le reste.
    private func trier() {
        for (k, id) in demandes where k != cle && !suivantes.contains(k) { PHImageManager.default().cancelImageRequest(id); demandes[k] = nil }
    }

    func lire(_ item: AVPlayerItem, duree d: Double) { lire(AVPlayer(playerItem: item), duree: d) }

    /// Depuis le début, ou de là où l'on s'était arrêté.
    private func lire(_ l: AVPlayer, duree d: Double) {
        let item = l.currentItem, ici = l.currentTime().seconds, finie = ici > d - 0.2
        if finie { l.seek(to: .zero) }
        l.isMuted = muet
        l.preventsDisplaySleepDuringVideoPlayback = false
        boucle = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak l] _ in
            l?.seek(to: .zero); l?.play()
        }
        suivi = l.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { if self?.enPause == false { self?.temps = t.seconds } }
        }
        duree = d
        temps = finie ? 0 : ici
        enPause = false
        lecteur = l
        l.play()
    }

    func basculer() {
        guard let lecteur else { return }
        enPause.toggle()
        enPause ? lecteur.pause() : lecteur.play()
    }

    func aller(_ t: Double) {
        temps = t
        lecteur?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func arreter() {
        lecteur?.pause()
        if let suivi { lecteur?.removeTimeObserver(suivi) }
        if let boucle { NotificationCenter.default.removeObserver(boucle) }
        suivi = nil; boucle = nil; lecteur = nil; progres = nil; vue = nil; cle = ""
    }

    /// Cette vue disparaît : on arrête, sauf si une autre a déjà pris la suite.
    func quitter(_ v: UUID) { if vue == v { arreter(); trier() } }

    /// On quitte l'écran : plus rien à lire ni à attendre.
    func fermer() { arreter(); suivantes = []; pretes = []; trier() }
}

struct VueVideo: View {
    let asset: PHAsset
    @Bindable var lecture: LecteurVideo
    @State private var cle = UUID()

    var body: some View {
        ZStack {
            VueImage(asset: asset)
            if lecture.vue == cle {
                if let l = lecture.lecteur { CoucheVideo(lecteur: l).allowsHitTesting(false) }
                if let p = lecture.progres, p < 1 { JaugeICloud(progres: p) }
            }
        }
        .task(id: asset.localIdentifier) { lecture.charger(asset, vue: cle) }
        .onDisappear { lecture.quitter(cle) }
    }
}

/// Lecture, pause, position et son.
struct CommandesVideo: View {
    @Bindable var lecture: LecteurVideo

    var body: some View {
        HStack(spacing: 10) {
            Button { lecture.basculer() } label: { Image(systemName: lecture.enPause ? "play.fill" : "pause.fill").frame(width: 16) }
                .help("Play or pause (Space)").accessibilityLabel(lecture.enPause ? "Play" : "Pause")
            Slider(value: Binding(get: { min(lecture.temps, lecture.duree) }, set: { lecture.aller($0) }), in: 0...max(lecture.duree, 0.1))
                .controlSize(.small).frame(minWidth: 120, maxWidth: 320).accessibilityLabel("Position")
            Text("\(Format.duree(lecture.temps)) / \(Format.duree(lecture.duree))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button { lecture.muet.toggle() } label: { Image(systemName: lecture.muet ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 18) }
                .help("Turn sound on or off (M)").accessibilityLabel(lecture.muet ? "Turn sound on" : "Turn sound off")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

struct CoucheVideo: NSViewRepresentable {
    let lecteur: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let c = AVPlayerLayer(player: lecteur)
        c.videoGravity = .resizeAspect
        v.layer = c
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { (v.layer as? AVPlayerLayer)?.player = lecteur }
}

// MARK: - Live Photo

/// L'animation d'une Live Photo, jouée tant que `joue` est vrai.
struct VueLive: NSViewRepresentable {
    let asset: PHAsset
    let joue: Bool
    var son = false

    final class Coordinateur: NSObject, PHLivePhotoViewDelegate {
        var demande: PHImageRequestID?; var id = ""; var joue = false
        /// Tant qu'on la regarde, elle recommence.
        func livePhotoView(_ v: PHLivePhotoView, didEndPlaybackWith style: PHLivePhotoViewPlaybackStyle) { if joue { v.startPlayback(with: .full) } }
    }
    func makeCoordinator() -> Coordinateur { Coordinateur() }

    func makeNSView(context: Context) -> PHLivePhotoView {
        let v = PHLivePhotoView()
        v.contentMode = .aspectFit
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: PHLivePhotoView, context: Context) {
        let c = context.coordinator, change = c.joue != joue
        c.joue = joue
        v.isMuted = !son
        if c.id != asset.localIdentifier && !(asset is ElementDemo) {
            c.id = asset.localIdentifier
            v.livePhoto = nil
            let o = PHLivePhotoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .opportunistic
            c.demande = PHImageManager.default().requestLivePhoto(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: o) { p, _ in
                guard let p else { return }
                v.livePhoto = p
                if c.joue { v.startPlayback(with: .full) }
            }
        }
        if change { if joue { v.startPlayback(with: .full) } else { v.stopPlayback() } }
    }

    static func dismantleNSView(_ v: PHLivePhotoView, coordinator c: Coordinateur) {
        c.joue = false
        v.stopPlayback()
        if let d = c.demande { PHImageManager.default().cancelImageRequest(d) }
    }
}

/// La touche L : un appui bref retire ou remet l'animation, un appui prolongé la montre avec le son, jusqu'à ce qu'on relâche.
@MainActor
@Observable
final class AppuiLive {
    private(set) var joue = false
    @ObservationIgnored private var enfoncee = false
    @ObservationIgnored private var attente: Task<Void, Never>?
    static let delai = Duration.milliseconds(300)

    func touche(_ phase: KeyPress.Phases, bref: () -> Void) {
        if phase == .down {
            arreter()
            enfoncee = true
            attente = Task { [weak self] in
                try? await Task.sleep(for: Self.delai)
                if !Task.isCancelled, let self, self.enfoncee { self.joue = true }
            }
        } else if phase == .up, enfoncee {
            let regardait = joue
            arreter()
            if !regardait { bref() }
        }
    }

    func arreter() { attente?.cancel(); attente = nil; enfoncee = false; if joue { joue = false } }
}

extension KeyPress {
    /// Est-ce la touche L, ou celle choisie dans les réglages ? Relâchée, elle compte même si une touche ⌘ est encore enfoncée.
    @MainActor var estLive: Bool { (phase == .up || modifiers.isDisjoint(with: [.command, .option, .control])) && characters.lowercased() == Action.live.touche }
}
