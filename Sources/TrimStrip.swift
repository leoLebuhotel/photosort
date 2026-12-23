// The strip of frames with two handles: the part of a video that is kept. It plays in a loop,
// and what it weighs is shown while a handle moves. Nothing is written before the choice that follows, then the usual confirmation.
import AVFoundation
import Photos
import SwiftUI

/// What a strip knows about its video: a few pictures, its frames, and when the photo was taken for the motion of a Live Photo.
@MainActor
@Observable
final class StripContent {
    static let count = 12
    private(set) var pictures: [Int: CGImage] = [:]
    private(set) var table: FrameTable?
    private(set) var stillTime: Double?
    @ObservationIgnored private var asset: AVAsset?

    func load(_ a: AVAsset?, duration: Double) async {
        guard a !== asset else { return }
        asset = a; pictures = [:]; table = nil; stillTime = nil
        guard let a else { return }
        // a slo-mo is made of several pieces: it is never trimmed
        guard a is AVURLAsset else { return }
        async let t = FrameTable.read(a)
        async let s = Trim.stillTime(a)
        let (newTable, newStill) = await (t, s)
        guard asset === a else { return }
        table = newTable; stillTime = newStill
        let g = AVAssetImageGenerator(asset: a), n = Self.count
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 160, height: 160)
        let times = (0..<n).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(n), preferredTimescale: 600) }
        for await r in g.images(for: times) {
            guard asset === a, !Task.isCancelled else { return }
            if let im = try? r.image, let k = times.firstIndex(of: r.requestedTime) { pictures[k] = im }
        }
    }

    /// The selection between these two moments; nil when it is the whole video.
    func trim(from a: Double, to b: Double, of duration: Double) -> Trim? {
        if a <= 0.001 && b >= duration - 0.001 { return nil }
        guard let table else { return Trim(start: a, end: b, share: min(1, (b - a) / max(0.001, duration))) }
        let t = table.trim(from: a, to: b)
        return t.share >= 0.9999 ? nil : t
    }

    /// Where a handle really goes: within reach, on the moment of the photo's side it belongs to, and on a place where nothing
    /// has to be encoded again if there is one this close.
    func place(_ t: Double, isStart: Bool, other: Double, duration: Double, reach: Double) -> Double {
        let gap = min(0.2, duration / 4)
        var low = isStart ? 0 : other + gap, high = isStart ? other - gap : duration
        if let stillTime { if isStart { high = min(high, stillTime) } else { low = max(low, min(duration, stillTime + 0.05)) } }
        if t <= low + (isStart ? reach : 0) { return low }
        if t >= high - (isStart ? 0 : reach) { return high }
        let s = table?.snapped(t, isStart: isStart, within: reach) ?? t
        return (low...max(low, high)).contains(s) ? s : t
    }

    /// The frame at this place, as a new key photo. nil on the one the camera chose: its own picture is better.
    func keyTime(at t: Double, of duration: Double, reach: Double) -> Double? {
        let t = min(max(0, t), max(0, duration - 0.02)), x = table?.frameTime(at: t) ?? t
        guard let stillTime else { return x }
        return abs(t - stillTime) <= reach || x == table?.frameTime(at: stillTime) ? nil : x
    }
}

/// The pictures of a strip. Until its frames are there, the photo or the poster frame takes their place.
struct StripPictures: View {
    let asset: PHAsset
    let content: StripContent

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<StripContent.count, id: \.self) { k in
                Color.black.overlay {
                    if let im = content.pictures[k] { Image(decorative: im, scale: 1).resizable().aspectRatio(contentMode: .fill) }
                    else { PhotoView(asset: asset, fills: true, allowsNetwork: false).accessibilityHidden(true) }
                }
                .clipped()
            }
        }
    }
}

struct TrimStrip: View {
    let asset: PHAsset
    let playback: VideoPlayback
    let content: StripContent
    @Binding var trim: Trim?
    var height: CGFloat = 36
    @State private var grabbed: (part: Part, offset: CGFloat)?
    private enum Part { case start, end, position }
    private let grip: CGFloat = 11

