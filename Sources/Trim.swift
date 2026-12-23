// Trimming a video: which frames stay, whether they can be copied as they are, and what they weigh.
// A trim is final: only the frames that stay are written to the new file. The usual "passthrough" export is not used, because it keeps
// everything since the previous complete frame, hidden behind the start.
import AVFoundation

/// The part that is kept, in seconds of the file.
struct Trim: Codable, Hashable {
    var start: Double
    var end: Double
    /// Share of the file's bytes in that part, from 0 to 1.
    var share: Double
    var duration: Double { max(0, end - start) }
}

/// Every frame of a video, read from the index of the file without decoding anything.
struct FrameTable {
    struct Frame {
        let time: CMTime                // when it is shown
        let bytes: Int
        let isComplete: Bool            // can be read without the ones before it
    }
    /// In the order of the file: a frame can come after others that are shown later, but that it needs.
    let frames: [Frame]
    /// What the track shows, from the first frame to the end of the last one.
    let range: CMTimeRange
    /// The size of the file, and of all its frames.
    let fileBytes: Int, videoBytes: Int
    /// The frames that are shown, in order.
    let times: [CMTime]
    /// Where the video can start, and stop, without encoding it again.
    let cleanStarts: [Double], cleanEnds: [Double]
    private let sums: [Int]             // bytes of the frames before each one of `times`

    init?(_ frames: [Frame], range: CMTimeRange, fileBytes: Int) {
        let shown = frames.filter { $0.time >= range.start && $0.time < range.end }.sorted { $0.time < $1.time }
        guard !shown.isEmpty else { return nil }
        self.frames = frames; self.range = CMTimeRange(start: shown[0].time, end: range.end); self.fileBytes = fileBytes
        times = shown.map(\.time)
        sums = shown.reduce(into: [0]) { $0.append($0.last! + $1.bytes) }
        videoBytes = frames.reduce(0) { $0 + $1.bytes }
        cleanStarts = shown.filter(\.isComplete).map(\.time.seconds)
        // a clean end: everything written so far is shown before everything that follows
        var ends: [Double] = [range.end.seconds], next = CMTime.positiveInfinity, latest = [CMTime](repeating: .negativeInfinity, count: frames.count)
        for k in frames.indices { latest[k] = k == 0 ? frames[0].time : max(latest[k - 1], frames[k].time) }
        for k in frames.indices.reversed() {
            if next.isNumeric, latest[k] < next, next > shown[0].time, next < range.end { ends.append(next.seconds) }
            next = min(next, frames[k].time)
        }
        // the very end is only clean if no frame hidden after it is needed
        if let last = frames.lastIndex(where: { $0.time < range.end }), latest[last] >= range.end { ends.removeFirst() }
        cleanEnds = ends.sorted()
    }

    /// nil if the frames can't be listed: a video that is only on iCloud, or one made of several pieces.
    static func read(_ a: AVAsset) async -> FrameTable? {
        guard let u = (a as? AVURLAsset)?.url, u.isFileURL, let t = try? await a.loadTracks(withMediaType: .video).first,
              let (segments, r, isListed) = try? await t.load(.segments, .timeRange, .canProvideSampleCursors), isListed else { return nil }
        let l = segments.filter { !$0.isEmpty }
        guard l.count == 1, let m = l.first?.timeMapping, m.source.duration == m.target.duration else { return nil }
        let shift = m.target.start - m.source.start, bytes = Int(CompressionJob.bytes(u))
        return await Task.detached(priority: .userInitiated) {
            guard let c = t.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
            var f: [Frame] = []
            repeat { f.append(Frame(time: c.presentationTimeStamp + shift, bytes: Int(c.currentSampleStorageRange.length), isComplete: c.currentSampleSyncInfo.sampleIsFullSync.boolValue)) } while c.stepInDecodeOrder(byCount: 1) == 1
            return FrameTable(f, range: r, fileBytes: bytes)
        }.value
    }

    /// The exact cut: from the frame on screen at the start, to the end of the last one on screen before the end.
    struct Cut {
        let range: CMTimeRange
        let times: [CMTime]             // of the frames that stay
        let isClean: Bool               // they can be copied as they are
        let bitrate: Double             // of these frames, in bit/s
    }

    private static let tolerance = 0.0005
    /// A picture that stays on screen longer than that (screen recordings) is cut in the middle, not kept whole.
    private static let longFrame = 0.1

    /// The frame on screen at this moment.
    private func index(at t: Double) -> Int { max(0, (times.partitioningIndex { $0.seconds > t + Self.tolerance }) - 1) }

    /// The start of the frame on screen at this moment.
    func frameTime(at t: Double) -> Double { times[index(at: t)].seconds }

