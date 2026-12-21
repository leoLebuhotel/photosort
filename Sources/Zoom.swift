// Le zoom, comme dans Photos : pincer, défiler à deux doigts, double-cliquer. Deux photos comparées bougent ensemble.
// Avant / après : une seule vue porte les deux images, avec un rideau entre elles. Passer de l'une à l'autre ne touche pas au zoom.
import AVFoundation
import Photos
import SwiftUI

/// Relie plusieurs vues : ce que l'on fait sur l'une se fait sur les autres.
@MainActor
final class ZoomPartage {
    private var vues: [WeakVue] = []
    private var enCours = false
    private struct WeakVue { weak var v: VueDefilante? }

    fileprivate func ajouter(_ v: VueDefilante) { vues.removeAll { $0.v == nil }; vues.append(WeakVue(v: v)) }

    fileprivate func suivre(_ s: VueDefilante) {
        guard !enCours, vues.count > 1 else { return }
        enCours = true
        defer { enCours = false }
        let (z, p) = s.position
        for x in vues { if let v = x.v, v !== s { v.position = (z, p) } }
    }

    func basculer(vers p: CGPoint? = nil) { for x in vues { x.v?.basculer(vers: p) } }
}

/// Garde l'image au centre quand elle est plus petite que la fenêtre.
private final class ClipCentre: NSClipView {
    override func constrainBoundsRect(_ r: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(r)
        guard let d = documentView?.frame else { return r }
        if d.width < r.width { r.origin.x = (d.width - r.width) / 2 }
        if d.height < r.height { r.origin.y = (d.height - r.height) / 2 }
        return r
    }
}

final class VueDefilante: NSScrollView {
    weak var partage: ZoomPartage?
    var debut: CGPoint?                 // zoomer tout de suite sur ce point (0…1, origine en haut à gauche)
    private var pret = false
    var glisseRideau: ((CGFloat) -> Void)?      // nouvelle place du rideau, de 0 à 1
    private var tientRideau = false

    override init(frame f: NSRect) {
        super.init(frame: f)
        let c = ClipCentre()
        c.drawsBackground = false
        contentView = c
        drawsBackground = false
        allowsMagnification = true
        maxMagnification = 8
        hasVerticalScroller = true; hasHorizontalScroller = true
        autohidesScrollers = true; scrollerStyle = .overlay
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(bouge), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { nil }

    var ajuste: CGFloat {
        guard let d = documentView?.frame.size, d.width > 0, d.height > 0, bounds.width > 0 else { return 1 }
        return min(bounds.width / d.width, bounds.height / d.height)
    }

    func montrer(_ im: CGImage) {
        let e = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let v = NSImageView(frame: NSRect(x: 0, y: 0, width: CGFloat(im.width) / e, height: CGFloat(im.height) / e))
        v.image = NSImage(cgImage: im, size: v.frame.size)
        v.imageScaling = .scaleAxesIndependently
        v.unregisterDraggedTypes()
        poser(v)
    }

    func poser(_ v: NSView) {
        documentView = v
        pret = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard documentView != nil, bounds.width > 1 else { return }
        let a = ajuste, etait = abs(magnification - minMagnification) < 0.001
        minMagnification = min(a, 1)
        if !pret {
            pret = true
            magnification = a
            if let debut { basculer(vers: debut, anime: false) }
        } else if etait { magnification = min(a, 1) }
        (documentView as? DeuxCalques)?.placer()
    }

    /// Zoom par rapport à la taille ajustée, et centre (0…1).
    var position: (CGFloat, CGPoint) {
        get {
            let r = contentView.bounds, d = documentView?.frame.size ?? .zero
            guard d.width > 0, d.height > 0 else { return (1, CGPoint(x: 0.5, y: 0.5)) }
            return (magnification / ajuste, CGPoint(x: r.midX / d.width, y: r.midY / d.height))
        }
        set {
            guard let d = documentView?.frame.size, pret else { return }
            setMagnification(newValue.0 * ajuste, centeredAt: CGPoint(x: newValue.1.x * d.width, y: newValue.1.y * d.height))
        }
    }

    /// Entière, ou au pixel près sur le point donné.
    func basculer(vers p: CGPoint? = nil, anime: Bool = true) {
        guard let d = documentView?.frame.size else { return }
        let c = p.map { CGPoint(x: $0.x * d.width, y: (1 - $0.y) * d.height) } ?? CGPoint(x: d.width / 2, y: d.height / 2)
        let cible: CGFloat = magnification > ajuste * 1.05 ? ajuste : max(1, ajuste * 2)
        if anime && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animator().setMagnification(cible, centeredAt: c) } else { setMagnification(cible, centeredAt: c) }
    }

