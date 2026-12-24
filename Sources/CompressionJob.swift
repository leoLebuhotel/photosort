// The compression job: takes the items marked "compress", downloads them if needed and encodes them
// one by one in the background (sorting can go on), then offers to replace the originals all at once.
// Finished work is kept on disk. An item edited in the meantime, or whose setting changed, is done again:
// a version prepared before the edit never takes its place.
import AVFoundation
import Photos
import SwiftUI

/// An item that is ready to replace its original.
struct PreparedItem: Identifiable, Codable {
    let id: String              // identifier of the original
    let file: URL
    let motion: URL?
    let name: String
    let video: Bool
    let before: Int64
    let after: Int64
    let signature: String       // files of the original when the work was done
    let setting: CompressionSetting
    /// Edited photo whose edit is kept: its other files (edited picture, adjustments…). `file` is then the original.
    var editParts: [Compressor.FilePart]? = nil
    /// The edit took its picture from the motion that is removed (another key photo): that picture stays, but it can't be changed anymore.
    var isFrozen: Bool? = nil
    /// Were the camera maker's notes checked? Not by version 3.3 and earlier.
    var notesChecked: Bool? = nil
    /// What the new item must hold in Photos: kind of file (PHAssetResourceType) and size.
    var partSizes: [Int: Int64] {
        var l = [(video ? PHAssetResourceType.video : .photo).rawValue: CompressionJob.bytes(file)]
        if let motion { l[PHAssetResourceType.pairedVideo.rawValue] = CompressionJob.bytes(motion) }
        for p in editParts ?? [] { l[p.kind] = CompressionJob.bytes(p.file) }
        return l
    }
    /// Another key photo: its real size, smaller than the original.
    var newSize: String? { setting.keyTime == nil ? nil : Compressor.dimensions(file).map { Format.pixels($0.0, $0.1) } }
    var files: [URL] { [file] + (motion.map { [$0] } ?? []) + (editParts ?? []).map(\.file) }
}

struct Replacement { var saved: Int64 = 0; var count = 0; var problems: [String] = [] }

@MainActor
@Observable
final class CompressionJob {
    enum Status: Equatable { case idle, running, replacing }

    private(set) var status: Status = .idle
    private(set) var position = 0
    private(set) var total = 0
    private(set) var progress: Double = 0         // 0…1 for the whole batch
    private(set) var currentName: String?
    private(set) var remaining: TimeInterval?
    private(set) var readyItems: [PreparedItem] = []
    private(set) var failures: [(name: String, message: String)] = []
    @ObservationIgnored private var stopFlag = LockedFlag()
    @ObservationIgnored private var database: Database?