    func cut(_ t: Trim) -> Cut {
        let i = index(at: t.start), j = max(i + 1, times.partitioningIndex { $0.seconds >= t.end - Self.tolerance }), next = j < times.count ? times[j] : range.end
        let start = t.start - times[i].seconds > Self.longFrame ? CMTime(seconds: t.start, preferredTimescale: 600) : times[i]
        let end = next.seconds - t.end > Self.longFrame ? max(start + CMTime(value: 1, timescale: 30), CMTime(seconds: t.end, preferredTimescale: 600)) : next
        let near = { (l: [Double], x: CMTime) in l.contains { abs($0 - x.seconds) < Self.tolerance } }
        return Cut(range: CMTimeRange(start: start, end: end), times: Array(times[i..<j]), isClean: near(cleanStarts, times[i]) && near(cleanEnds, next),
                   bitrate: Double(sums[j] - sums[i]) * 8 / max(0.001, (end - start).seconds))
    }

    /// The part between these two moments, on whole frames, with its measured weight. The sound and the rest weigh the same all along.
    func trim(from a: Double, to b: Double) -> Trim {
        let c = cut(Trim(start: a, end: b, share: 1)), i = index(at: c.range.start.seconds), frames = Double(sums[i + c.times.count] - sums[i])
        let rest = Double(max(0, fileBytes - videoBytes)) * c.range.duration.seconds / max(0.001, range.duration.seconds)
        return Trim(start: c.range.start.seconds, end: c.range.end.seconds, share: min(1, (frames + rest) / Double(max(1, fileBytes))))
    }

    /// The nearest place where nothing has to be encoded again, if it is this close.
    func snapped(_ t: Double, isStart: Bool, within d: Double) -> Double {
        let l = isStart ? cleanStarts : cleanEnds, k = l.partitioningIndex { $0 >= t }
        guard let x = [k - 1, k].filter(l.indices.contains).map({ l[$0] }).min(by: { abs($0 - t) < abs($1 - t) }), abs(x - t) <= d else { return t }
        return x
    }
}

extension RandomAccessCollection {
    /// The first index for which this is true, in a list where it stays true afterwards.
    func partitioningIndex(_ isTrue: (Element) -> Bool) -> Index {
        var a = startIndex, n = count
        while n > 0 { let h = n / 2, m = index(a, offsetBy: h); if isTrue(self[m]) { n = h } else { a = index(after: m); n -= h + 1 } }
        return a
    }
}

