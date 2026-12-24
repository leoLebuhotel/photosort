// What a camera writes in a photo and ImageIO can't copy: the notes in its maker's own format (Ricoh, Sony, GoPro…) and a few rare fields.
// They are copied to the byte. The notes often point to places counted from the start of the block they are in: they stay at the same place.
import Foundation
import ImageIO

/// The Exif block of a photo: a small TIFF file inside the file.
struct ExifBlock {
    struct Field: Equatable {
        let tag: Int, type: Int, count: Int
        var value: [UInt8]                 // in the byte order of the block
    }

    var bytes: [UInt8]
    let isLittle: Bool
    var main: [Field] = [], exif: [Field] = [], gps: [Field] = [], interop: [Field] = []
    /// Where the maker's notes are.
    var notes: Range<Int>?

    var notesData: [UInt8]? { notes.map { Array(bytes[$0]) } }
    var maker: String? {
        guard let f = main.first(where: { $0.tag == 0x010F }) else { return nil }
        let t = String(decoding: f.value.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
    /// Notes that ImageIO leaves out. It knows how to copy Apple's.
    var foreignNotes: [UInt8]? { maker == "Apple" ? nil : notesData }

    private static let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4]
    private static let exifPointer = 0x8769, gpsPointer = 0x8825, interopPointer = 0xA005, notesTag = 0x927C

    init?(_ b: [UInt8]) {
        guard b.count >= 14, b[0] == b[1], b[0] == 0x49 || b[0] == 0x4D else { return nil }
        let little = b[0] == 0x49
        bytes = b; isLittle = little
        func number(_ i: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 << 8 | Int(b[little ? i + n - 1 - $1 : i + $1]) } }
        guard number(2, 2) == 42 else { return nil }
        var notes: Range<Int>?
        func directory(_ p: Int) -> [Field]? {
            guard p >= 8, p + 2 <= b.count else { return nil }
            let n = number(p, 2)
            guard p + 2 + 12 * n <= b.count else { return nil }
            var l: [Field] = []
            for k in 0..<n {
                let e = p + 2 + 12 * k, tag = number(e, 2), type = number(e + 2, 2), count = number(e + 4, 4)
                guard let s = Self.sizes[type], count > 0, count <= b.count else { continue }
                let start = s * count <= 4 ? e + 8 : number(e + 8, 4)
                guard start >= 0, start + s * count <= b.count else { continue }
                if tag == Self.notesTag { notes = start..<(start + s * count) }
                l.append(Field(tag: tag, type: type, count: count, value: Array(b[start..<(start + s * count)])))
            }
            return l
        }
        func pointer(_ l: [Field], _ tag: Int) -> Int? {
            l.first { $0.tag == tag && $0.value.count == 4 }.map { f in (0..<4).reduce(0) { $0 << 8 | Int(f.value[little ? 3 - $1 : $1]) } }
        }
        guard let m = directory(number(4, 4)) else { return nil }
        main = m
        exif = pointer(m, Self.exifPointer).flatMap(directory) ?? []
        gps = pointer(m, Self.gpsPointer).flatMap(directory) ?? []
        interop = pointer(exif, Self.interopPointer).flatMap(directory) ?? []
        self.notes = notes
    }

    /// What describes the pixels or the layout of the old file: never carried over.
    private static let ofTheFile: Set<Int> = [
        0x0100, 0x0101, 0x0102, 0x0103, 0x0106, 0x0111, 0x0112, 0x0115, 0x0116, 0x0117, 0x011C, 0x0142, 0x0143, 0x0144, 0x0145, 0x014A, 0x0153, 0x015B, 0x0201, 0x0202,
        0x0211, 0x0212, 0x0213, 0x0214, 0x02BC, 0x83BB, 0x8649, 0x8773, 0x9000, 0x9101, 0x9102, 0x9214, 0xA000, 0xA001, 0xA002, 0xA003, 0xA214, 0xEA1C,
        exifPointer, gpsPointer, interopPointer, notesTag,
    ]

