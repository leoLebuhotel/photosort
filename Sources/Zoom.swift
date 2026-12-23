// Zooming, as in Photos: pinch, two-finger scroll, double-click. Two photos being compared move together.
// Before / after: a single view holds both pictures, with a curtain between them. Going from one to the other doesn't change the zoom.
import AVFoundation
import Photos
import SwiftUI

/// Links several views: what is done on one is done on the others.
@MainActor
final class SharedZoom {
    private var views: [WeakView] = []
    private var isRunning = false
    private struct WeakView { weak var v: ZoomScrollView? }

    fileprivate func register(_ v: ZoomScrollView) { views.removeAll { $0.v == nil }; views.append(WeakView(v: v)) }

    fileprivate func follow(_ s: ZoomScrollView) {
        guard !isRunning, views.count > 1 else { return }
        isRunning = true
        defer { isRunning = false }
        let (z, p) = s.position
        for x in views { if let v = x.v, v !== s { v.position = (z, p) } }
    }

    func toggleZoom(to p: CGPoint? = nil) { for x in views { x.v?.toggleZoom(to: p) } }
}

/// Keeps the picture centered when it is smaller than the window.
private final class CenteredClipView: NSClipView {
    override func constrainBoundsRect(_ r: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(r)
        guard let d = documentView?.frame else { return r }
        if d.width < r.width { r.origin.x = (d.width - r.width) / 2 }
        if d.height < r.height { r.origin.y = (d.height - r.height) / 2 }
        return r
    }
}

final class ZoomScrollView: NSScrollView {
    weak var sharedZoom: SharedZoom?
    var start: CGPoint?                 // zoom right away on this point (0…1, origin at the top left)
    private var isReady = false
    var onCurtainMove: ((CGFloat) -> Void)?      // new place of the curtain, from 0 to 1
    private var holdsCurtain = false

    override init(frame f: NSRect) {
        super.init(frame: f)
        let c = CenteredClipView()
        c.drawsBackground = false
        contentView = c
        drawsBackground = false
        allowsMagnification = true
        maxMagnification = 8
        hasVerticalScroller = true; hasHorizontalScroller = true
        autohidesScrollers = true; scrollerStyle = .overlay
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsMoved), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { nil }

    var fitScale: CGFloat {
        guard let d = documentView?.frame.size, d.width > 0, d.height > 0, bounds.width > 0 else { return 1 }
        return min(bounds.width / d.width, bounds.height / d.height)
    }

    func show(_ im: CGImage) {
        let e = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let v = NSImageView(frame: NSRect(x: 0, y: 0, width: CGFloat(im.width) / e, height: CGFloat(im.height) / e))
        v.image = NSImage(cgImage: im, size: v.frame.size)
        v.imageScaling = .scaleAxesIndependently
        v.unregisterDraggedTypes()
        setDocument(v)
    }

    func setDocument(_ v: NSView) {
        documentView = v
        isReady = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard documentView != nil, bounds.width > 1 else { return }
        let a = fitScale, wasFitted = abs(magnification - minMagnification) < 0.001
        minMagnification = min(a, 1)
        if !isReady {
            isReady = true
            magnification = a
            if let start { toggleZoom(to: start, animated: false) }
        } else if wasFitted { magnification = min(a, 1) }
        (documentView as? TwoLayerView)?.updateMask()
    }

    /// Zoom relative to the fitted size, and center (0…1).
    var position: (CGFloat, CGPoint) {
        get {
            let r = contentView.bounds, d = documentView?.frame.size ?? .zero
            guard d.width > 0, d.height > 0 else { return (1, CGPoint(x: 0.5, y: 0.5)) }
            return (magnification / fitScale, CGPoint(x: r.midX / d.width, y: r.midY / d.height))
        }
        set {
            guard let d = documentView?.frame.size, isReady else { return }
            setMagnification(newValue.0 * fitScale, centeredAt: CGPoint(x: newValue.1.x * d.width, y: newValue.1.y * d.height))
        }
    }

