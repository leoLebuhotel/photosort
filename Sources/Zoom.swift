// Le zoom, comme dans Photos : pincer, défiler à deux doigts, double-cliquer. Deux photos comparées bougent ensemble.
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
        guard e.clickCount == 2, let d = documentView else { return super.mouseDown(with: e) }
        let p = d.convert(e.locationInWindow, from: nil)
        basculer(vers: CGPoint(x: p.x / max(1, d.frame.width), y: 1 - p.y / max(1, d.frame.height)))
    }

    /// Glisser pour se déplacer dans l'image.
    override func mouseDragged(with e: NSEvent) {
        var o = contentView.bounds.origin
        o.x -= e.deltaX / magnification
        o.y += e.deltaY / magnification
        contentView.setBoundsOrigin(contentView.constrainBoundsRect(NSRect(origin: o, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    @objc private func bouge() { if pret { partage?.suivre(self) } }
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