    /// Call it when the library has been read or has changed: forgets what is no longer valid.
    func discardStale(_ library: Library) {
        if database == nil {
            database = library.database
            readyItems = (Storage.fromJSON([PreparedItem].self, library.database.meta("readyItems")) ?? []).filter { $0.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } }
            // prepared by an earlier version, maybe without the camera maker's notes: to do again, before anything is replaced
            readyItems.removeAll(where: Self.lacksNotes)
            save()
            cleanUp()
        }
        guard status != .replacing else { return }
        let before = readyItems.count
        readyItems.removeAll { p in
            let ok = Self.isStillValid(p, present: library.asset(p.id) != nil, decision: library.decisions[p.id], signature: library.sizesByID[p.id]?.signature)
            if !ok { discard(p) }
            return !ok
        }
        if readyItems.count != before { save() }
    }

    nonisolated static func isStillValid(_ p: PreparedItem, present: Bool, decision: Decision?, signature: String?) -> Bool {
        present && decision?.choice == .compress && decision?.setting ?? CompressionSetting(quality: 60, maxSide: 0) == p.setting && (signature == nil || signature == p.signature)
    }

    nonisolated static func lacksNotes(_ p: PreparedItem) -> Bool {
        guard !p.video, p.notesChecked != true, !p.setting.isUntouched else { return false }
        return p.setting.keptFile == nil && p.files.contains { $0.pathExtension.lowercased() == "heic" && Compressor.mayLackCameraNotes($0) }
    }

    /// Files left behind by a crash.
    private func cleanUp() {
        let inUse = Set(readyItems.flatMap { $0.files.map(\.lastPathComponent) })
        for f in (try? FileManager.default.contentsOfDirectory(at: Compressor.folder, includingPropertiesForKeys: nil)) ?? [] where !inUse.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func discard(_ p: PreparedItem) {
        for f in p.files { try? FileManager.default.removeItem(at: f) }
    }

    var readyGain: Int64 { readyItems.reduce(0) { $0 + $1.before - $1.after } }
    func preparedItem(_ id: String) -> PreparedItem? { readyItems.first { $0.id == id } }

    func start(_ library: Library) {
        guard status == .idle else { return }
        let ids = library.toCompress.map(\.localIdentifier).filter { preparedItem($0) == nil }
        guard !ids.isEmpty else { return }
        status = .running
        failures = []
        total = ids.count
        position = 0
        progress = 0
        remaining = nil
        stopFlag = LockedFlag()
        let flag = stopFlag
        // the Mac doesn't go to sleep during the work
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Compressing photos and videos")
        Task {
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let weights = ids.map { id in library.asset(id).map { Double(max(1, library.size($0))) } ?? 1 }
            let sum = max(1, weights.reduce(0, +))
            var done = 0.0
            let start = Date()
            for (k, id) in ids.enumerated() {
                if flag.isActive { break }
                position = k + 1
                let p = weights[k]
                defer { done += p; progress = min(1, done / sum) }
                guard let a = library.asset(id), let d = library.decisions[id], d.choice == .compress else { continue }
                let r = d.setting ?? CompressionSetting(quality: 60, maxSide: 0), doneBefore = done
                let name = await Task.detached { Compressor.name(a) }.value
                currentName = name
                let onProgress: @Sendable (Double) -> Void = { x in
                    Task { @MainActor in
                        self.progress = max(self.progress, min(1, (doneBefore + p * x) / sum))
                        let duration = Date().timeIntervalSince(start)
                        if self.progress > 0.02, duration > 5 { self.remaining = duration / self.progress * (1 - self.progress) }
                    }
                }
                do {
                    if library.isProtected(id) { throw CompressionError.message(String(localized: "Protected: never compressed.")) }
                    let preparedItem = try await Self.prepare(a, r, name: name, onProgress: onProgress, isStopped: { flag.isActive })
                    // the choice or the photo may have changed in the meantime
                    if Self.isStillValid(preparedItem, present: library.asset(id) != nil, decision: library.decisions[id], signature: library.sizesByID[id]?.signature) {
                        readyItems.append(preparedItem)
                        save()
                    } else { discard(preparedItem) }
                } catch is CancellationError {
                    break
                } catch {
                    failures.append((name, error.localizedDescription))
                }
            }
            currentName = nil
            remaining = nil
            status = .idle
        }
    }

    func stop() { stopFlag.isActive = true }

    nonisolated static func bytes(_ f: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: f.path)[.size]) as? Int64) ?? 0 }

    nonisolated static func availableSpace() -> Int64 {
        (try? Storage.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// Downloads, encodes and checks an item; doesn't touch Photos yet.
    nonisolated static func prepare(_ a: PHAsset, _ r: CompressionSetting, name: String,
                                     onProgress: @escaping @Sendable (Double) -> Void, isStopped: @escaping @Sendable () -> Bool) async throws -> PreparedItem {
        let sizes = FileSizes(a), uuid = String(a.localIdentifier.prefix(36))
        if a is DemoAsset {
            for k in 1...8 { try await Task.sleep(for: .milliseconds(80)); onProgress(Double(k) / 8); if isStopped() { throw CancellationError() } }
            let f = Compressor.folder.appendingPathComponent("\(uuid).demo")
            try Data("demo".utf8).write(to: f)
            return PreparedItem(id: a.localIdentifier, file: f, motion: nil, name: name, video: a.mediaType == .video, before: sizes.total, after: Compressor.estimate(a, r, sizes), signature: sizes.signature, setting: r)
        }
        // room to download the original and write the result, with 3 GB left for the Mac
        guard availableSpace() > 3_000_000_000 + 2 * sizes.total else { throw CompressionError.message(String(localized: "Not enough free space on this Mac.")) }
        if r.trim != nil && !Compressor.canTrim(a) { throw CompressionError.message(String(localized: "This video can't be trimmed, so it was left untouched.")) }
        if r.keyTime != nil && !Compressor.canChooseKeyPhoto(a, sizes) { throw CompressionError.message(String(localized: "Its key photo can't be changed here, so it was left untouched.")) }
        if a.mediaSubtypes.contains(.videoCinematic) && !r.isUntouched { throw CompressionError.message(String(localized: "Cinematic video: its focus could no longer be changed, so it was left untouched.")) }
        var isFrozen: Bool?
        func finishedItem(_ f: URL, _ motion: URL?, _ name: String) throws -> PreparedItem {
            let after = bytes(f) + (motion.map(bytes) ?? 0)
            // a trim is worth it even if it only frees a little, and another key photo whatever it weighs
            guard after > 0, r.keyTime != nil || after < (r.trim == nil ? sizes.total - sizes.total / 20 : sizes.total) else {
                try? FileManager.default.removeItem(at: f)
                if let motion { try? FileManager.default.removeItem(at: motion) }
                throw CompressionError.message(String(localized: "Already small: it would barely shrink."))
            }
            onProgress(1)
            return PreparedItem(id: a.localIdentifier, file: f, motion: motion, name: name, video: a.mediaType == .video, before: sizes.total, after: after, signature: sizes.signature, setting: r, isFrozen: isFrozen, notesChecked: true)
        }
        // RAW + JPEG: just one of the two files, copied as is
        if let g = r.keptFile {
            let (f, keptName) = try await Compressor.extractKept(a, g) { onProgress($0 * 0.95) }
            return try finishedItem(f, nil, keptName)
        }
        // without its motion, a picture chosen among its frames would go back to the original one: it becomes the photo itself
        if r.removesMotion == true, Compressor.keepsEdit(a, r), try await Compressor.drawsFromMotion(a) { isFrozen = true }
        if isFrozen == nil, Compressor.keepsEdit(a, r) { return try await prepareEdited(a, r, sizes, name: name, onProgress: onProgress, isStopped: isStopped) }
        let s = try await Compressor.download(a) { onProgress($0 * 0.3) }
        defer { Compressor.cleanUp(s) }
        if isStopped() { throw CancellationError() }
        let baseName = (name as NSString).deletingPathExtension, ext = s.mainFile.pathExtension
        if let t = r.keyTime {
            let (f, motion) = try await newKeyPhoto(s, at: t, keepsMotion: r.removesMotion != true, uuid, date: a.creationDate)
            return try finishedItem(f, motion, baseName + ".HEIC")
        }
        if a.mediaType == .video, r.trim != nil || !r.isUntouched {
            let f = Compressor.folder.appendingPathComponent("\(uuid).mov"), report: @Sendable (Double) -> Void = { onProgress(0.3 + 0.7 * $0) }
            do {
                if let t = r.trim, r.isUntouched { try await Compressor.trimVideo(s.mainFile, t, output: f, date: a.creationDate, onProgress: report, isStopped: isStopped) }
                else { try await Compressor.encodeVideo(s.mainFile, q: r.quality, maxSide: r.maxSide, output: f, trim: r.trim, date: a.creationDate, onProgress: report, isStopped: isStopped) }
            } catch { try? FileManager.default.removeItem(at: f); throw error }
            return try finishedItem(f, nil, baseName + ".MOV")
        }
        // picture or video unchanged: only what surrounds it goes away (motion, hidden original)
        if r.isUntouched {
            let f = Compressor.folder.appendingPathComponent("\(uuid).\(ext)")
            try? FileManager.default.removeItem(at: f)
            try FileManager.default.copyItem(at: s.mainFile, to: f)
            do {
                if let c = s.camera {
                    try Compressor.restoreCameraNotes(f, from: c, onlyNotes: true)
                    guard Compressor.keepsCameraNotes(f, c) else { throw Compressor.notesError }
                }
                if a.mediaType == .image { try Compressor.makeDistinct(f) }
                let motion = r.removesMotion == true ? nil : try await copyMotion(s, uuid, with: f)
                return try finishedItem(f, motion, baseName + "." + ext.uppercased())
            } catch { try? FileManager.default.removeItem(at: f); throw error }
        }
        let f = Compressor.folder.appendingPathComponent("\(uuid).heic")
        do {
            _ = try await Task.detached(priority: .utility) {
                try Compressor.encodePhoto(s.mainFile, q: r.quality, maxSide: r.maxSide, bytes: s.bytes, output: f, exif: Compressor.missingExif(s.mainFile, date: a.creationDate, isScreenshot: a.mediaSubtypes.contains(.photoScreenshot)), camera: s.camera)
            }.value
            try Compressor.verify(photo: f, original: s.mainFile, camera: s.camera, maxSide: r.maxSide, accepted: r.dropsStyle == true ? ["style"] : [])
            onProgress(0.9)
            let motion = r.removesMotion == true ? nil : try await copyMotion(s, uuid, with: f)
            return try finishedItem(f, motion, baseName + ".HEIC")
        } catch { try? FileManager.default.removeItem(at: f); throw error }
    }

    /// Edited photo whose edit can still be changed: the original, the edited picture and the adjustments go back together.
    nonisolated private static func prepareEdited(_ a: PHAsset, _ r: CompressionSetting, _ sizes: FileSizes, name: String,
                                                     onProgress: @escaping @Sendable (Double) -> Void, isStopped: @escaping @Sendable () -> Bool) async throws -> PreparedItem {
        let source = try await Compressor.downloadEdited(a, removesMotion: r.removesMotion == true) { onProgress($0 * 0.4) }
        defer { if let f = source.first?.file { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) } }
        var l = try await editedParts(source, r, String(a.localIdentifier.prefix(36)), isStopped: isStopped)
        let after = l.reduce(Int64(0)) { $0 + bytes($1.file) }
        guard let i = l.firstIndex(where: { $0.kind == PHAssetResourceType.photo.rawValue }), after > 0, after < sizes.total - sizes.total / 20 else {
            for p in l { try? FileManager.default.removeItem(at: p.file) }
            throw CompressionError.message(String(localized: "Already small: it would barely shrink."))
        }
        onProgress(1)
        let mainFile = l.remove(at: i)
        return PreparedItem(id: a.localIdentifier, file: mainFile.file, motion: nil, name: mainFile.name, video: false, before: sizes.total, after: after, signature: sizes.signature, setting: r, editParts: l, notesChecked: true)
    }

    /// The files of the new item, from those of the original. Without compression every picture is copied as is; only the motion is missing, if it is being removed.
    nonisolated static func editedParts(_ source: [Compressor.FilePart], _ r: CompressionSetting, _ uuid: String, isStopped: @escaping @Sendable () -> Bool = { false }) async throws -> [Compressor.FilePart] {
        let photo = PHAssetResourceType.photo.rawValue, editedPhoto = PHAssetResourceType.fullSizePhoto.rawValue
        var l: [Compressor.FilePart] = []
        do {
            for p in source {
                if isStopped() { throw CancellationError() }
                var q = p
                q.file = Compressor.folder.appendingPathComponent("\(uuid)-\(p.kind).\(p.file.pathExtension)")
                // a Photographic Style doesn't survive encoding, and the edit relies on it: that file stays untouched
                if !r.isUntouched, p.kind == photo || p.kind == editedPhoto, !Compressor.extras(p.file).contains("style") {
                    let f = Compressor.folder.appendingPathComponent("\(uuid)-\(p.kind).heic"), before = bytes(p.file)
                    try? FileManager.default.removeItem(at: f)
                    l.append(.init(kind: p.kind, file: f, name: p.name))
                    let after = try await Task.detached(priority: .utility) { try Compressor.encodePhoto(p.file, q: r.quality, maxSide: 0, bytes: before, output: f) }.value
                    try Compressor.verify(photo: f, original: p.file, maxSide: 0)
                    if after < before { l[l.count - 1].name = (p.name as NSString).deletingPathExtension + ".HEIC"; continue }
                    try FileManager.default.removeItem(at: f)
                    l.removeLast()
                }
                try? FileManager.default.removeItem(at: q.file)
                try FileManager.default.copyItem(at: p.file, to: q.file)
                l.append(q)
                if p.kind == photo { try Compressor.makeDistinct(q.file) }
            }
            return l
        } catch {
            for p in l { try? FileManager.default.removeItem(at: p.file) }
            throw error
        }
    }

    /// The motion that goes with this picture, copied as is. `stillTime`: the picture is now the frame shown at that moment.
    nonisolated static func copyMotion(_ s: Compressor.Sources, _ uuid: String, with photo: URL, stillTime: Double? = nil) async throws -> URL? {
        guard let v = s.motion else { return nil }
        guard let i = Compressor.liveIdentifier(s.mainFile), i == Compressor.liveIdentifier(photo) else {
            throw CompressionError.message(String(localized: "The Live Photo's motion couldn't be kept, so it was left untouched."))
        }
        let u = Compressor.folder.appendingPathComponent("\(uuid)-live.mov")
        try? FileManager.default.removeItem(at: u)
        try FileManager.default.copyItem(at: v, to: u)
        guard let stillTime else { return u }
        do {
            try MovieDates.setStillTime(stillTime, in: u)
            // the same video, still linked to the picture
            let a = AVURLAsset(url: v), b = AVURLAsset(url: u), (x, y) = await (FrameTable.read(a), FrameTable.read(b))
            guard let x, let y, x.times == y.times, x.fileBytes == y.fileBytes, try await Compressor.contentIdentifier(b) == i else { throw CompressionError.message(String(localized: "The Live Photo's motion couldn't be kept, so it was left untouched.")) }
        } catch { try? FileManager.default.removeItem(at: u); throw error }
        return u
    }

    /// Replaces everything that is ready in Photos. nil if cancelled.
    func replace(_ library: Library) async throws -> Replacement? {
        guard status == .idle, !readyItems.isEmpty else { return nil }
        status = .replacing
        defer { status = .idle }
        // last check, on the files as they are in Photos right now
        let nowInPhotos = readyItems.compactMap { p in library.asset(p.id).map { (p, $0) } }
        let signatures = await Task.detached { nowInPhotos.map { FileSizes($0.1).signature } }.value
        var list: [PreparedItem] = [], r = Replacement()
        for ((p, _), s) in zip(nowInPhotos, signatures) {
            if Self.isStillValid(p, present: true, decision: library.decisions[p.id], signature: s) { list.append(p) }
            else { r.problems.append(String(localized: "\(p.name): changed in Photos since, so it wasn't replaced. Compress it again.")); discard(p) }
        }
        let ids = Set(list.map(\.id))
        readyItems.removeAll { !ids.contains($0.id) }
        save()
        guard !list.isEmpty else { return r }
        guard let x = try await library.replace(list) else { return nil }
        for p in list { discard(p) }
        readyItems = []
        save()
        return Replacement(saved: x.saved, count: x.count, problems: r.problems + x.problems)
    }

    private func save() { database?.setMeta("readyItems", Storage.json(readyItems)) }
}