    private var duration: Double { max(0.1, playback.duration) }
    private var isReady: Bool { playback.player != nil }

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width - 2 * grip), a = trim?.start ?? 0, b = trim?.end ?? duration
            let x = { (t: Double) in grip + w * CGFloat(min(1, max(0, t / duration))) }
            ZStack(alignment: .topLeading) {
                StripPictures(asset: asset, content: content).frame(width: w, height: height).clipShape(RoundedRectangle(cornerRadius: 4)).offset(x: grip)
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, x(a) - grip), height: height).offset(x: grip)
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, grip + w - x(b)), height: height).offset(x: x(b))
                if let s = content.stillTime {
                    Circle().fill(.white).frame(width: 5, height: 5).shadow(color: .black, radius: 1.5).position(x: x(s), y: 5).help("The moment of the photo: it always stays")
                }
                // the frame around what is kept
                let color: Color = trim == nil ? .gray : .yellow
                Rectangle().strokeBorder(color, lineWidth: 2.5).frame(width: max(0, x(b) - x(a)) + 4, height: height).offset(x: x(a) - 2)
                handle("chevron.compact.left", color, isStart: true).offset(x: x(a) - grip)
                handle("chevron.compact.right", color, isStart: false).offset(x: x(b))
                if isReady { Capsule().fill(.white).frame(width: 2.5, height: height + 4).shadow(color: .black.opacity(0.6), radius: 1).offset(x: x(playback.elapsed) - 1.25, y: -2) }
            }
            .frame(width: g.size.width, height: height, alignment: .topLeading)       // both handles included
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { move($0, x, w) }.onEnded { _ in release() })
        }
        .frame(height: height)
        .allowsHitTesting(isReady).opacity(isReady ? 1 : 0.6)
        .help("Drag the two ends to keep only a part")
    }

    private func handle(_ icon: String, _ color: Color, isStart: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: isStart ? 5 : 0, bottomLeadingRadius: isStart ? 5 : 0, bottomTrailingRadius: isStart ? 0 : 5, topTrailingRadius: isStart ? 0 : 5)
            .fill(color).frame(width: grip, height: height)
            .overlay { Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(.black.opacity(0.75)) }
            .accessibilityElement().accessibilityLabel(isStart ? "Start" : "End").accessibilityValue(Format.seconds(isStart ? trim?.start ?? 0 : trim?.end ?? duration, of: duration))
            .accessibilityAdjustableAction { d in
                let step = (d == .increment ? 1 : -1) * max(1.0 / 30, duration / 100)
                set((isStart ? trim?.start ?? 0 : trim?.end ?? duration) + step, isStart: isStart, reach: 0)
                playback.endScrub()
            }
    }

    private func move(_ v: DragGesture.Value, _ x: (Double) -> CGFloat, _ w: CGFloat) {
        let a = x(trim?.start ?? 0), b = x(trim?.end ?? duration), p = v.startLocation.x
        let g = grabbed ?? {
            // a handle can be grabbed from a little further than its edge; the nearest one wins
            let da = abs(p - (a - grip / 2)), db = abs(p - (b + grip / 2)), near = grip / 2 + 7
            return min(da, db) > near ? (.position, 0) : da <= db ? (.start, p - a) : (.end, p - b)
        }()
        grabbed = g
        let t = Double((v.location.x - g.offset - grip) / w) * duration
        switch g.part {
        case .position: playback.scrub(min(trim?.end ?? duration, max(trim?.start ?? 0, t)))
        case .start, .end: set(t, isStart: g.part == .start, reach: Double(6 / w) * duration)
        }
    }

    private func set(_ t: Double, isStart: Bool, reach: Double) {
        let other = isStart ? trim?.end ?? duration : trim?.start ?? 0
        let p = content.place(t, isStart: isStart, other: other, duration: duration, reach: reach)
        trim = content.trim(from: isStart ? p : other, to: isStart ? other : p, of: duration)
        // the picture that will be the first, or the last
        playback.scrub(isStart ? trim?.start ?? 0 : max(0, (trim?.end ?? duration) - 0.02))
    }

    private func release() {
        let part = grabbed?.part
        grabbed = nil
        playback.endScrub(fromStart: part != .position)
    }
}

/// Play, the strip, what is kept and what it weighs, sound: in place of the usual controls when the video can be trimmed.
struct TrimBar: View {
    let asset: PHAsset
    @Bindable var playback: VideoPlayback
    let content: StripContent
    @Binding var trim: Trim?
    var showsSize = true
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 10) {
            Button { playback.togglePlay() } label: { Image(systemName: playback.isPaused ? "play.fill" : "pause.fill").frame(width: 16) }
                .help("Play or pause (Space)").accessibilityLabel(playback.isPaused ? "Play" : "Pause")
            TrimStrip(asset: asset, playback: playback, content: content, trim: $trim).frame(minWidth: 180, maxWidth: 560)
            VStack(alignment: .leading, spacing: 1) {
                if let trim {
                    let d = playback.duration
                    Text("\(Format.seconds(trim.duration, of: d)) of \(Format.seconds(d, of: d))").fontWeight(.semibold)
                    if showsSize { Text(size(trim)).foregroundStyle(.green) } else { Text("\(Format.seconds(trim.start, of: d)) – \(Format.seconds(trim.end, of: d))").foregroundStyle(.secondary) }
                } else {
                    Text("\(Format.duration(playback.elapsed)) / \(Format.duration(playback.duration))")
                    Text("Drag the ends to trim").foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit()).lineLimit(1).frame(width: 138, alignment: .leading)
            Button { trim = nil } label: { Image(systemName: "arrow.counterclockwise").frame(width: 16) }
                .help("Keep everything").accessibilityLabel("Keep everything").opacity(trim == nil ? 0 : 1).disabled(trim == nil)
            Button { playback.isMuted.toggle() } label: { Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 18) }
                .help("Turn sound on or off (M)").accessibilityLabel(playback.isMuted ? "Turn sound on" : "Turn sound off")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .task(id: playback.player.map(ObjectIdentifier.init)) { await content.load(playback.player?.currentItem?.asset, duration: playback.duration) }
    }

    /// The whole item before, and after the cut.
    private func size(_ t: Trim) -> String {
        let f = library.sizes(asset)
        return "\(Format.size(f.total)) → ≈ \(Format.size(Compressor.estimate(asset, .trimmed(t), f)))"
    }
}