    /// The whole picture, or pixel for pixel around the given point.
    func toggleZoom(to p: CGPoint? = nil, animated: Bool = true) {
        guard let d = documentView?.frame.size else { return }
        let c = p.map { CGPoint(x: $0.x * d.width, y: (1 - $0.y) * d.height) } ?? CGPoint(x: d.width / 2, y: d.height / 2)
        let target: CGFloat = magnification > fitScale * 1.05 ? fitScale : max(1, fitScale * 2)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animator().setMagnification(target, centeredAt: c) } else { setMagnification(target, centeredAt: c) }
    }

    override func mouseDown(with e: NSEvent) {
        holdsCurtain = e.clickCount == 1 && isOnCurtain(e)
        if holdsCurtain { return dragCurtain(e) }
        guard e.clickCount == 2, let d = documentView else { return super.mouseDown(with: e) }
        let p = d.convert(e.locationInWindow, from: nil)
        toggleZoom(to: CGPoint(x: p.x / max(1, d.frame.width), y: 1 - p.y / max(1, d.frame.height)))
    }

    /// On the curtain, or anywhere while the picture isn't zoomed in: there is nothing else to move then.
    private func isOnCurtain(_ e: NSEvent) -> Bool {
        guard let d = documentView as? TwoLayerView, d.mode == .curtain else { return false }
        return magnification <= fitScale * 1.01 || abs(convert(e.locationInWindow, from: nil).x - bounds.width * d.curtain) < 22
    }

    private func dragCurtain(_ e: NSEvent) { onCurtainMove?(min(1, max(0, convert(e.locationInWindow, from: nil).x / max(1, bounds.width)))) }

    override func mouseUp(with e: NSEvent) { if holdsCurtain { holdsCurtain = false } else { super.mouseUp(with: e) } }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let d = documentView as? TwoLayerView, d.mode == .curtain else { return }
        addCursorRect(NSRect(x: bounds.width * d.curtain - 22, y: 0, width: 44, height: bounds.height), cursor: .resizeLeftRight)
    }

    /// Drag to move around in the picture, or to move the curtain.
    override func mouseDragged(with e: NSEvent) {
        if holdsCurtain { return dragCurtain(e) }
        var o = contentView.bounds.origin
        o.x -= e.deltaX / magnification
        o.y += e.deltaY / magnification
        contentView.setBoundsOrigin(contentView.constrainBoundsRect(NSRect(origin: o, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    @objc private func boundsMoved() { (documentView as? TwoLayerView)?.updateMask(); if isReady { sharedZoom?.follow(self) } }
}

struct ZoomImageView: NSViewRepresentable {
    let image: CGImage
    var sharedZoom: SharedZoom?
    var start: CGPoint?

    func makeNSView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView(frame: .zero)
        v.sharedZoom = sharedZoom
        v.start = start
        sharedZoom?.register(v)
        v.show(image)
        context.coordinator.image = image
        return v
    }
    func updateNSView(_ v: ZoomScrollView, context: Context) {
        guard context.coordinator.image !== image else { return }
        context.coordinator.image = image
        v.start = nil
        v.show(image)
    }
    final class Coordinator { var image: CGImage? }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

// MARK: - Before / after

enum BeforeAfterMode: Hashable { case before, curtain, after }

/// What is being compared: two pictures, or two pieces of video playing together.
enum BeforeAfterPair {
    case images(CGImage, CGImage?)
    case videos(AVPlayer, AVPlayer, CGSize)
}

/// The two pictures on top of each other; the "before" one is only visible left of the curtain.
final class TwoLayerView: NSView {
    private let before: CALayer, after: CALayer, maskLayer = CALayer()
    var mode = BeforeAfterMode.after { didSet { updateMask() } }
    var curtain: CGFloat = 0.5 { didSet { updateMask() } }       // place in the window, from 0 to 1

    init(_ p: BeforeAfterPair, scale e: CGFloat) {
        let t: CGSize
        switch p {
        case let .images(a, b):
            (before, after) = (CALayer(), CALayer())
            before.contents = a; after.contents = b
            t = CGSize(width: a.width, height: a.height)
        case let .videos(a, b, s):
            let (x, y) = (AVPlayerLayer(player: a), AVPlayerLayer(player: b))
            x.videoGravity = .resize; y.videoGravity = .resize
            (before, after) = (x, y)
            t = s
        }
        super.init(frame: NSRect(x: 0, y: 0, width: t.width / e, height: t.height / e))
        wantsLayer = true
        maskLayer.backgroundColor = .black
        for c in [after, before] { c.frame = bounds; c.contentsGravity = .resize; c.minificationFilter = .trilinear; layer?.addSublayer(c) }
        before.mask = maskLayer
    }
    required init?(coder: NSCoder) { nil }

    /// The curtain responds to the first click, even if the window wasn't in front.
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    /// New version (another quality): it takes the place of the old one, without changing the zoom.
    func replace(after im: CGImage?) { withoutAnimation { after.contents = im } }

    /// The curtain is fixed on screen: its place in the picture depends on the zoom and the scrolling.
    func updateMask() {
        guard let v = enclosingScrollView?.contentView.bounds else { return }
        let x: CGFloat = switch mode { case .before: bounds.width; case .after: 0; case .curtain: min(bounds.width, max(0, v.minX + v.width * curtain)) }
        withoutAnimation { maskLayer.frame = CGRect(x: 0, y: 0, width: x, height: bounds.height) }
    }

    private func withoutAnimation(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }
}

private struct TwoLayerRepresentable: NSViewRepresentable {
    let pair: BeforeAfterPair
    let mode: BeforeAfterMode
    @Binding var curtain: CGFloat

    func makeNSView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView(frame: .zero)
        let d = TwoLayerView(pair, scale: NSScreen.main?.backingScaleFactor ?? 2)
        d.mode = mode; d.curtain = curtain
        v.setDocument(d)
        v.onCurtainMove = { curtain = $0 }
        if case let .images(_, b) = pair { context.coordinator.after = b }
        return v
    }
    func updateNSView(_ v: ZoomScrollView, context: Context) {
        guard let d = v.documentView as? TwoLayerView else { return }
        if case let .images(_, b) = pair, context.coordinator.after !== b { context.coordinator.after = b; d.replace(after: b) }
        if d.mode != mode { d.mode = mode }
        if d.curtain != curtain { d.curtain = curtain }
        v.window?.invalidateCursorRects(for: v)
    }
    final class Coordinator { var after: CGImage? }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

struct BeforeAfterView: View {
    let pair: BeforeAfterPair
    let mode: BeforeAfterMode
    @State private var curtainPosition: CGFloat = 0.5

    var body: some View {
        GeometryReader { g in
            TwoLayerRepresentable(pair: pair, mode: mode, curtain: $curtainPosition)
            if mode == .curtain {
                ZStack {
                    Rectangle().fill(.white).frame(width: 2)
                    Image(systemName: "chevron.left.chevron.right").font(.caption.bold()).foregroundStyle(.black)
                        .frame(width: 30, height: 30).background(.white, in: Circle())
                }
                .shadow(color: .black.opacity(0.45), radius: 3)
                .frame(width: 36, height: g.size.height)
                .allowsHitTesting(false)            // the view below takes care of it: only it can tell the curtain from panning
                .position(x: curtainPosition * g.size.width, y: g.size.height / 2)
                .accessibilityElement().accessibilityLabel("Before and after curtain").accessibilityValue(Text(verbatim: "\(Int(curtainPosition * 100)) %"))
                .accessibilityAdjustableAction { curtainPosition = min(1, max(0, curtainPosition + ($0 == .increment ? 0.1 : -0.1))) }
            }
        }
        .clipped()
    }
}

/// A photo that can be zoomed: the preview first, the full picture as soon as it is there.
struct ZoomablePhoto: View {
    let asset: PHAsset
    var sharedZoom: SharedZoom?
    var start: CGPoint?
    /// Shown instead of its own picture: another key photo, not saved yet.
    var picture: CGImage?
    @State private var image: CGImage?
    @State private var progress: Double?

    var body: some View {
        ZStack {
            if let image = picture ?? image { ZoomImageView(image: image, sharedZoom: sharedZoom, start: start) } else { PhotoView(asset: asset) }
            if let progress, progress < 1 { ICloudProgress(progress: progress) }
        }
        .task(id: asset.localIdentifier) {
            image = nil
            if picture != nil { return }
            let im = await Images.fullSize(asset) { p in DispatchQueue.main.async { progress = p } }
            progress = nil
            if !Task.isCancelled { image = im }
        }
        .accessibilityElement().accessibilityLabel(Format.description(asset)).accessibilityAddTraits(.isImage)
    }
}
