// Shows photos and videos. If the original is only on iCloud, it is downloaded on demand
// with a progress gauge. Never asks for more pixels than the screen can show.
import AVFoundation
import Photos
import PhotosUI
import SwiftUI

enum Images {
    static let manager: PHCachingImageManager = {
        let g = PHCachingImageManager()
        g.allowsCachingHighQualityImages = false
        return g
    }()

    static func options(allowsNetwork: Bool = true) -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic     // a blurry version right away, the sharp one next
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = allowsNetwork
        return o
    }

    /// Prepares the next photos, so that there is no waiting.
    static func preload(_ l: [PHAsset], pixels: CGFloat) {
        let photos = l.filter { !($0 is DemoAsset) }
        guard !photos.isEmpty else { return }
        manager.startCachingImages(for: photos, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFit, options: options())
    }

    static func stopPreloading() { manager.stopCachingImagesForAllAssets() }

    /// Local image, without downloading anything. Call it off the main thread.
    static func local(_ a: PHAsset, maxSide: CGFloat) -> CGImage? {
        if let d = a as? DemoAsset { return d.image(Int(maxSide)) }
        let o = PHImageRequestOptions()
        o.isSynchronous = true
        o.resizeMode = .exact
        o.isNetworkAccessAllowed = false
        var cg: CGImage?
        for mode in [PHImageRequestOptionsDeliveryMode.highQualityFormat, .fastFormat] where cg == nil {
            o.deliveryMode = mode
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: maxSide, height: maxSide), contentMode: .aspectFit, options: o) { i, _ in cg = i?.cg }
        }
        return cg
    }

    /// The whole picture at full size, downloaded if needed: for zooming.
    static func fullSize(_ a: PHAsset, onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async -> CGImage? {
        if let d = a as? DemoAsset { return await Task.detached { d.image(max(d.pixelWidth, d.pixelHeight)) }.value }
        let o = PHImageRequestOptions()
        o.deliveryMode = .highQualityFormat
        o.isNetworkAccessAllowed = true
        o.progressHandler = { p, _, _, _ in onProgress(p) }
        return await withCheckedContinuation { c in
            PHImageManager.default().requestImage(for: a, targetSize: PHImageManagerMaximumSize, contentMode: .default, options: o) { i, _ in c.resume(returning: i?.cg) }
        }
    }
}

/// An image request under way. It can be cancelled safely even if the answer arrives at the same time.
private final class ImageRequest: @unchecked Sendable {
    private let l = NSLock()
    private var id: PHImageRequestID?
    private var continuation: CheckedContinuation<Void, Never>?
    private var isFinished = false

    func wait(_ c: CheckedContinuation<Void, Never>) {
        l.lock(); defer { l.unlock() }
        if isFinished { c.resume() } else { continuation = c }
    }
    func set(_ i: PHImageRequestID) {
        l.lock(); let f = isFinished; id = i; l.unlock()
        if f { Images.manager.cancelImageRequest(i) }
    }
    func finish(cancel: Bool = false) {
        l.lock()
        let s = continuation, i = id
        continuation = nil; isFinished = true
        l.unlock()
        if cancel, let i { Images.manager.cancelImageRequest(i) }
        s?.resume()
    }
}

/// A photo (or a frame of a video), loaded from the Mac or from iCloud, at the size it is shown.
struct PhotoView: View {
    let asset: PHAsset
    var fills = false
    var allowsNetwork = true
    @Environment(\.displayScale) private var scale
    @State private var image: PlatformImage?
    @State private var progress: Double?
    @State private var didFail = false
    @State private var shownID: String?