extension Library {
    /// Replaces the originals with their prepared version. The new photos are first created and read back in Photos; only then
    /// are the originals whose new version kept everything deleted (macOS asks to confirm). The others stay.
    func replace(_ readyItems: [PreparedItem]) async throws -> Replacement? {
        let originals = readyItems.compactMap { asset($0.id) }
        guard originals.count == readyItems.count else { throw CompressionError.message(String(localized: "Some originals are gone. Nothing was changed.")) }
        var newIDs: [String: String] = [:], r = Replacement()
        let favorites = Dictionary(originals.map { ($0.localIdentifier, isFavorite($0)) }, uniquingKeysWith: { a, _ in a })
        if Storage.demo {
            r.count = readyItems.count
            for p in readyItems { r.saved += p.before - p.after; decide(p.id, Decision(choice: .keep)) }
            return r
        }
        var albums: [String: (PHAssetCollection, [String])] = [:], albumsOf: [String: Set<String>] = [:]
        for a in originals {
            PHAssetCollection.fetchAssetCollectionsContaining(a, with: .album, options: nil).enumerateObjects { c, _, _ in
                guard c.assetCollectionSubtype != .albumCloudShared else { return }       // a shared album has its own copy
                albumsOf[a.localIdentifier, default: []].insert(c.localIdentifier)
                if c.canPerform(.addContent) { albums[c.localIdentifier, default: (c, [])].1.append(a.localIdentifier) }
            }
        }
        let text = await Task.detached { originals.map { PhotosMetadata.text($0) } }.value
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [String: PHObjectPlaceholder] = [:]
            for (k, (p, a)) in zip(readyItems, originals).enumerated() {
                let q = PHAssetCreationRequest.forAsset()
                func add(_ t: PHAssetResourceType, _ f: URL, _ name: String?) {
                    let o = PHAssetResourceCreationOptions()
                    if let name { o.originalFilename = name }
                    q.addResource(with: t, fileURL: f, options: o)
                }
                add(p.video ? .video : .photo, p.file, p.name)
                if let v = p.motion { add(.pairedVideo, v, nil) }
                for x in p.editParts ?? [] { if let t = PHAssetResourceType(rawValue: x.kind) { add(t, x.file, x.name) } }
                q.creationDate = a.creationDate
                q.location = a.location
                q.isFavorite = favorites[a.localIdentifier] ?? a.isFavorite
                if let t = text[k] { PhotosMetadata.apply(t, to: q) }
                if let ph = q.placeholderForCreatedAsset { placeholders[a.localIdentifier] = ph; newIDs[a.localIdentifier] = ph.localIdentifier }
            }
            for (_, (c, ids)) in albums { PHAssetCollectionChangeRequest(for: c)?.addAssets(ids.compactMap { placeholders[$0] } as NSArray) }
        }

