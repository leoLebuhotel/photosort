// Compresses a photo or a video: a few options with their size, a before / after preview, and what won't be kept.
// Keyboard: ← → from one option to the next, 1 to 9 to jump to one, ↑ ↓ for the quality in "Custom", A before / after, C curtain, R or J to keep only the RAW or the JPEG, P video preview, Return to confirm.
// The slider is in "Custom". Photos: the quality shown is measured on the result. Videos: no score, no simple
// measure is reliable (checked against VMAF); before and after are compared by eye.
import AVFoundation
import Photos
import SwiftUI

struct CompressionPanel: View {
    let asset: PHAsset
    /// Live Photo: remove the motion, whatever the setting of the picture (L). The sorting page turns it on by default.
    @State var removesMotion = false
    /// Only this part is kept, whatever the setting of the picture.
    @State var trim: Trim? = nil
    let onConfirm: (CompressionSetting) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var setting = CompressionSetting(quality: 70, maxSide: 0)
    @State private var isCustom = false
    @State private var livePress = LivePress()
    @FocusState private var focus: Bool
    @State private var sources: Compressor.Sources?
    @State private var downloadProgress: Double?
    @State private var errorText: String?
    @State private var bytes: Int64?              // measured size of the picture
    @State private var correction: Double?        // video: how far from the estimate the preview really was
    @State private var score: Double?
    @State private var isComputing = false
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var viewMode = BeforeAfterMode.curtain
    @State private var sample: (before: VideoPlayback, after: VideoPlayback)?
    @State private var temporaryFile: URL?
    @State private var style = false               // adjustable Photographic Style, seen in the file
    @State private var cameraMaker: String?           // notes that only the camera maker can read
    @State private var isFrozen = false            // its picture was chosen among the frames of the motion
    @State private var playback = VideoPlayback()
    @State private var motion = VideoPlayback(waits: true)
    @State private var strip = StripContent()

    private var video: Bool { asset.mediaType == .video }
    private var sizes: FileSizes { library.sizes(asset) }
    private var presets: [Preset] { Compressor.presets(asset) }
    private var canTrim: Bool { Compressor.canTrim(asset, sizes) && (video || !removesMotion) && setting.keptFile == nil }
    /// Follows the handles of the strip: the picture is measured once, the rest is worked out right away.
    private var expectedBytes: Int64 {
        if let bytes { return bytes + (setting.removesMotion == true ? 0 : Int64(Double(sizes.live) * (setting.trim?.share ?? 1))) }
        return min(sizes.total, Int64(Double(Compressor.estimate(asset, setting, sizes)) * (setting.isUntouched ? 1 : correction ?? 1)))
    }
    private var isMeasured: Bool { bytes != nil || correction != nil && !setting.isUntouched }
    /// The style is only given up if it was listed under "Won't be kept".
    private var resolved: CompressionSetting {
        var r = setting
        if style && !r.isUntouched && r.keptFile == nil && !Compressor.keepsEdit(asset, r) { r.dropsStyle = true }
        return r
    }
    private var gain: Int64 { sizes.total - expectedBytes }
    /// A cut is worth it whatever it frees.
    private var isWorthIt: Bool { setting.trim != nil ? gain > 0 : gain >= sizes.total / 20 }

