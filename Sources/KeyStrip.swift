// Choosing the key photo of a Live Photo: a strip with the frames of its motion, and the chosen one shown in full, right away.
// Nothing is written before the choice that follows, then the usual confirmation.
import AVFoundation
import Photos
import SwiftUI

/// The motion of the Live Photo on screen, and the frame chosen in it. The next frame is only read once the last one is there: the picture keeps up.
@MainActor
@Observable
final class KeyPicture {
    private(set) var motion: AVURLAsset?
    private(set) var duration = 0.0
    private(set) var image: CGImage?
    private(set) var didFail = false
    private(set) var assetID = ""
    @ObservationIgnored private var reader: AVAssetImageGenerator?
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var shown: Double?
    @ObservationIgnored private var isReading = false

    /// Its motion goes to a file of our own, deleted once it is no longer needed.
    func load(_ a: PHAsset) async {
        let id = a.localIdentifier
        guard assetID != id else { return }
        close()
        assetID = id
        let f = if let d = a as? DemoAsset { try? await d.movie() } else { try? await Compressor.motionFile(a) }
        let m = f.map { AVURLAsset(url: $0) }, d = (try? await m?.load(.duration).seconds) ?? 0
        guard assetID == id, !Task.isCancelled, let m, d > 0 else {
            if let f { try? FileManager.default.removeItem(at: f) }
            if assetID == id { assetID = ""; didFail = !Task.isCancelled }
            return
        }
        (motion, duration, reader) = (m, d, Compressor.frameReader(m))
        read()
    }

    /// nil: back to the original picture.
    func show(_ t: Double?) {
        wanted = t
        if t == nil { image = nil; shown = nil } else { read() }
    }

    private func read() {
        guard !isReading, let reader, let t = wanted, t != shown else { return }
        isReading = true
        Task {
            let im = try? await Compressor.frame(reader, at: t)
            isReading = false
            if reader === self.reader, wanted != nil { shown = t; if let im { image = im } }
            read()
        }
    }

    func close() {
        if let motion { try? FileManager.default.removeItem(at: motion.url) }
        motion = nil; reader = nil; image = nil; wanted = nil; shown = nil; assetID = ""; duration = 0; didFail = false
    }
}

private struct KeyStrip: View {
    let asset: PHAsset
    let duration: Double
    let content: StripContent
    @Binding var time: Double?
    private let height: CGFloat = 36

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width), x = { (t: Double) in w * CGFloat(min(1, max(0, t / max(0.1, duration)))) }
            ZStack(alignment: .topLeading) {
                StripPictures(asset: asset, content: content).frame(width: w, height: height).clipShape(RoundedRectangle(cornerRadius: 4))
                if let s = content.stillTime { Circle().fill(.white).frame(width: 5, height: 5).shadow(color: .black, radius: 1.5).position(x: x(s), y: 5) }
                if let t = time ?? content.stillTime {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(time == nil ? .white : .yellow, lineWidth: 2.5).frame(width: 13, height: height + 6)
                        .shadow(color: .black.opacity(0.6), radius: 1).offset(x: x(t) - 6.5, y: -3)
                }
            }
            .frame(width: w, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { time = content.keyTime(at: Double($0.location.x / w) * duration, of: duration, reach: Double(3 / w) * duration) })
        }
        .frame(height: height)
        .accessibilityElement().accessibilityLabel("Key Photo").accessibilityValue(Format.seconds(time ?? content.stillTime ?? 0, of: duration))
        .accessibilityAdjustableAction { d in
            time = content.keyTime(at: (time ?? content.stillTime ?? 0) + (d == .increment ? 1 : -1) * max(1.0 / 30, duration / 60), of: duration, reach: 0)
        }
    }
}

/// Under the photo once a frame is chosen: the new picture is smaller, said before keeping it.
struct SmallerPicture: View {
    let asset: PHAsset
    let image: CGImage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text("Smaller picture: \(Format.megapixels(image.width, image.height)) instead of \(Format.megapixels(asset))").fontWeight(.semibold)
            Text("\(Format.pixels(image.width, image.height)) instead of \(Format.pixels(asset.pixelWidth, asset.pixelHeight))").foregroundStyle(.secondary)
        }
        .font(.callout).lineLimit(1).fixedSize()
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .help("A frame of the motion has fewer pixels than the photo the camera took.")
        .accessibilityElement(children: .combine)
    }
}

/// The strip, what is chosen and what it costs in pixels.
struct KeyBar: View {
    let asset: PHAsset
    let picture: KeyPicture
    let content: StripContent
    @Binding var time: Double?
    let close: () -> Void

    var body: some View {
        let isReady = picture.motion != nil && picture.assetID == asset.localIdentifier
        HStack(spacing: 10) {
            KeyStrip(asset: asset, duration: picture.duration, content: content, time: $time).frame(minWidth: 180, maxWidth: 560)
                .allowsHitTesting(isReady).opacity(isReady ? 1 : 0.6)
                .help("Click a frame, or drag along the strip. The white dot is the original key photo.")
            VStack(alignment: .leading, spacing: 1) {
                Text(time == nil ? "Original key photo" : "New key photo").fontWeight(.semibold)
                if picture.didFail { Text("Its motion couldn't be loaded").foregroundStyle(.secondary) }
                else if time != nil, let im = picture.image {
                    Label("Smaller: \(Format.megapixels(im.width, im.height)) instead of \(Format.megapixels(asset))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help("\(Format.pixels(im.width, im.height)) instead of \(Format.pixels(asset.pixelWidth, asset.pixelHeight))")
                } else { Text("Click a frame to choose it").foregroundStyle(.secondary) }
            }
            .font(.caption.monospacedDigit()).lineLimit(1).frame(width: 240, alignment: .leading)
            Button { time = nil } label: { Image(systemName: "arrow.counterclockwise").frame(width: 16) }
                .buttonStyle(.borderless).help("Back to the original key photo").accessibilityLabel("Back to the original key photo").opacity(time == nil ? 0 : 1).disabled(time == nil)
            Button("Done", action: close).help("Close the strip (Return)")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .task(id: picture.motion.map(ObjectIdentifier.init)) { await content.load(picture.motion, duration: picture.duration) }
    }
}