        // reading back: did everything that had to follow do so, and nothing else? Photos sometimes needs a moment to save it all,
        // and a few seconds to notice that it already has the same picture: the last look comes after that
        var missingByID: [String: [String]] = [:], newAssets: [String: PHAsset] = [:], restored: Set<String> = []
        let settled = Date().addingTimeInterval(7)
        for attempt in 0..<9 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            newAssets = [:]; restored = []
            PHAsset.fetchAssets(withLocalIdentifiers: Array(newIDs.values), options: nil).enumerateObjects { a, _, _ in newAssets[a.localIdentifier] = a }
            let n = newAssets
            let readBackByID = await Task.detached { n.mapValues { (PhotosMetadata.text($0), Set(PHAssetResource.assetResources(for: $0).map(\.type.rawValue))) } }.value
            var different: Set<String> = []           // Photos shows something else than the file that was checked
            for p in readyItems {
                guard let x = newIDs[p.id].flatMap({ n[$0] }) else { continue }
                if await !Self.shows(p, x) { different.insert(p.id) } else if !Self.holdsOnly(p.partSizes, FileSizes(x).signature) { restored.insert(p.id) }
            }
            missingByID = [:]
            for (k, (p, a)) in zip(readyItems, originals).enumerated() {
                let m: [String]
                if let id = newIDs[p.id], let x = newAssets[id] {
                    m = Self.missingParts(p, a, x, favorite: favorites[a.localIdentifier] ?? a.isFavorite, albums: albumsOf[p.id] ?? [], text: text[k], readBack: readBackByID[id]?.0, files: readBackByID[id]?.1 ?? [])
                        + (different.contains(p.id) ? [p.video ? String(localized: "video") : String(localized: "picture")] : [])
                } else { m = [String(localized: "the new version")] }
                if !m.isEmpty { missingByID[p.id] = m }
            }
            if missingByID.isEmpty && restored.isEmpty && Date() >= settled { break }
        }

        // macOS asks only once: for the originals that were properly replaced, and for the incomplete new versions
        let isWrong = { (id: String) in missingByID[id] != nil || restored.contains(id) }
        let verified = zip(readyItems, originals).filter { !isWrong($0.0.id) }
        let incomplete = readyItems.filter { isWrong($0.id) }.compactMap { newIDs[$0.id].flatMap { newAssets[$0] } }
        do {
            let leaving = verified.map(\.1) + incomplete
            if !leaving.isEmpty { try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(leaving as NSArray) } }
        } catch {
            // refused: remove the copies that were just created, so that no duplicates are left behind
            let copies = Array(newAssets.values)
            do { try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(copies as NSArray) } } catch {
                await reloadNow()
                throw CompressionError.message(String(localized: "Your originals are untouched. \(Format.n(copies.count, .item)) just added to Photos are still there as duplicates: you can delete them."))
            }
            let e = error as NSError
            if e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue { return nil }
            throw error
        }

        for p in readyItems {
            if let m = missingByID[p.id] { r.problems.append(String(localized: "\(p.name): original kept, because the new version was missing: \(m.joined(separator: ", ")).")) }
            else if restored.contains(p.id) { r.problems.append(String(localized: "\(p.name): original kept, because Photos brought back what was to go.")) }
        }
        for (p, _) in verified {
            guard let nid = newIDs[p.id] else { continue }
            r.saved += p.before - p.after
            r.count += 1
            record([("INSERT INTO history(date, action, id, new_id, name, bytes_before, bytes_after, note) VALUES(?, 'compress', ?, ?, ?, ?, ?, ?)",
                    [.real(Date().timeIntervalSince1970), .text(p.id), .text(nid), .text(p.name), .int(p.before), .int(p.after), SQLValue(String?.none)])])
            transferChoice(p.id, to: nid)
        }
        await reloadNow()
        return r
    }

    /// Does the new item hold these files and no other? The motion that was removed or cut, or the RAW, must not have come back.
    /// `signature`: the files in Photos ("kind:bytes"). The adjustments aren't weighed: Photos may write them again in its own way.
    nonisolated static func holdsOnly(_ files: [Int: Int64], _ signature: String) -> Bool {
        let inPhotos = signature.split(separator: "|").map { $0.split(separator: ":").compactMap { Int64($0) } }.filter { $0.count == 2 }
        let weighed = Set([PHAssetResourceType.photo, .video, .alternatePhoto, .fullSizePhoto, .fullSizeVideo, .pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo].map { Int64($0.rawValue) })
        return inPhotos.filter { weighed.contains($0[0]) }.allSatisfy { files[Int($0[0])] == $0[1] }
    }

    /// Is the picture shown by the new item `n` exactly the one that was prepared and checked? The file is read back from Photos; for a video, its size is enough.
    nonisolated static func shows(_ p: PreparedItem, _ n: PHAsset) async -> Bool {
        let l = PHAssetResource.assetResources(for: n), expected = p.editParts?.first { $0.kind == PHAssetResourceType.fullSizePhoto.rawValue }?.file ?? p.file
        guard let r = Compressor.shownFile(video: p.video).lazy.compactMap({ t in l.first { $0.type == t } }).first else { return false }
        if p.video { return PhotosMetadata.bytes(r) == CompressionJob.bytes(expected) }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        guard (try? await Compressor.write(r, f) { _ in }) != nil else { return false }
        return FileManager.default.contentsEqual(atPath: f.path, andPath: expected.path)
    }

    /// What didn't follow from the original `a` to its new version `n`.
    private static func missingParts(_ p: PreparedItem, _ a: PHAsset, _ n: PHAsset, favorite: Bool, albums: Set<String>, text: PhotoText?, readBack: PhotoText?, files: Set<Int>) -> [String] {
        var s: [String] = []
        if let d = a.creationDate, abs(d.timeIntervalSince(n.creationDate ?? .distantPast)) > 1 { s.append(String(localized: "date")) }
        if let l = a.location, l.distance(from: n.location ?? .init(latitude: 0, longitude: 0)) > 5 { s.append(String(localized: "location")) }
        if favorite != n.isFavorite { s.append(String(localized: "favorite")) }
        var newAlbums: Set<String> = []
        PHAssetCollection.fetchAssetCollectionsContaining(n, with: .album, options: nil).enumerateObjects { c, _, _ in newAlbums.insert(c.localIdentifier) }
        if !albums.isSubset(of: newAlbums) { s.append(String(localized: "albums")) }
        if p.motion != nil || (p.editParts ?? []).contains(where: { $0.kind == PHAssetResourceType.pairedVideo.rawValue }), !n.mediaSubtypes.contains(.photoLive) { s.append(String(localized: "Live Photo motion")) }
        if a.mediaSubtypes.contains(.photoDepthEffect), p.setting.keyTime == nil, !n.mediaSubtypes.contains(.photoDepthEffect) { s.append(String(localized: "Portrait")) }
        if let r = p.editParts, !n.hasAdjustments || !Set(r.map(\.kind)).isSubset(of: files) { s.append(String(localized: "edits")) }
        // before macOS 27 captions and keywords can't be copied: the person was told before confirming. A title that didn't follow is always refused.
        if let t = text, !t.isKept(in: readBack) { s.append(String(localized: "title, caption or keywords")) }
        return s
    }
}
