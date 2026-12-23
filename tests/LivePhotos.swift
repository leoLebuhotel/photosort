// Test files made from scratch: videos and Live Photos where each frame shows its own number and its own pattern,
// so that a measurement says which frame is on screen, not only the eye.
import AVFoundation
import CoreText
import ImageIO
import VideoToolbox

enum TestMedia {
    /// Frame number `n`: a big number on a pattern of its own.
    static func frame(_ n: Int, _ w: Int = 1440, _ h: Int = 1080) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        draw(n, c, w, h)
        return c.makeImage()!
    }

    static func draw(_ n: Int, _ c: CGContext, _ w: Int, _ h: Int) {
        var g = SeededGenerator(UInt64(n) &* 6_364_136 &+ 77)
        let L = Double(w), H = Double(h)
        c.setFillColor(CGColor(srgbRed: 0.25 + 0.5 * Double(n % 7) / 7, green: 0.35, blue: 0.75 - 0.5 * Double(n % 5) / 5, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for _ in 0..<70 {
            c.setFillColor(CGColor(srgbRed: .random(in: 0.1...0.9, using: &g), green: .random(in: 0.1...0.9, using: &g), blue: .random(in: 0.1...0.9, using: &g), alpha: 1))
            c.fill(CGRect(x: .random(in: 0...0.92, using: &g) * L, y: .random(in: 0...0.9, using: &g) * H, width: .random(in: 0.03...0.12, using: &g) * L, height: .random(in: 0.03...0.12, using: &g) * H))
        }
        let text = NSAttributedString(string: "\(n)", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, H * 0.5, nil), .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)])
        c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: L * 0.25, y: H * 0.25, width: L * 0.5, height: H * 0.5))
        c.textPosition = CGPoint(x: L * (n > 9 ? 0.3 : 0.4), y: H * 0.33)
        CTLineDraw(CTLineCreateWithAttributedString(text), c)
    }

    static func item(_ id: AVMetadataIdentifier, _ v: NSObject & NSCopying, _ type: CFString) -> AVMetadataItem {
        let m = AVMutableMetadataItem(); m.identifier = id; m.value = v; m.dataType = type as String; return m
    }

    static let stillTimeID = AVMetadataItem.identifier(forKey: "com.apple.quicktime.still-image-time", keySpace: .quickTimeMetadata)!
    static let lensID = AVMetadataItem.identifier(forKey: "com.apple.quicktime.camera.lens_model", keySpace: .quickTimeMetadata)!

    /// The picture of a Live Photo, or a plain one: 4032 × 3024, with a date, a place and a camera.
    static func still(_ f: URL, _ n: Int, id: String? = nil) { still(f, image: frame(n, 4032, 3024), id: id) }

    static func still(_ f: URL, image: CGImage, id: String? = nil) {
        let d = CGImageDestinationCreateWithURL(f as CFURL, "public.heic" as CFString, 1, nil)!
        var p: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95,
                                  kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:05:10 01:58:21", kCGImagePropertyExifOffsetTimeOriginal: "+02:00"],
                                  kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
                                  kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "One"]]
        if let id { p[kCGImagePropertyMakerAppleDictionary] = ["17": id] }
        CGImageDestinationAddImage(d, image, p as CFDictionary)
        CGImageDestinationFinalize(d)
    }

    /// A numbered video with sound: frame 0 shows 0, frame 1 shows 1… The sound is a tone that rises every half second.
    /// `spatial`: a second sound track, like the one of the iPhone 16: four channels, each half as loud as the one before.
    /// `pcm`: sound that isn't compressed, as in Live Photos. `hiddenFrames`: the first ones are in the file but never shown.
    /// `pause`: the frame in the middle stays that many seconds more on screen. `timecode`: the number of the first frame.
    /// `id`, `stillFrame`: the video of a Live Photo, linked to its picture, which was taken at that frame.
    static func movie(_ f: URL, frames: Int, fps: Int32 = 30, _ w: Int = 1440, _ h: Int = 1080, id: String? = nil, stillFrame: Int? = nil, sound: Bool = true, spatial: Bool = false, pcm: Bool = false,
                      hiddenFrames: Int = 0, pause: Double = 0, timecode: Int32? = nil, codec: AVVideoCodecType = .hevc, bitrate: Int = 14_000_000, keyframes: Int = 30) async throws {
        try? FileManager.default.removeItem(at: f)
        let e = try AVAssetWriter(outputURL: f, fileType: .mov)
        let x = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoMaxKeyFrameIntervalKey: keyframes]])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: x, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        e.metadata = [item(.quickTimeMetadataCreationDate, "2025-05-10T01:58:21+0200" as NSString, kCMMetadataBaseDataType_UTF8), item(.quickTimeMetadataLocationISO6709, "+48.8500+002.3500+035.000/" as NSString, kCMMetadataBaseDataType_UTF8),
                      item(.quickTimeMetadataMake, "Test" as NSString, kCMMetadataBaseDataType_UTF8), item(.quickTimeMetadataModel, "One" as NSString, kCMMetadataBaseDataType_UTF8)]
            + (id.map { [item(.quickTimeMetadataContentIdentifier, $0 as NSString, kCMMetadataBaseDataType_UTF8)] } ?? [])
        x.metadata = [item(lensID, "Test lens" as NSString, kCMMetadataBaseDataType_UTF8)]
        x.expectsMediaDataInRealTime = false
        e.add(x)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let s = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm ? [AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                                    : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000, AVEncoderBitRateKey: 160_000])
        s.expectsMediaDataInRealTime = false
        if sound { e.add(s) }
        let four = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, interleaved: false, channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_HOA_ACN_SN3D | 4)!)
        let s4 = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: 0x61706163, AVNumberOfChannelsKey: 4, AVSampleRateKey: 48000, AVEncoderBitRateKey: 384_000,
                                                                        AVChannelLayoutKey: Data(bytes: four.channelLayout!.layout, count: MemoryLayout<AudioChannelLayout>.size)])
        s4.expectsMediaDataInRealTime = false
        if spatial { s4.marksOutputTrackAsEnabled = false; e.add(s4); let g = AVAssetWriterInputGroup(inputs: [s, s4], defaultInput: s); if e.canAdd(g) { e.add(g) } }
        var still: AVAssetWriterInputMetadataAdaptor?
        if stillFrame != nil {
            var fd: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [[
                kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: stillTimeID.rawValue, kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8]] as CFArray, formatDescriptionOut: &fd)
            let y = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: fd)
            still = AVAssetWriterInputMetadataAdaptor(assetWriterInput: y)
            e.add(y)
        }
        func time(_ k: Int) -> CMTime { CMTime(value: Int64(k) * 20, timescale: fps * 20) + (k > frames / 2 ? CMTime(seconds: pause, preferredTimescale: 600) : .zero) }
        let length = Double(frames) / Double(fps) + pause
        var code: AVAssetWriterInput?, codeSample: CMSampleBuffer?
        if let timecode {
            var f: CMTimeCodeFormatDescription?, block: CMBlockBuffer?, v = timecode.bigEndian, size = 4, timing = CMSampleTimingInfo(duration: CMTime(seconds: length, preferredTimescale: 600), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            CMTimeCodeFormatDescriptionCreate(allocator: nil, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32, frameDuration: CMTime(value: 1, timescale: fps), frameQuanta: UInt32(fps), flags: kCMTimeCodeFlag_24HourMax, extensions: nil, formatDescriptionOut: &f)
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            CMBlockBufferReplaceDataBytes(with: &v, blockBuffer: block!, offsetIntoDestination: 0, dataLength: 4)
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: f, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &codeSample)
            code = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: f)
            x.addTrackAssociation(withTrackOf: code!, type: AVAssetTrack.AssociationType.timecode.rawValue)
            e.add(code!)
        }
        guard e.startWriting() else { throw e.error! }
        e.startSession(atSourceTime: time(hiddenFrames))
        if let code, let codeSample { code.append(codeSample); code.markAsFinished() }
        if let still, let stillFrame {
            still.append(AVTimedMetadataGroup(items: [item(stillTimeID, 0 as NSNumber, kCMMetadataBaseDataType_SInt8)], timeRange: CMTimeRange(start: CMTime(value: Int64(stillFrame) * 20, timescale: fps * 20), duration: CMTime(value: 1, timescale: 600))))
            still.assetWriterInput.markAsFinished()
        }
        var sent = 0, k = 0
        while k < frames || (sound && Double(sent) / 48000 < length) {
            var waits = true
            if k < frames, x.isReadyForMoreMediaData {
                waits = false
                var t: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &t)
                CVPixelBufferLockBaseAddress(t!, [])
                draw(k, CGContext(data: CVPixelBufferGetBaseAddress(t!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(t!), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!, w, h)
                CVPixelBufferUnlockBaseAddress(t!, [])
                ad.append(t!, withPresentationTime: time(k))
                k += 1
                if k == frames { x.markAsFinished() }
            }
            if sound, s.isReadyForMoreMediaData, !spatial || s4.isReadyForMoreMediaData, Double(sent) / 48000 < length {
                waits = false
                let n = min(4800, Int(length * 48000) - sent), b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(n, 1)))!
                b.frameLength = AVAudioFrameCount(max(n, 1))
                for i in 0..<max(n, 1) { let t = Double(sent + i) / 48000, v = Float(sin(2 * .pi * tone(at: t) * t) * 0.4); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
                s.append(sampleBuffer(b, at: CMTime(value: Int64(sent), timescale: 48000)))
                if spatial {
                    let q = AVAudioPCMBuffer(pcmFormat: four, frameCapacity: b.frameLength)!
                    q.frameLength = b.frameLength
                    for c in 0..<4 { for i in 0..<Int(b.frameLength) { q.floatChannelData![c][i] = b.floatChannelData![0][i] / Float(1 << c) } }
                    s4.append(sampleBuffer(q, at: CMTime(value: Int64(sent), timescale: 48000)))
                }
                sent += max(n, 1)
                if Double(sent) / 48000 >= length { s.markAsFinished(); if spatial { s4.markAsFinished() } }
            }
            if waits { try await Task.sleep(for: .milliseconds(3)) }
            if e.status == .failed { throw e.error! }
        }
        await e.finishWriting()
        if e.status != .completed { throw e.error! }
    }

    /// The tone heard at this moment, in hertz: 400, then 600, 800…
    static func tone(at t: Double) -> Double { 400 + 200 * (t * 2).rounded(.down) }

    /// The sound of a track, every tenth of a second: how loud each channel is, and the tone of the first one in hertz.
    static func listen(_ f: URL, track k: Int = 0) async throws -> [(tone: Double, levels: [Double])] {
        let a = AVURLAsset(url: f), t = try await a.loadTracks(withMediaType: .audio)[k], fd = try await t.load(.formatDescriptions).first!, r = try AVAssetReader(asset: a)
        let n = Int(CMAudioFormatDescriptionGetStreamBasicDescription(fd)!.pointee.mChannelsPerFrame)
        var size = 0, set: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: n]
        if n > 2, let l = CMAudioFormatDescriptionGetChannelLayout(fd, sizeOut: &size) { set[AVChannelLayoutKey] = Data(bytes: l, count: size) }
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: set)
        r.add(o); r.startReading()
        var x: [Float] = []
        while let b = o.copyNextSampleBuffer() {
            guard let d = CMSampleBufferGetDataBuffer(b) else { continue }
            var q = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: q.count * 4, destination: &q)
            x += q
        }
        return stride(from: 0, through: x.count / n - 4800, by: 4800).map { s in
            let turns = (s + 1..<s + 4800).filter { (x[$0 * n] >= 0) != (x[($0 - 1) * n] >= 0) }.count
            return (Double(turns) * 5, (0..<n).map { c in sqrt((s..<s + 4800).reduce(0.0) { $0 + Double(x[$1 * n + c] * x[$1 * n + c]) } / 4800) })
        }
    }

    private static func sampleBuffer(_ b: AVAudioPCMBuffer, at t: CMTime) -> CMSampleBuffer {
        var s: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: t, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: b.format.formatDescription, sampleCount: CMItemCount(b.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &s)
        CMSampleBufferSetDataBufferFromAudioBufferList(s!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: b.audioBufferList)
        return s!
    }

    /// Which numbered frame does this picture show, and how close is it (0 to 100)? The runner-up tells how sure the answer is.
    static func recognize(_ im: CGImage, among l: [Int]) -> (n: Int, score: Double, next: Double) {
        let small = resized(im, 720, 540)
        let r = l.map { ($0, Compressor.similarity(resized(frame($0), 720, 540), small)) }.sorted { $0.1 > $1.1 }
        return (r[0].0, r[0].1, r.count > 1 ? r[1].1 : 0)
    }

    /// The bytes of every frame, as they are in the file: two identical frames were copied, not encoded again.
    static func rawFrames(_ f: URL) async throws -> [Data] {
        let a = AVURLAsset(url: f), r = try AVAssetReader(asset: a), o = AVAssetReaderTrackOutput(track: try await a.loadTracks(withMediaType: .video).first!, outputSettings: nil)
        r.add(o); r.startReading()
        var l: [Data] = []
        while let b = o.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(b) > 0, let d = CMSampleBufferGetDataBuffer(b) { l.append(try d.dataBytes()) } }
        return l
    }

    /// The first frame number of the timecode track.
    static func timecode(_ f: URL) async throws -> Int32? {
        let a = AVURLAsset(url: f), r = try AVAssetReader(asset: a)
        guard let t = try await a.loadTracks(withMediaType: .timecode).first else { return nil }
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
        r.add(o); r.startReading()
        while let b = o.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(b) > 0, let d = CMSampleBufferGetDataBuffer(b) { return try d.dataBytes().withUnsafeBytes { Int32(bigEndian: $0.loadUnaligned(as: Int32.self)) } } }
        return nil
    }

    static func resized(_ im: CGImage, _ w: Int, _ h: Int) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }

    /// Every frame a video shows from start to end, by its number.
    static func numbers(_ f: URL, among l: [Int]) async throws -> [Int] {
        let a = AVURLAsset(url: f), t = try await a.loadTracks(withMediaType: .video).first!, r = try AVAssetReader(asset: a)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        r.add(o); r.startReading()
        var images: [CGImage] = []
        while let b = o.copyNextSampleBuffer() {
            guard let p = CMSampleBufferGetImageBuffer(b) else { continue }
            var im: CGImage?
            VTCreateCGImageFromCVPixelBuffer(p, options: nil, imageOut: &im)
            if let im { images.append(resized(im, 360, 270)) }
        }
        let refs = l.map { ($0, resized(frame($0), 360, 270)) }, found = UnsafeMutablePointer<Int>.allocate(capacity: images.count)
        defer { found.deallocate() }
        nonisolated(unsafe) let output = found
        DispatchQueue.concurrentPerform(iterations: images.count) { k in output[k] = refs.map { ($0.0, Compressor.similarity($0.1, images[k])) }.max { $0.1 < $1.1 }!.0 }
        return (0..<images.count).map { found[$0] }
    }
}