    var body: some View {
        GeometryReader { g in
            ZStack {
                if let image, shownID == asset.localIdentifier {
                    Image(platform: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: fills ? .fill : .fit)
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                } else if fills {
                    Rectangle().fill(.quaternary)
                }
                if let progress, progress < 1 {
                    ICloudProgress(progress: progress, isSmall: g.size.width < 200)
                } else if didFail && image == nil {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.secondary)
                        .help("This photo couldn't be loaded. Check your internet connection.")
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .task(id: "\(asset.localIdentifier)|\(pixels(g.size))") { await load(pixels(g.size)) }
        }
        .accessibilityElement()
        .accessibilityLabel(Format.description(asset))
        .accessibilityAddTraits(.isImage)
    }

    /// Longest side in pixels, rounded in steps so that resizing doesn't reload it every time.
    private func pixels(_ t: CGSize) -> CGFloat {
        min(3072, max(128, (max(t.width, t.height) * scale / 256).rounded(.up) * 256))
    }

    private func load(_ pixels: CGFloat) async {
        let id = asset.localIdentifier
        progress = nil; didFail = false
        if shownID != id { image = nil; shownID = id }
        if let d = asset as? DemoAsset {
            let cg = await Task.detached(priority: .userInitiated) { d.image(Int(pixels)) }.value
            if !Task.isCancelled, let cg { image = PlatformImage(cg: cg) }
            return
        }
        let request = ImageRequest()
        let o = Images.options(allowsNetwork: allowsNetwork)
        o.progressHandler = { p, _, _, _ in DispatchQueue.main.async { if shownID == id { progress = p } } }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                request.wait(c)
                request.set(Images.manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFit, options: o) { img, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let wasCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    DispatchQueue.main.async {
                        if shownID == id, !wasCancelled {
                            if let img { image = img }
                            if !isDegraded { progress = nil; didFail = image == nil }
                        }
                        if !isDegraded || wasCancelled { request.finish() }
                    }
                })
            }
        } onCancel: { request.finish(cancel: true) }
    }
}