    /// This block, plus what `original` says and this one doesn't. `onlyNotes`: nothing but the maker's notes. nil if there is nothing to add.
    func completed(with original: ExifBlock, onlyNotes: Bool) -> [UInt8]? {
        let foreign = original.foreignNotes != nil ? original.notes : nil
        func missing(_ a: [Field], _ b: [Field]) -> [Field] { onlyNotes ? [] : b.filter { f in !Self.ofTheFile.contains(f.tag) && !a.contains { $0.tag == f.tag } } }
        let more = (missing(main, original.main), missing(exif, original.exif), missing(gps, original.gps))
        guard original.foreignNotes != foreignNotes && foreign != nil || !(more.0.isEmpty && more.1.isEmpty && more.2.isEmpty) else { return nil }

        // the old block stays whole at the start, so that nothing its notes point to has moved; the up-to-date fields follow
        let little = original.isLittle
        var out = foreign == nil ? Array(original.bytes[0..<8]) : original.bytes
        func write(_ x: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: x >> (8 * (little ? $0 : n - 1 - $0))) } }
        func converted(_ f: Field) -> Field {
            guard isLittle != little, let s = Self.sizes[f.type] else { return f }
            let unit = [5, 10].contains(f.type) ? 4 : s
            var f = f
            f.value = stride(from: 0, to: f.value.count, by: unit).flatMap { f.value[$0..<($0 + unit)].reversed() }
            return f
        }
        func directory(_ l: [Field], notesAt: Range<Int>? = nil) -> Int {
            if out.count % 2 == 1 { out.append(0) }
            let start = out.count, l = l.sorted { $0.tag < $1.tag }
            var entries = write(l.count, 2), data: [UInt8] = []
            let after = start + 2 + 12 * l.count + 4
            for f in l {
                entries += write(f.tag, 2) + write(f.type, 2) + write(f.count, 4)
                if f.value.count <= 4 { entries += f.value + [UInt8](repeating: 0, count: 4 - f.value.count) }
                else if f.tag == Self.notesTag, let notesAt { entries += write(notesAt.lowerBound, 4) }
                else { entries += write(after + data.count, 4); data += f.value; if data.count % 2 == 1 { data.append(0) } }
            }
            out += entries + write(0, 4) + data
            return start
        }
        func link(_ tag: Int, _ p: Int) -> Field { Field(tag: tag, type: 4, count: 1, value: write(p, 4)) }
        let pointers: Set<Int> = [Self.exifPointer, Self.gpsPointer, Self.interopPointer]
        var e = exif.filter { !pointers.contains($0.tag) && (foreign == nil || $0.tag != Self.notesTag) }.map(converted) + more.1
        if foreign != nil, let f = original.exif.first(where: { $0.tag == Self.notesTag }) { e.append(f) }
        var m = main.filter { !pointers.contains($0.tag) }.map(converted) + more.0
        if !interop.isEmpty { e.append(link(Self.interopPointer, directory(interop.map(converted)))) }
        if !e.isEmpty { m.append(link(Self.exifPointer, directory(e, notesAt: foreign))) }
        let g = gps.map(converted) + more.2
        if !g.isEmpty { m.append(link(Self.gpsPointer, directory(g))) }
        let p = directory(m)
        out.replaceSubrange(4..<8, with: write(p, 4))
        return out
    }
}

// MARK: - In the file

extension ExifBlock {
    private enum Place {
        case jpeg(Range<Int>)                                               // the whole segment
        case heif(offset: Range<Int>, length: Range<Int>, base: Int)        // the fields that say where the block is
        case readOnly
    }

    /// The Exif block of a JPEG, a HEIC (HEIF, AVIF), a PNG or a TIFF.
    static func read(_ f: URL) -> ExifBlock? { find(f)?.0 }