    override func mouseDown(with e: NSEvent) {
        tientRideau = e.clickCount == 1 && surRideau(e)
        if tientRideau { return deplacerRideau(e) }
        guard e.clickCount == 2, let d = documentView else { return super.mouseDown(with: e) }
        let p = d.convert(e.locationInWindow, from: nil)
        basculer(vers: CGPoint(x: p.x / max(1, d.frame.width), y: 1 - p.y / max(1, d.frame.height)))
    }

    /// Sur le rideau, ou n'importe où tant que l'image n'est pas agrandie : il n'y a alors rien d'autre à déplacer.
    private func surRideau(_ e: NSEvent) -> Bool {
        guard let d = documentView as? DeuxCalques, d.mode == .rideau else { return false }
        return magnification <= ajuste * 1.01 || abs(convert(e.locationInWindow, from: nil).x - bounds.width * d.rideau) < 22
    }

    private func deplacerRideau(_ e: NSEvent) { glisseRideau?(min(1, max(0, convert(e.locationInWindow, from: nil).x / max(1, bounds.width)))) }

    override func mouseUp(with e: NSEvent) { if tientRideau { tientRideau = false } else { super.mouseUp(with: e) } }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let d = documentView as? DeuxCalques, d.mode == .rideau else { return }
        addCursorRect(NSRect(x: bounds.width * d.rideau - 22, y: 0, width: 44, height: bounds.height), cursor: .resizeLeftRight)
    }

    /// Glisser pour se déplacer dans l'image, ou pour bouger le rideau.
    override func mouseDragged(with e: NSEvent) {
        if tientRideau { return deplacerRideau(e) }
        var o = contentView.bounds.origin
        o.x -= e.deltaX / magnification
        o.y += e.deltaY / magnification
        contentView.setBoundsOrigin(contentView.constrainBoundsRect(NSRect(origin: o, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    @objc private func bouge() { (documentView as? DeuxCalques)?.placer(); if pret { partage?.suivre(self) } }
}

struct VueZoom: NSViewRepresentable {
    let image: CGImage
    var partage: ZoomPartage?
    var debut: CGPoint?

    func makeNSView(context: Context) -> VueDefilante {
        let v = VueDefilante(frame: .zero)
        v.partage = partage
        v.debut = debut
        partage?.ajouter(v)
        v.montrer(image)
        context.coordinator.image = image
        return v
    }
    func updateNSView(_ v: VueDefilante, context: Context) {
        guard context.coordinator.image !== image else { return }
        context.coordinator.image = image
        v.debut = nil
        v.montrer(image)
    }
    final class Coordinateur { var image: CGImage? }
    func makeCoordinator() -> Coordinateur { Coordinateur() }
}

// MARK: - Avant / après

enum VoirAvantApres: Hashable { case avant, rideau, apres }

/// Ce que l'on compare : deux images, ou deux morceaux de vidéo joués ensemble.
enum PaireAvantApres {
    case images(CGImage, CGImage?)
    case videos(AVPlayer, AVPlayer, CGSize)
}

/// Les deux images l'une sur l'autre ; celle d'avant n'est visible qu'à gauche du rideau.
final class DeuxCalques: NSView {
    private let avant: CALayer, apres: CALayer, masque = CALayer()
    var mode = VoirAvantApres.apres { didSet { placer() } }
    var rideau: CGFloat = 0.5 { didSet { placer() } }       // place dans la fenêtre, de 0 à 1

    init(_ p: PaireAvantApres, echelle e: CGFloat) {
        let t: CGSize
        switch p {
        case let .images(a, b):
            (avant, apres) = (CALayer(), CALayer())
            avant.contents = a; apres.contents = b
            t = CGSize(width: a.width, height: a.height)
        case let .videos(a, b, s):
            let (x, y) = (AVPlayerLayer(player: a), AVPlayerLayer(player: b))
            x.videoGravity = .resize; y.videoGravity = .resize
            (avant, apres) = (x, y)
            t = s
        }
        super.init(frame: NSRect(x: 0, y: 0, width: t.width / e, height: t.height / e))
        wantsLayer = true
        masque.backgroundColor = .black
        for c in [apres, avant] { c.frame = bounds; c.contentsGravity = .resize; c.minificationFilter = .trilinear; layer?.addSublayer(c) }
        avant.mask = masque
    }
    required init?(coder: NSCoder) { nil }

    /// Le rideau répond dès le premier clic, même si la fenêtre n'était pas devant.
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    /// Nouvelle version (autre qualité) : on la glisse à la place de l'ancienne, sans toucher au zoom.
    func changer(apres im: CGImage?) { sansAnimation { apres.contents = im } }

    /// Le rideau est fixe à l'écran : sa place dans l'image dépend du zoom et du défilement.
    func placer() {
        guard let v = enclosingScrollView?.contentView.bounds else { return }
        let x: CGFloat = switch mode { case .avant: bounds.width; case .apres: 0; case .rideau: min(bounds.width, max(0, v.minX + v.width * rideau)) }
        sansAnimation { masque.frame = CGRect(x: 0, y: 0, width: x, height: bounds.height) }
    }

    private func sansAnimation(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }
}

private struct VueDeuxCalques: NSViewRepresentable {
    let paire: PaireAvantApres
    let mode: VoirAvantApres
    @Binding var rideau: CGFloat

    func makeNSView(context: Context) -> VueDefilante {
        let v = VueDefilante(frame: .zero)
        let d = DeuxCalques(paire, echelle: NSScreen.main?.backingScaleFactor ?? 2)
        d.mode = mode; d.rideau = rideau
        v.poser(d)
        v.glisseRideau = { rideau = $0 }
        if case let .images(_, b) = paire { context.coordinator.apres = b }
        return v
    }
    func updateNSView(_ v: VueDefilante, context: Context) {
        guard let d = v.documentView as? DeuxCalques else { return }
        if case let .images(_, b) = paire, context.coordinator.apres !== b { context.coordinator.apres = b; d.changer(apres: b) }
        if d.mode != mode { d.mode = mode }
        if d.rideau != rideau { d.rideau = rideau }
        v.window?.invalidateCursorRects(for: v)
    }
    final class Coordinateur { var apres: CGImage? }
    func makeCoordinator() -> Coordinateur { Coordinateur() }
}

struct AvantApres: View {
    let paire: PaireAvantApres
    let mode: VoirAvantApres
    @State private var place: CGFloat = 0.5

    var body: some View {
        GeometryReader { g in
            VueDeuxCalques(paire: paire, mode: mode, rideau: $place)
            if mode == .rideau {
                ZStack {
                    Rectangle().fill(.white).frame(width: 2)
                    Image(systemName: "chevron.left.chevron.right").font(.caption.bold()).foregroundStyle(.black)
                        .frame(width: 30, height: 30).background(.white, in: Circle())
                }
                .shadow(color: .black.opacity(0.45), radius: 3)
                .frame(width: 36, height: g.size.height)
                .allowsHitTesting(false)            // la vue en dessous s'en occupe : elle seule sait distinguer rideau et déplacement
                .position(x: place * g.size.width, y: g.size.height / 2)
                .accessibilityElement().accessibilityLabel("Before and after curtain").accessibilityValue(Text(verbatim: "\(Int(place * 100)) %"))
                .accessibilityAdjustableAction { place = min(1, max(0, place + ($0 == .increment ? 0.1 : -0.1))) }
            }
        }
        .clipped()
    }
}

/// Une photo que l'on peut agrandir : l'aperçu d'abord, l'image entière dès qu'elle est là.
struct PhotoZoomable: View {
    let asset: PHAsset
    var partage: ZoomPartage?
    var debut: CGPoint?
    @State private var image: CGImage?
    @State private var progres: Double?

    var body: some View {
        ZStack {
            if let image { VueZoom(image: image, partage: partage, debut: debut) } else { VueImage(asset: asset) }
            if let progres, progres < 1 { JaugeICloud(progres: progres) }
        }
        .task(id: asset.localIdentifier) {
            image = nil
            let im = await Images.entiere(asset) { p in DispatchQueue.main.async { progres = p } }
            progres = nil
            if !Task.isCancelled { image = im }
        }
        .accessibilityElement().accessibilityLabel(Format.description(asset)).accessibilityAddTraits(.isImage)
    }
}