struct ICloudProgress: View {
    let progress: Double
    var isSmall = false
    var body: some View {
        VStack(spacing: 8) {
            ProgressView(value: progress).progressViewStyle(.circular).controlSize(isSmall ? .small : .regular)
            if !isSmall { Text("Downloading from iCloud…").font(.callout) }
        }
        .padding(isSmall ? 6 : 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Video

/// Plays a video: starts by itself, muted, in a loop, with a bar to move through it. Or the motion of a Live Photo, once asked.
@MainActor
@Observable
final class VideoPlayback {
    private(set) var player: AVPlayer?
    private(set) var progress: Double?
    var duration: Double = 0
    var elapsed: Double = 0
    var isPaused = false
    var isMuted = true { didSet { player?.isMuted = isMuted } }
    /// Only this part plays.
    var trim: Trim? { didSet { if trim != oldValue { limit() } } }
    /// A handle is being moved: the picture under it is shown, still.
    private(set) var isScrubbing = false
    /// The motion of a Live Photo waits to be asked: until then, the photo stays on screen.
    private let waits: Bool
    /// The view that shows the video. The previous one is still leaving when the next one is already there: it must not stop anything.
    private(set) var viewID: UUID?
    @ObservationIgnored private var key = ""
    /// Videos already seen or prepared, paused: they start right away, without asking iCloud again.
    @ObservationIgnored private var readyPlayers: [(key: String, player: AVPlayer)] = []
    @ObservationIgnored private var requests: [String: PHImageRequestID] = [:]
    @ObservationIgnored private var upcoming: Set<String> = []
    @ObservationIgnored private var loopObserver: NSObjectProtocol?
    @ObservationIgnored private var timeObserver: Any?
    /// The motion of Live Photos, and made-up videos: files of our own, deleted once they are no longer needed.
    @ObservationIgnored private var files: [String: Task<URL?, Never>] = [:]
    @ObservationIgnored private var wantedTime: Double?
    @ObservationIgnored private var isSeeking = false

    init(waits: Bool = false) { self.waits = waits }

    /// Changes if the video is edited.
    static func key(_ a: PHAsset) -> String { "\(a.localIdentifier)|\(a.modificationDate?.timeIntervalSince1970 ?? 0)" }

    func load(_ a: PHAsset, viewID v: UUID, trim t: Trim? = nil) {
        stop()
        viewID = v; key = Self.key(a); trim = t
        duration = a.duration; elapsed = 0; isPaused = waits
        if let l = readyPlayers.first(where: { $0.key == key })?.player, l.currentItem?.status != .failed { play(l, duration: a.duration) } else { requestItem(a) }
        dropStale()
    }

    /// The next videos, requested early: one that is only on iCloud has already started to arrive when its turn comes.
    func prepare(_ l: [PHAsset]) {
        upcoming = Set(l.map(Self.key))
        for a in l where !readyPlayers.contains(where: { $0.key == Self.key(a) }) { requestItem(a) }
        dropStale()
    }

    private func requestItem(_ a: PHAsset) {
        let k = Self.key(a), d = a.duration
        if a is DemoAsset || a.mediaType == .image {
            guard files[k] == nil else { return }
            let t = Task<URL?, Never> { if let d = a as? DemoAsset { try? await d.movie() } else { try? await Compressor.motionFile(a) } }
            files[k] = t
            Task {
                guard let f = await t.value, files[k] != nil else { files[k] = nil; return }
                let l = AVURLAsset(url: f), d = (try? await l.load(.duration).seconds) ?? 0
                if files[k] != nil { receive(AVPlayerItem(asset: l), k, duration: d) }
            }
            return
        }
        guard requests[k] == nil else { return }
        let o = PHVideoRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .automatic
        o.progressHandler = { p, _, _, _ in DispatchQueue.main.async { if self.key == k { self.progress = p } } }
        requests[k] = PHImageManager.default().requestPlayerItem(forVideo: a, options: o) { i, _ in DispatchQueue.main.async { self.receive(i, k, duration: d) } }
    }

    func receive(_ item: AVPlayerItem?, _ k: String, duration d: Double) {
        requests[k] = nil
        if key == k { progress = nil }
        guard let item, key == k || upcoming.contains(k) else { return }
        let l = AVPlayer(playerItem: item)
        for x in readyPlayers.filter({ $0.key != k }).dropLast(5) { forget(x.key) }
        readyPlayers = readyPlayers.filter { $0.key != k }.suffix(5) + [(k, l)]
        if key == k { play(l, duration: d) }
    }

    /// What is no longer needed doesn't slow down the rest.
    private func dropStale() {
        for (k, id) in requests where k != key && !upcoming.contains(k) { PHImageManager.default().cancelImageRequest(id); requests[k] = nil }
    }

    /// Deletes a file of our own, even if it is still on its way.
    private func forget(_ k: String) {
        guard let t = files.removeValue(forKey: k) else { return }
        Task.detached { if let f = await t.value { try? FileManager.default.removeItem(at: f) } }
    }

    func play(_ item: AVPlayerItem, duration d: Double) { play(AVPlayer(playerItem: item), duration: d) }

    /// From the beginning, or from where it stopped.
    private func play(_ l: AVPlayer, duration d: Double) {
        let item = l.currentItem, here = l.currentTime().seconds, start = trim?.start ?? 0, isOutside = here > (trim?.end ?? d) - 0.2 || here < start - 0.01
        if isOutside { l.seek(to: Self.time(start), toleranceBefore: .zero, toleranceAfter: .zero) }
        l.isMuted = isMuted
        l.preventsDisplaySleepDuringVideoPlayback = false
        // the end of what is kept, or of the video
        loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak l] _ in
            MainActor.assumeIsolated {
                l?.seek(to: Self.time(self?.trim?.start ?? 0), toleranceBefore: .zero, toleranceAfter: .zero)
                if self?.isScrubbing != true, self?.isPaused != true { l?.play() }
            }
        }
        timeObserver = l.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { if let self, !self.isPaused, !self.isScrubbing { self.elapsed = t.seconds } }
        }
        duration = d
        elapsed = isOutside ? start : here
        isPaused = waits
        player = l
        limit()
        if !isPaused { l.play() }
    }