    private static func find(_ f: URL) -> (ExifBlock, Place)? {
        guard let d = try? Data(contentsOf: f, options: .mappedIfSafe), d.count > 16 else { return nil }
        func number(_ i: Int, _ n: Int) -> Int { i + n <= d.count ? (0..<n).reduce(0) { $0 << 8 | Int(d[i + $1]) } : 0 }
        func name(_ i: Int) -> String { i + 4 <= d.count ? String(decoding: d[i..<(i + 4)], as: UTF8.self) : "" }
        if d[0] == 0xFF, d[1] == 0xD8 {
            var p = 2
            while p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xDA {
                let end = p + 2 + number(p + 2, 2)
                guard end > p + 3, end <= d.count else { return nil }
                if d[p + 1] == 0xE1, end > p + 10, d[(p + 4)..<(p + 10)].elementsEqual(Data("Exif\0\0".utf8)) { return ExifBlock([UInt8](d[(p + 10)..<end])).map { ($0, .jpeg(p..<end)) } }
                p = end
            }
            return nil
        }
        if d[0] == 0x89, name(1).hasPrefix("PNG") {
            var p = 8
            while p + 12 <= d.count {
                let n = number(p, 4)
                guard p + 12 + n <= d.count else { return nil }
                if name(p + 4) == "eXIf" { return ExifBlock([UInt8](d[(p + 8)..<(p + 8 + n)])).map { ($0, .readOnly) } }
                p += 12 + n
            }
            return nil
        }
        if d[0] == d[1], d[0] == 0x49 || d[0] == 0x4D { return d.count < 1_000_000_000 ? ExifBlock([UInt8](d)).map { ($0, .readOnly) } : nil }
        guard name(4) == "ftyp" else { return nil }

        func boxes(_ a: Int, _ b: Int) -> [(name: String, content: Range<Int>)] {
            var l: [(name: String, content: Range<Int>)] = [], p = a
            while p + 8 <= b {
                var n = number(p, 4), h = 8
                if n == 1 { n = number(p + 8, 8); h = 16 } else if n == 0 { n = b - p }
                guard n >= h, n <= b - p else { break }
                l.append((name(p + 4), (p + h)..<(p + n)))
                p += n
            }
            return l
        }
        guard let meta = boxes(0, d.count).first(where: { $0.name == "meta" })?.content, meta.count > 4 else { return nil }
        let inside = boxes(meta.lowerBound + 4, meta.upperBound)
        guard let info = inside.first(where: { $0.name == "iinf" })?.content, let places = inside.first(where: { $0.name == "iloc" })?.content, info.count > 8, places.count > 8 else { return nil }
        var item: Int?
        for x in boxes(info.lowerBound + (d[info.lowerBound] == 0 ? 6 : 8), info.upperBound) where x.name == "infe" && item == nil {
            let v = Int(d[x.content.lowerBound]), s = v == 3 ? 4 : 2, p = x.content.lowerBound + 4
            if v >= 2, name(p + s + 2) == "Exif" { item = number(p, s) }
        }
        guard let item else { return nil }
        let v = Int(d[places.lowerBound]), s = v == 2 ? 4 : 2
        var p = places.lowerBound + 4
        let offsetSize = Int(d[p] >> 4), lengthSize = Int(d[p] & 15), baseSize = Int(d[p + 1] >> 4), indexSize = v > 0 ? Int(d[p + 1] & 15) : 0
        p += 2
        let n = number(p, s)
        p += s
        for _ in 0..<n where p + s <= places.upperBound {
            let id = number(p, s); p += s
            var method = 0
            if v > 0 { method = number(p, 2) & 15; p += 2 }
            p += 2                                          // where the data is: this file
            let base = number(p, baseSize); p += baseSize
            let pieces = number(p, 2); p += 2
            if id == item {
                p += indexSize
                let o = p..<(p + offsetSize), l = (p + offsetSize)..<(p + offsetSize + lengthSize)
                let start = base + number(o.lowerBound, offsetSize), length = number(l.lowerBound, lengthSize)
                guard method == 0, pieces == 1, length > 12, start + length <= d.count else { return nil }
                let tiff = start + 4 + number(start, 4)
                guard tiff < start + length else { return nil }
                return ExifBlock([UInt8](d[tiff..<(start + length)])).map { ($0, offsetSize >= 4 && lengthSize >= 4 ? .heif(offset: o, length: l, base: base) : .readOnly) }
            }
            p += pieces * (indexSize + offsetSize + lengthSize)
        }
        return nil
    }

    /// GoPro and DJI also write in blocks of their own, that only a JPEG can hold: such a photo can't become a HEIC without losing them.
    static func hasNotesOutside(_ f: URL) -> Bool {
        guard let d = try? Data(contentsOf: f, options: .mappedIfSafe), d.count > 16, d[0] == 0xFF, d[1] == 0xD8 else { return false }
        var p = 2
        while p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xDA {
            let end = p + 2 + (Int(d[p + 2]) << 8 | Int(d[p + 3]))
            guard end > p + 3, end <= d.count else { return false }
            if (0xE3...0xE9).contains(d[p + 1]), ["GoPro", "DJI"].contains(where: { d[(p + 4)..<end].starts(with: Data($0.utf8)) }) { return true }
            p = end
        }
        return false
    }

    /// Does this photo hold notes that ImageIO leaves out?
    static func hasNotes(_ f: URL) -> Bool { read(f)?.foreignNotes != nil || hasNotesOutside(f) }