    var body: some View {
        VStack(spacing: 0) {
            image.frame(height: canTrim ? 340 : 380)
            VStack(alignment: .leading, spacing: 14) {
                if canTrim { TrimBar(asset: asset, playback: video ? playback : motion, content: strip, trim: $trim, showsSize: false).frame(maxWidth: .infinity) }
                optionRow
                if isCustom { detail }
                if sizes.live > 0 && setting.keptFile == nil { motionToggle }
                resultRow
                let p = Compressor.losses(asset, setting, sizes, style: style, cameraMaker: cameraMaker, isFrozen: isFrozen && setting.removesMotion == true)
                if !p.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Won't be kept", systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.medium)).foregroundStyle(.orange)
                        ForEach(p, id: \.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if video && sample == nil { Text(isCustom ? "← → choose · ↑ ↓ quality · P preview · Return to confirm" : "← → choose · P preview · Return to confirm") }
                        else { Text(isCustom ? "← → choose · ↑ ↓ quality · A before and after · Return to confirm" : "← → choose · A before and after · Return to confirm") }
                        Text("Nothing changes until you confirm in Review.")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(setting.removesMotion == true && setting.isUntouched ? "Make Still" : setting.isOnlyTrimmed ? "Trim" : "Compress") { dismiss(); onConfirm(resolved) }.keyboardShortcut(.defaultAction).disabled(!isWorthIt)
                }
            }
            .padding(20)
        }
        .frame(width: 720)
        .focusable().focused($focus).focusEffectDisabled()
        .onKeyPress(phases: .all, action: handleKey)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in livePress.stop() }
        .onChange(of: removesMotion) { motionChanged() }
        .onChange(of: trim) {
            stopSample()
            // everything is back: there would be nothing left to trim
            if trim == nil, setting.isOnlyTrimmed, let o = options.dropFirst(video ? 0 : 1).first { select(o) } else { setting = setting.with(trim: trim) }
        }
        .onAppear {
            DispatchQueue.main.async { focus = true }
            if let p = video ? presets.first : presets.dropFirst().first ?? presets.first { setting = withOptions(p.setting) }
            else { setting = withOptions(CompressionSetting(quality: 70, maxSide: 0)); isCustom = true }
        }
        .task { if !video { await prepare() } }
        // the handles don't change the picture: it isn't measured again
        .task(id: setting.with(trim: nil)) { bytes = nil; score = nil; correction = nil; if video { stopSample() } else { await measure() } }
        .onDisappear {
            stopSample(); playback.close(); motion.close()
            livePress.stop()
            if let sources { Compressor.cleanUp(sources) }
            if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
        }
    }

    // MARK: - Keyboard

    private func handleKey(_ k: KeyPress) -> KeyPress.Result {
        if sizes.live > 0 && k.isMotionKey { livePress.handle(k.phase) { if setting.keptFile == nil { removesMotion.toggle() } }; return .handled }
        guard k.phase != .up, k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let isHeld = k.phase == .repeat       // ↓ still held down from the sorting page: it must not change anything here
        switch k.key {
        case .leftArrow, .rightArrow: if !isHeld { step(k.key == .leftArrow ? -1 : 1) }
        case .upArrow, .downArrow: if isCustom { setting.quality = min(99, max(0, setting.quality + (k.key == .upArrow ? 5 : -5))) }
        default:
            if isHeld { return .ignored }
            if k.characters.lowercased() == "a" { viewMode = viewMode == .before ? .after : .before }
            else if k.characters.lowercased() == "c" { viewMode = .curtain }
            else if let g = ["r": KeptFile.raw, "j": .jpeg][k.characters.lowercased()], let o = options.first(where: { $0.setting?.keptFile == g }) { select(o) }
            else if k.key == .space, canTrim { (video ? playback : motion).togglePlay() }
            else if k.characters.lowercased() == "p", video, sample == nil, !isComputing { Task { await makeSample() } }
            else if let n = Int(k.characters), options.indices.contains(n - 1) { select(options[n - 1]) }
            else { return .ignored }
        }
        return .handled
    }

    private func step(_ n: Int) {
        let i = options.firstIndex { isActive($0) } ?? 0
        select(options[min(options.count - 1, max(0, i + n))])
    }

    // MARK: - Preview

    private var image: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let sample, let a = sample.before.player, let b = sample.after.player {
                BeforeAfterView(pair: .videos(a, b, CGSize(width: asset.pixelWidth, height: asset.pixelHeight)), mode: viewMode)
                    .onAppear { for l in [a, b] { l.seek(to: .zero); l.play() } }
            }
            else if video && canTrim { VideoView(asset: asset, playback: playback, trim: trim).padding(12) }
            else if let before { BeforeAfterView(pair: .images(before, after), mode: after == nil ? .before : viewMode) }
            else { PhotoView(asset: asset).padding(12) }
            if canTrim && !video { MotionView(asset: asset, playback: motion, isWatched: livePress.isPlaying, sound: true, trim: trim) }
            else if asset.mediaSubtypes.contains(.photoLive) { LivePhotoView(asset: asset, isPlaying: livePress.isPlaying, sound: true).opacity(livePress.isPlaying ? 1 : 0).allowsHitTesting(false) }
            if let t = downloadProgress, t < 1 { ICloudProgress(progress: t) } else if isComputing { ProgressView().padding(14).background(.regularMaterial, in: Circle()) }
        }
        .overlay(alignment: .bottom) {
            HStack {
                if after != nil || sample != nil {
                    Picker("Show", selection: $viewMode) {
                        Text("Before").tag(BeforeAfterMode.before); Text("Curtain").tag(BeforeAfterMode.curtain); Text("After").tag(BeforeAfterMode.after)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().help("Before or after (A), curtain (C). Double-click the picture to zoom in.")
                } else if video {
                    Button("Preview 3 Seconds") { Task { await makeSample() } }.disabled(isComputing).help("Compresses a short piece to compare, and to get a precise size")
                }
            }
            .padding(10)
        }
    }

    // MARK: - Settings

    /// One of the side-by-side options. Without a setting: "Custom".
    private struct Option: Identifiable { let title: String, detail: String; var bytes: Int64?; var setting: CompressionSetting?; var id: String { title } }

    private var options: [Option] {
        var l = presets.map { Option(title: $0.title, detail: $0.detail, bytes: Compressor.estimate(asset, withOptions($0.setting), sizes), setting: $0.setting) }
        if sizes.raw > 0 && sizes.jpeg > 0 && !asset.hasAdjustments {
            l.append(Option(title: String(localized: "JPEG Only"), detail: String(localized: "Untouched"), bytes: sizes.jpeg, setting: .only(.jpeg)))
            l.append(Option(title: String(localized: "RAW Only"), detail: String(localized: "Untouched"), bytes: sizes.raw, setting: .only(.raw)))
        }
        if sizes.live > 0 && sizes.raw == 0 {
            l.append(Option(title: String(localized: "Still Photo"), detail: String(localized: "Picture untouched"), bytes: Compressor.estimate(asset, .still, sizes), setting: .still))
        }
        if canTrim, let trim { l.append(Option(title: String(localized: "Trim Only"), detail: video ? String(localized: "Same quality") : String(localized: "Picture untouched"), bytes: Compressor.estimate(asset, .trimmed(trim), sizes), setting: Self.onlyTrimmed)) }
        l.append(Option(title: String(localized: "Custom"), detail: String(localized: "Your settings")))
        return l
    }

    /// The setting of the "Trim Only" option: the part itself is added by `withOptions`.
    private static let onlyTrimmed = CompressionSetting(quality: 100, maxSide: 0, untouched: true)

    /// The setting of an option, with what was chosen apart: the motion, and the part that is kept.
    private func withOptions(_ r: CompressionSetting) -> CompressionSetting { r.with(removesMotion: removesMotion).with(trim: trim) }

    private func isActive(_ o: Option) -> Bool { o.setting.map { !isCustom && matchesCurrent($0) } ?? isCustom }

    private func select(_ o: Option) {
        isCustom = o.setting == nil
        if o.setting == .still { removesMotion = true }
        if let r = o.setting { setting = withOptions(r) } else if setting.isUntouched { setting = withOptions(CompressionSetting(quality: 70, maxSide: 0)) }
        focus = true
    }

    /// The motion is back: a "still" photo would have nothing left to lighten, so go back to the recommended setting.
    private func motionChanged() {
        // removed: nothing left to trim, and a photo that was only trimmed becomes a still one
        if !removesMotion, setting.untouched == true, let o = options.dropFirst().first { select(o) } else { setting = withOptions(setting) }
    }

    private var motionToggle: some View {
        HStack(spacing: 10) {
            Toggle("Remove the Live Photo motion (\(Format.size(sizes.live)))", isOn: $removesMotion).toggleStyle(.checkbox)
            Spacer()
            Text("L to remove it or put it back · hold L to watch, with sound").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var optionRow: some View {
        HStack(spacing: 10) { ForEach(options) { o in optionButton(o.title, o.detail, o.bytes, isActive(o)) { select(o) } } }
    }

    private func matchesCurrent(_ r: CompressionSetting) -> Bool { setting.quality == r.quality && setting.maxSide == r.maxSide && setting.keptFile == r.keptFile && setting.untouched == r.untouched }

    private func optionButton(_ t: String, _ d: String, _ o: Int64?, _ isActive: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(t).fontWeight(.medium)
                Text(d).font(.caption).foregroundStyle(.secondary)
                Text(o.map { Format.size($0) } ?? " ").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity).padding(.vertical, 9).padding(.horizontal, 4)
            .background(isActive ? Color.accentColor.opacity(0.14) : .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isActive ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var detail: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("Quality")
                HStack {
                    Slider(value: Binding(get: { Double(setting.quality) }, set: { setting.quality = Int($0.rounded()) }), in: 0...99).accessibilityLabel("Quality")
                    Text("\(setting.quality)").monospacedDigit().frame(width: 28, alignment: .trailing)
                }
            }
            GridRow {
                Text("Size")
                Picker("Size", selection: $setting.maxSide) {
                    Text("Original").tag(0)
                    if video { if max(asset.pixelWidth, asset.pixelHeight) > 1920 { Text(verbatim: "1080p").tag(1920) }; Text(verbatim: "720p").tag(1280) }
                    else { Text("12 megapixels").tag(4032); Text("5 megapixels").tag(2560) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }

    private var resultRow: some View {
        HStack(spacing: 8) {
            Text(Format.size(sizes.total)).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("becomes")
            Text((isMeasured ? "" : "≈ ") + Format.size(expectedBytes)).fontWeight(.semibold)
            if sizes.total > 0 && gain > 0 { Text("−\(Int((Double(gain) / Double(sizes.total) * 100).rounded())) %").foregroundStyle(.green) }
            Spacer()
            if let errorText { Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2) }
            else if !isWorthIt { Text("Already small: nothing to gain").foregroundStyle(.secondary) }
            else if video && setting.isOnlyTrimmed { Text("Same quality") }
            else if setting.keptFile != nil || setting.isUntouched { Text("Picture unchanged") }
            else if video { Text(sample == nil ? "Preview to compare" : "Compare before and after").foregroundStyle(.secondary) }
            else if let score {
                let n = Compressor.grade(score)
                Label(n.text, systemImage: ["checkmark.seal.fill", "checkmark.circle", "exclamationmark.triangle"][n.level]).foregroundStyle([Color.green, .primary, .orange][n.level])
            }
        }
        .monospacedDigit().font(.title3)
    }

    // MARK: - Measures

    private func prepare() async {
        if let d = asset as? DemoAsset { before = d.image(2400); await measure(); return }
        do {
            let s = try await Compressor.download(asset) { p in DispatchQueue.main.async { downloadProgress = p } }
            downloadProgress = nil
            if Task.isCancelled { return Compressor.cleanUp(s) }
            sources = s
            isFrozen = (try? await Compressor.drawsFromMotion(asset)) ?? false
            (before, style, cameraMaker) = await Task.detached(priority: .userInitiated) {
                (Compressor.thumbnail(s.mainFile), Compressor.extras(s.mainFile).contains("style"), Compressor.makerNotes(s.mainFile))
            }.value
            await measure()
        } catch {
            downloadProgress = nil
            errorText = error.localizedDescription
        }
    }

    private func measure() async {
        guard !setting.isUntouched, setting.keptFile == nil, let before else { return }
        try? await Task.sleep(for: .milliseconds(300))      // wait until the slider stops
        if Task.isCancelled { return }
        let r = setting, s = sources
        isComputing = true
        defer { if !Task.isCancelled { isComputing = false } }
        let f = Compressor.folder.appendingPathComponent("preview-\(UUID().uuidString).heic")
        do {
            let (o, im, n) = try await Task.detached(priority: .userInitiated) { () throws -> (Int64, CGImage?, Double?) in
                var src = s?.mainFile, t = s?.bytes ?? 0
                if src == nil {                                  // demo: the drawn picture
                    let u = f.deletingPathExtension().appendingPathExtension("src.heic")
                    guard let d = CGImageDestinationCreateWithURL(u as CFURL, "public.heic" as CFString, 1, nil) else { return (0, nil, nil) }
                    CGImageDestinationAddImage(d, before, [kCGImageDestinationLossyCompressionQuality: 0.97] as CFDictionary)
                    CGImageDestinationFinalize(d)
                    src = u; t = CompressionJob.bytes(u)
                }
                let o = try Compressor.encodePhoto(src!, q: r.quality, maxSide: r.maxSide, bytes: t, output: f)
                let im = Compressor.thumbnail(f)
                if s == nil { try? FileManager.default.removeItem(at: src!) }
                return (o, im, im.map { Compressor.similarity(before, $0) })
            }.value
            if Task.isCancelled { try? FileManager.default.removeItem(at: f); return }
            if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
            temporaryFile = f
            bytes = s == nil || Compressor.keepsEdit(asset, r) ? nil : o        // edit kept: two pictures, the size remains an estimate
            after = im
            score = n
            errorText = nil
        } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }

    private func stopSample() { sample?.before.stop(); sample?.after.stop(); sample = nil }

    /// Three seconds from the middle of the video: the size becomes accurate, and before and after can be compared.
    private func makeSample() async {
        isComputing = true
        defer { isComputing = false }
        do {
            let s: Compressor.Sources
            if let sources { s = sources } else {
                s = try await Compressor.download(asset) { p in DispatchQueue.main.async { downloadProgress = p } }
                downloadProgress = nil
                sources = s
            }
            var i = try await Compressor.videoInfo(s.mainFile)
            let r = setting, a = r.trim?.start ?? 0, b = min(i.duration, r.trim?.end ?? i.duration), L = min(3, b - a)
            let range = CMTimeRange(start: CMTime(seconds: max(0, (a + b) / 2 - L / 2), preferredTimescale: 600), duration: CMTime(seconds: L, preferredTimescale: 600))
            let f = Compressor.folder.appendingPathComponent("preview-\(UUID().uuidString).mov")
            try await Compressor.encodeVideo(s.mainFile, q: r.quality, maxSide: r.maxSide, output: f, excerpt: range, onProgress: { _ in })
            guard r == setting else { try? FileManager.default.removeItem(at: f); return }
            let real = Double(CompressionJob.bytes(f)) / L, targetRate = Compressor.bitrate(i, r.quality, r.maxSide) * 125
            // the same correction applies to the rest, however long the part that is kept
            let sound = i.sound ? 160 * 125.0 : 0
            i.duration = b - a
            correction = (targetRate * 1.03 * min(3, max(0.3, real / targetRate)) + sound) * i.duration / Double(max(1, Compressor.estimate(asset, r, sizes)))
            if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
            temporaryFile = f
            let before = VideoPlayback(), after = VideoPlayback()
            let item = AVPlayerItem(asset: await AVMutableComposition.segment(s.mainFile, range) ?? AVURLAsset(url: s.mainFile))
            before.play(item, duration: L); after.play(AVPlayerItem(url: f), duration: L)
            sample = (before, after)
        } catch {
            downloadProgress = nil
            errorText = error.localizedDescription
        }
    }
}

extension AVMutableComposition {
    static func segment(_ u: URL, _ range: CMTimeRange) async -> AVMutableComposition? {
        let c = AVMutableComposition(), a = AVURLAsset(url: u)
        guard let o = try? await a.loadTracks(withMediaType: .video).first, let t = c.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? t.insertTimeRange(range, of: o, at: .zero)) != nil else { return nil }
        t.preferredTransform = (try? await o.load(.preferredTransform)) ?? .identity
        return c
    }
}