    private static func time(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 600) }

    /// The player stops at the end of the part that is kept, then starts it again.
    private func limit() {
        guard let player else { return }
        player.currentItem?.forwardPlaybackEndTime = trim.map { Self.time($0.end) } ?? .invalid
        let start = trim?.start ?? 0
        if !isScrubbing, elapsed < start - 0.01 || elapsed > (trim?.end ?? duration) { seek(start) }
    }

    func togglePlay() {
        guard let player else { return }
        isPaused.toggle()
        isPaused ? player.pause() : player.play()
    }

    /// L held down: what is kept plays from its start, then the photo comes back.
    func watch(_ on: Bool, sound: Bool) {
        guard let player else { return }
        player.isMuted = on ? !sound : isMuted
        if on { seek(trim?.start ?? 0); isPaused = false; player.play() } else { isPaused = true; player.pause() }
    }

    func seek(_ t: Double) {
        elapsed = t
        player?.seek(to: Self.time(t), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Shows this moment while a handle moves. The next picture is only asked for once the last one is there: the picture keeps up.
    func scrub(_ t: Double) {
        guard let player else { return }
        if !isScrubbing { isScrubbing = true; player.pause() }
        elapsed = t
        wantedTime = t
        catchUp(player)
    }

    private func catchUp(_ l: AVPlayer) {
        guard !isSeeking, let t = wantedTime else { return }
        wantedTime = nil; isSeeking = true
        l.seek(to: Self.time(t), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.isSeeking = false; self?.catchUp(l) }
        }
    }

    /// The handle is released: what is kept plays from its start.
    func endScrub(fromStart: Bool = true) {
        guard isScrubbing else { return }
        isScrubbing = false; wantedTime = nil
        if fromStart { seek(trim?.start ?? 0); isPaused = false }
        if !isPaused { player?.play() }
    }

    func stop() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        timeObserver = nil; loopObserver = nil; player = nil; progress = nil; viewID = nil; key = ""
        trim = nil; isScrubbing = false; wantedTime = nil
    }

    /// This view is going away: stop, unless another one has already taken over.
    func leave(_ v: UUID) { if viewID == v { stop(); dropStale() } }

    /// Leaving the page: nothing left to play or to wait for.
    func close() { stop(); upcoming = []; readyPlayers = []; dropStale(); for k in files.keys { forget(k) } }
}

struct VideoView: View {
    let asset: PHAsset
    @Bindable var playback: VideoPlayback
    var trim: Trim? = nil
    @State private var key = UUID()

    var body: some View {
        ZStack {
            PhotoView(asset: asset)
            if playback.viewID == key {
                if let l = playback.player { VideoLayer(player: l).allowsHitTesting(false) }
                if let p = playback.progress, p < 1 { ICloudProgress(progress: p) }
            }
        }
        .task(id: asset.localIdentifier) { playback.load(asset, viewID: key, trim: trim) }
        .onChange(of: trim) { if playback.viewID == key { playback.trim = trim } }
        .onDisappear { playback.leave(key) }
    }
}

/// The motion of a Live Photo over its picture: hidden until it plays, or a handle of the strip moves.
struct MotionView: View {
    let asset: PHAsset
    @Bindable var playback: VideoPlayback
    /// Held L, or the pointer on "LIVE".
    let isWatched: Bool
    var sound = false
    var trim: Trim? = nil
    @State private var key = UUID()

    var body: some View {
        let isShown = playback.viewID == key && playback.player != nil && (isWatched || !playback.isPaused || playback.isScrubbing)
        ZStack {
            if playback.viewID == key, let l = playback.player { VideoLayer(player: l).opacity(isShown ? 1 : 0) }
            else { LivePhotoView(asset: asset, isPlaying: isWatched, sound: sound).opacity(isWatched ? 1 : 0) }     // still on its way
        }
        .allowsHitTesting(false)
        // not for every photo when sorting fast
        .task(id: asset.localIdentifier) { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { playback.load(asset, viewID: key, trim: trim) } }
        .onChange(of: trim) { if playback.viewID == key { playback.trim = trim } }
        .onChange(of: isWatched) {
            guard playback.viewID == key, playback.player != nil else { return }
            playback.watch(isWatched, sound: sound)
        }
        // it arrives while L is already held down
        .onChange(of: playback.player != nil) { if isWatched, playback.viewID == key { playback.watch(true, sound: sound) } }
        .onChange(of: sound) { if isWatched { playback.player?.isMuted = !sound } }
        .onDisappear { playback.leave(key) }
    }
}