    /// Puts this block in place of the one in the file. The picture isn't encoded again. false if the file can't take it.
    static func replace(in f: URL, with block: [UInt8]) throws -> Bool {
        guard let (_, place) = find(f) else { return false }
        switch place {
        case .readOnly: return false
        case let .jpeg(r):
            let n = block.count + 8
            guard n <= 0xFFFF else { return false }
            var d = try Data(contentsOf: f)
            d.replaceSubrange(r, with: Data([0xFF, 0xE1, UInt8(n >> 8), UInt8(n & 255)]) + Data("Exif\0\0".utf8) + Data(block))
            try d.write(to: f, options: .atomic)
            return true
        case let .heif(offset, length, base):
            let h = try FileHandle(forUpdating: f)
            defer { try? h.close() }
            // the blocks of the file must say where they end: only then can one more be added
            let end = try h.seekToEnd()
            var p: UInt64 = 0
            while p < end {
                try h.seek(toOffset: p)
                let e = [UInt8](try h.read(upToCount: 16) ?? Data())
                guard e.count >= 8 else { return false }
                var n = e[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if n == 1, e.count == 16 { n = e[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
                guard n >= 8, n <= end - p else { return false }
                p += n
            }
            let content = [0, 0, 0, 6] + [UInt8]("Exif\0\0".utf8) + block, start = Int(end) + 8 - base
            func write(_ x: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: x >> (8 * (n - 1 - $0))) }) }
            guard start > 0, start + content.count < Int(UInt32.max) else { return false }
            try h.seekToEnd()
            try h.write(contentsOf: write(content.count + 8, 4) + Data("mdat".utf8) + Data(content))
            try h.seek(toOffset: UInt64(offset.lowerBound)); try h.write(contentsOf: write(start, offset.count))
            try h.seek(toOffset: UInt64(length.lowerBound)); try h.write(contentsOf: write(content.count, length.count))
            return true
        }
    }
}

extension Compressor {
    static var notesError: CompressionError { .message(String(localized: "The camera maker's notes couldn't be kept, so it was left untouched.")) }

    /// Puts back in `f` what the camera wrote in `original` and ImageIO left out. The result is read back; if the maker's notes can't follow, it is refused.
    /// `onlyNotes`: the other fields were left out on purpose.
    static func restoreCameraNotes(_ f: URL, from original: URL, onlyNotes: Bool = false) throws {
        guard var o = ExifBlock.read(original) else { return }
        let notes = o.foreignNotes
        // a TIFF is one big block: only its start matters
        if let r = o.notes, notes != nil, o.bytes.count > 2_000_000 {
            guard r.upperBound <= 2_000_000 else { throw notesError }
            o.bytes.removeSubrange(r.upperBound...)
        }
        guard let now = ExifBlock.read(f) else { if notes != nil { throw notesError }; return }
        guard let block = now.completed(with: o, onlyNotes: onlyNotes) else { return }
        let tmp = f.deletingLastPathComponent().appendingPathComponent("notes-\(UUID().uuidString)-" + f.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.copyItem(at: f, to: tmp)
        let before = imageMetadata(f)
        guard try ExifBlock.replace(in: tmp, with: block), let after = ExifBlock.read(tmp), after.foreignNotes == notes, notes == nil || after.notes == o.notes,
              case let l = imageMetadata(tmp), before.allSatisfy({ l[$0.key] == $0.value }), extras(tmp) == extras(f),
              dimensions(tmp).map({ [$0.0, $0.1] }) == dimensions(f).map({ [$0.0, $0.1] }), thumbnail(tmp, 512) != nil else {
            if notes != nil { throw notesError }
            return                         // only rare fields were missing: better the file that was already checked
        }
        _ = try FileManager.default.replaceItemAt(f, withItemAt: tmp)
    }

    /// Are the maker's notes of the original in the result, to the byte?
    static func keepsCameraNotes(_ f: URL, _ original: URL) -> Bool {
        if ExifBlock.hasNotesOutside(original), !ExifBlock.hasNotesOutside(f) { return false }
        guard let n = ExifBlock.read(original)?.foreignNotes else { return true }
        return ExifBlock.read(f)?.foreignNotes == n
    }

    /// Prepared by a version that dropped these notes? Without the original, a photo from another maker than Apple that has none is suspect.
    static func mayLackCameraNotes(_ f: URL) -> Bool {
        guard let e = ExifBlock.read(f), let m = e.maker else { return false }
        return m != "Apple" && e.notes == nil
    }
}