extension FrameTable.Cut {
    /// Only the samples of a track that belong to the part that stays: whole pictures, whole sound packets, nothing from before or after.
    /// What describes a longer moment (orientation, timecode) is cut at both ends. `shift`: from the clock of the track to that of the video.
    func pieces(_ b: CMSampleBuffer, of type: AVMediaType, shift: CMTime) -> [CMSampleBuffer] {
        let n = CMSampleBufferGetNumSamples(b), start = CMSampleBufferGetPresentationTimeStamp(b) + shift, tick = CMTime(value: 1, timescale: 2000)
        guard n > 0, start.isNumeric else { return [] }
        switch type {
        case .video:
            // each frame lasts until the next one: the last one too, even if the original doesn't say how long
            let k = max(0, times.partitioningIndex { $0 > start + tick } - 1)
            guard start >= times[0] - tick, start < range.end, k == 0 || start - times[k] <= tick, k > 0 || start <= max(times[0], range.start) + tick else { return [] }
            let shown = max(times[k], range.start), decoded = CMSampleBufferGetDecodeTimeStamp(b)
            return [Self.retimed(b, shown, (k + 1 < times.count ? times[k + 1] : range.end) - shown, decoded: decoded.isNumeric ? decoded + shift : .invalid)].compactMap { $0 }
        case .audio:
            var timing = CMSampleTimingInfo()
            CMSampleBufferGetSampleTimingInfo(b, at: 0, timingInfoOut: &timing)
            let d = timing.duration
            guard d.isNumeric, d > .zero else { return start >= range.start && start < range.end ? [b] : [] }
            // nothing is cut at the beginning: the silent packets a decoder needs to get going stay too
            let keepsStart = range.start <= tick
            let i = keepsStart || start >= range.start ? 0 : min(n, Int(((range.start - start).seconds / d.seconds - 0.001).rounded(.up)))
            let end = start + CMTimeMultiply(d, multiplier: Int32(n)), j = end <= range.end + tick ? n : max(i, min(n, Int(((range.end - start).seconds / d.seconds + 0.001).rounded(.down))))
            guard j > i else { return [] }
            if i == 0 && j == n && (keepsStart || shift == .zero) { return [b] }
            var o: CMSampleBuffer?
            guard CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: b, sampleRange: CFRange(location: i, length: j - i), sampleBufferOut: &o) == noErr, let o else { return [] }
            if keepsStart {
                if let a = CMGetAttachment(b, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart, attachmentModeOut: nil) { CMSetAttachment(o, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart, value: a, attachmentMode: kCMAttachmentMode_ShouldPropagate) }
                return [o]
            }
            return [Self.retimed(o, start + CMTimeMultiply(d, multiplier: Int32(i)), d)].compactMap { $0 }
        default:
            // for these, what counts is the time on screen: their own clock starts at zero
            let from = CMSampleBufferGetOutputPresentationTimeStamp(b), length = CMSampleBufferGetDuration(b), end = from + (length.isNumeric ? length : tick)
            guard from.isNumeric, end > range.start, from < range.end, n == 1 || (from >= range.start && end <= range.end) else { return [] }
            if from >= range.start && end <= range.end { return [b] }
            guard let o = Self.retimed(b, max(from, range.start), min(end, range.end) - max(from, range.start)) else { return [] }
            return [type == .timecode && from < range.start ? Self.later(o, by: range.start - from) ?? o : o]
        }
    }

    private static func retimed(_ b: CMSampleBuffer, _ start: CMTime, _ duration: CMTime, decoded: CMTime = .invalid) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: start, decodeTimeStamp: decoded), o: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: b, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &o) == noErr, let o else { return nil }
        for k in [kCMSampleBufferAttachmentKey_TrimDurationAtStart, kCMSampleBufferAttachmentKey_TrimDurationAtEnd] { CMRemoveAttachment(o, key: k) }
        CMSampleBufferSetOutputPresentationTimeStamp(o, newValue: start)
        return o
    }

    /// A timecode says the number of the first frame: it moves with the start.
    private static func later(_ b: CMSampleBuffer, by t: CMTime) -> CMSampleBuffer? {
        guard let f = CMSampleBufferGetFormatDescription(b), let data = CMSampleBufferGetDataBuffer(b), CMBlockBufferGetDataLength(data) == 4 else { return nil }
        let frame = CMTimeCodeFormatDescriptionGetFrameDuration(f)
        guard frame.isNumeric, frame > .zero else { return nil }
        var v: UInt32 = 0
        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: 4, destination: &v)
        v = UInt32(bitPattern: Int32(bitPattern: UInt32(bigEndian: v)) &+ Int32((t.seconds / frame.seconds).rounded())).bigEndian
        var block: CMBlockBuffer?, o: CMSampleBuffer?, timing = CMSampleTimingInfo(), size = 4
        CMSampleBufferGetSampleTimingInfo(b, at: 0, timingInfoOut: &timing)
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, CMBlockBufferReplaceDataBytes(with: &v, blockBuffer: block, offsetIntoDestination: 0, dataLength: 4) == noErr else { return nil }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: f, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &o)
        return o
    }
}

extension Trim {
    /// What a file still holds although it isn't shown, in seconds: the frames or the sound left behind the start or after the end.
    /// Every sample of the file is listed, not only those that play.
    static func hidden(_ a: AVAsset) async throws -> (video: Double, sound: Double) {
        var video = 0.0, sound = 0.0
        for t in try await a.load(.tracks) where t.mediaType == .video || t.mediaType == .audio {
            let shown = try await t.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping.source)
            guard try await t.load(.canProvideSampleCursors), let c = t.makeSampleCursorAtFirstSampleInDecodeOrder() else { throw CompressionError.message(String(localized: "The result can't be read.")) }
            var h = 0.0
            repeat {
                let s = c.presentationTimeStamp.seconds, e = s + c.currentSampleDuration.seconds
                h += max(0, e - s - shown.reduce(0) { $0 + max(0, min(e, $1.end.seconds) - max(s, $1.start.seconds)) })
            } while c.stepInDecodeOrder(byCount: 1) == 1
            if t.mediaType == .video { video = max(video, h) } else { sound = max(sound, h) }
        }
        return (video, sound)
    }

    /// When the picture of a Live Photo was taken, in seconds of its video. nil if the video doesn't say.
    static func stillTime(_ a: AVAsset) async -> Double? {
        for t in (try? await a.loadTracks(withMediaType: .metadata)) ?? [] {
            guard let f = try? await t.load(.formatDescriptions).first, let ids = CMMetadataFormatDescriptionGetIdentifiers(f) as? [String],
                  ids.contains(where: { $0.hasSuffix("com.apple.quicktime.still-image-time") }), let s = try? await t.load(.segments).first(where: { !$0.isEmpty }) else { continue }
            return s.timeMapping.target.start.seconds
        }
        return nil
    }
}