/// Play, pause, position and sound.
struct VideoControls: View {
    @Bindable var playback: VideoPlayback

    var body: some View {
        HStack(spacing: 10) {
            Button { playback.togglePlay() } label: { Image(systemName: playback.isPaused ? "play.fill" : "pause.fill").frame(width: 16) }
                .help("Play or pause (Space)").accessibilityLabel(playback.isPaused ? "Play" : "Pause")
            Slider(value: Binding(get: { min(playback.elapsed, playback.duration) }, set: { playback.seek($0) }), in: 0...max(playback.duration, 0.1))
                .controlSize(.small).frame(minWidth: 120, maxWidth: 320).accessibilityLabel("Position")
            Text("\(Format.duration(playback.elapsed)) / \(Format.duration(playback.duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button { playback.isMuted.toggle() } label: { Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 18) }
                .help("Turn sound on or off (M)").accessibilityLabel(playback.isMuted ? "Turn sound on" : "Turn sound off")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

struct VideoLayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let c = AVPlayerLayer(player: player)
        c.videoGravity = .resizeAspect
        v.layer = c
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { (v.layer as? AVPlayerLayer)?.player = player }
}

// MARK: - Live Photo

/// The motion of a Live Photo, played while `isPlaying` is true.
struct LivePhotoView: NSViewRepresentable {
    let asset: PHAsset
    let isPlaying: Bool
    var sound = false

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var request: PHImageRequestID?; var id = ""; var isPlaying = false
        /// It starts again for as long as it is being watched.
        func livePhotoView(_ v: PHLivePhotoView, didEndPlaybackWith style: PHLivePhotoViewPlaybackStyle) { if isPlaying { v.startPlayback(with: .full) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PHLivePhotoView {
        let v = PHLivePhotoView()
        v.contentMode = .aspectFit
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: PHLivePhotoView, context: Context) {
        let c = context.coordinator, changed = c.isPlaying != isPlaying
        c.isPlaying = isPlaying
        v.isMuted = !sound
        if c.id != asset.localIdentifier && !(asset is DemoAsset) {
            c.id = asset.localIdentifier
            v.livePhoto = nil
            let o = PHLivePhotoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .opportunistic
            c.request = PHImageManager.default().requestLivePhoto(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: o) { p, _ in
                guard let p else { return }
                v.livePhoto = p
                if c.isPlaying { v.startPlayback(with: .full) }
            }
        }
        if changed { if isPlaying { v.startPlayback(with: .full) } else { v.stopPlayback() } }
    }

    static func dismantleNSView(_ v: PHLivePhotoView, coordinator c: Coordinator) {
        c.isPlaying = false
        v.stopPlayback()
        if let d = c.request { PHImageManager.default().cancelImageRequest(d) }
    }
}

/// The L key: a short press removes the motion or puts it back, a long press shows it with sound until the key is released.
@MainActor
@Observable
final class LivePress {
    private(set) var isPlaying = false
    @ObservationIgnored private var isDown = false
    @ObservationIgnored private var delay: Task<Void, Never>?
    static let delay = Duration.milliseconds(300)

    func handle(_ phase: KeyPress.Phases, onShortPress: () -> Void) {
        if phase == .down {
            stop()
            isDown = true
            delay = Task { [weak self] in
                try? await Task.sleep(for: Self.delay)
                if !Task.isCancelled, let self, self.isDown { self.isPlaying = true }
            }
        } else if phase == .up, isDown {
            let wasWatching = isPlaying
            stop()
            if !wasWatching { onShortPress() }
        }
    }

    func stop() { delay?.cancel(); delay = nil; isDown = false; if isPlaying { isPlaying = false } }
}

extension KeyPress {
    /// Is it the L key, or the one chosen in the settings? Its release counts even if a ⌘ key is still down.
    @MainActor var isMotionKey: Bool { (phase == .up || modifiers.isDisjoint(with: [.command, .option, .control])) && characters.lowercased() == Action.live.shortcutKey }
}
