// The choices, and what is being sorted: which source, which items, in which order.
import Photos
import SwiftUI

enum Choice: String, Codable { case keep, delete, compress }

/// RAW + JPEG photo: the only file that is kept, copied as is (not encoded again).
enum KeptFile: String, Codable { case jpeg, raw }

/// Compression setting of an item: quality 0…100 (100 = the untouched original) and longest side in pixels (0 = original size).
struct CompressionSetting: Codable, Hashable {
    var quality: Int
    var maxSide: Int
    /// RAW + JPEG photo: keep only one of the two files (the rest is then ignored).
    var keptFile: KeptFile? = nil
    /// Live Photo: remove the motion, keep only the picture.
    var removesMotion: Bool? = nil
    /// Picture copied as is: to remove only the motion, or the hidden original of an edit.
    var untouched: Bool? = nil
    /// iPhone 16 and newer: the Photographic Style can no longer be changed, and the person saw that before confirming.
    var dropsStyle: Bool? = nil
    /// Video: only this part is kept.
    var trim: Trim? = nil
    /// Live Photo: the frame of its motion that becomes its picture, in seconds.
    var keyTime: Double? = nil

    var isUntouched: Bool { untouched == true || quality >= 100 }
    static let still = CompressionSetting(quality: 100, maxSide: 0, removesMotion: true, untouched: true)
    /// Another key photo, with or without the motion. A frame is light already: nothing else is compressed.
    static func key(_ t: Double, still: Bool) -> CompressionSetting { CompressionSetting(quality: 100, maxSide: 0, removesMotion: still ? true : nil, untouched: true, keyTime: t) }
    /// What becomes of an item that is kept: nil if nothing changes.
    static func kept(still: Bool, trim: Trim?, keyTime: Double?) -> CompressionSetting? { keyTime.map { .key($0, still: still) } ?? (still ? .still : trim.map { .trimmed($0) }) }
    static func only(_ g: KeptFile) -> CompressionSetting { CompressionSetting(quality: 100, maxSide: 0, keptFile: g) }
    /// The same setting, with or without the motion. RAW or JPEG only: it goes away in any case.
    func with(removesMotion s: Bool) -> CompressionSetting { var r = self; if keptFile == nil { r.removesMotion = s ? true : nil }; return r }
    /// The same setting for this part only, or for everything.
    func with(trim t: Trim?) -> CompressionSetting { var r = self; r.trim = t; return r }
    /// Only trimmed: picture and sound keep their quality.
    static func trimmed(_ t: Trim) -> CompressionSetting { CompressionSetting(quality: 100, maxSide: 0, untouched: true, trim: t) }
    var isOnlyTrimmed: Bool { trim != nil && isUntouched }
    static let withoutOriginal = CompressionSetting(quality: 100, maxSide: 0, untouched: true)
}

/// Why an item is suggested for deletion (nil in the database: chosen by hand).
enum Reason: String, Codable, CaseIterable, Identifiable {
    case duplicate, similar, blurry, handwriting, slide, paper, screenshot, object, habit, screenRecording, tooShort
    var id: String { rawValue }

    var title: String {
        switch self {
        case .duplicate: return String(localized: "Duplicates")
        case .similar: return String(localized: "Similar photos")
        case .blurry: return String(localized: "Blurry or dark")
        case .handwriting: return String(localized: "Handwriting")
        case .slide: return String(localized: "Slides, boards and screens")
        case .paper: return String(localized: "Papers and text")
        case .screenshot: return String(localized: "Screenshots")
        case .object: return String(localized: "Objects and notes")
        case .habit: return String(localized: "Like what you delete")
        case .screenRecording: return String(localized: "Screen recordings")
        case .tooShort: return String(localized: "Very short videos")
        }
    }

    var detail: String {
        switch self {
        case .duplicate: return String(localized: "The same picture twice. The best copy stays.")
        case .similar: return String(localized: "Taken minutes apart. Keep the best.")
        case .blurry: return String(localized: "Out of focus, too dark or without a subject.")
        case .handwriting: return String(localized: "Notes and letters written by hand. Only the likely ones are checked.")
        case .slide: return String(localized: "Text on a screen or a board. Only the likely ones are checked.")
        case .paper: return String(localized: "Documents, receipts and printed pages.")
        case .screenshot: return String(localized: "Often useful for a day, then forgotten.")
        case .object: return String(localized: "Practical photos with nobody in them.")
        case .habit: return String(localized: "Learned on this Mac from your own choices.")
        case .screenRecording: return String(localized: "Recordings of a screen.")
        case .tooShort: return String(localized: "Under 2.5 seconds, often a slip of the finger.")
        }
    }

    var icon: String {
        switch self {
        case .duplicate: return "plus.square.on.square"
        case .similar: return "square.stack"
        case .blurry: return "camera.metering.unknown"
        case .handwriting: return "pencil.and.scribble"
        case .slide: return "play.rectangle.on.rectangle"
        case .paper: return "doc.text"
        case .screenshot: return "camera.viewfinder"
        case .object: return "shippingbox"
        case .habit: return "sparkles.rectangle.stack"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .tooShort: return "timer"
        }
    }
}

/// A saved choice. Nothing is done in Photos until it is confirmed in Review.
struct Decision: Codable, Equatable {
    var choice: Choice
    var setting: CompressionSetting? = nil
    var reason: Reason? = nil
    /// The copy that stays instead of this one: checked in Photos right before deleting.
    var reference: String? = nil
    var date = Date()
}

enum Media: String, CaseIterable, Identifiable, Hashable, Codable {
    case all, photos, videos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .photos: return String(localized: "Photos")
        case .videos: return String(localized: "Videos")
        }
    }
}

enum QueueOrder: String, CaseIterable, Identifiable, Hashable, Codable {
    case largest, newest, oldest, shuffled
    var id: String { rawValue }
    var title: String {
        switch self {
        case .largest: return String(localized: "Largest First")
        case .shuffled: return String(localized: "Shuffled")
        case .newest: return String(localized: "Newest First")
        case .oldest: return String(localized: "Oldest First")
        }
    }
    /// For the side-by-side buttons of the home page.
    var short: String {
        switch self {
        case .largest: return String(localized: "Largest")
        case .shuffled: return String(localized: "Shuffled")
        case .newest: return String(localized: "Newest")
        case .oldest: return String(localized: "Oldest")
        }
    }
    var icon: String {
        switch self {
        case .largest: return "arrow.down.circle"
        case .shuffled: return "shuffle"
        case .newest: return "clock"
        case .oldest: return "clock.arrow.circlepath"
        }
    }
}

/// What is left out of the chosen source.
struct Filter: Hashable, Codable {
    var media: Media = .all
    var order: QueueOrder = .newest
    var notInAlbum = false
    var hidesFavorites = false
    var minSize: Int64 = 0
    var year: Int? = nil
    var faces: FaceCount? = nil       // optional: filters saved by older versions don't have it

    var isActive: Bool { media != .all || notInAlbum || hidesFavorites || minSize > 0 || year != nil || faces != nil }

    /// What applies when sorting by person. People are only recognized on photos, and choosing someone already says who must be there:
    /// "videos only" or "no one", left on the home page, would hide every photo of everybody.
    var forPeople: Filter {
        var f = self
        if f.media == .videos { f.media = .all }
        f.faces = nil
        return f
    }
    /// No Live Photo is a video either.
    func applied(to s: Source) -> Filter {
        if case .people = s { return forPeople }
        var f = self
        if s == .livePhotos && f.media == .videos { f.media = .all }
        return f
    }
}

/// The filter of the grids that free up space. On its own: it doesn't change what is sorted elsewhere, and is forgotten when the app closes.
struct GridFilter: Equatable {
    var filter = Filter(order: .largest)
    var people: [String] = [] { didSet { if !people.isEmpty && filter.faces == .noOne { filter.faces = nil } } }
    var match: PeopleMatch = .anyOfThem

    var isActive: Bool { filter.isActive || !people.isEmpty }
    /// "No one" and someone can't go together: the last one asked for wins.
    mutating func setFaces(_ n: FaceCount?) { filter.faces = n; if n == .noOne { people = [] } }
    mutating func clear() { self = GridFilter(filter: Filter(order: filter.order)) }
}

/// How many faces are on the photo.
enum FaceCount: String, CaseIterable, Identifiable, Hashable, Codable {
    case noOne, one, two, group
    var id: String { rawValue }
    var title: String {
        switch self {
        case .noOne: return String(localized: "No One")
        case .one: return String(localized: "One Person")
        case .two: return String(localized: "Two People")
        case .group: return String(localized: "Three or More")
        }
    }
    /// For the side-by-side buttons of the home page.
    var short: String { switch self { case .noOne: String(localized: "None"); case .one: "1"; case .two: "2"; case .group: "3+" } }
    func accepts(_ n: Int) -> Bool { switch self { case .noOne: n == 0; case .one: n == 1; case .two: n == 2; case .group: n >= 3 } }
}

/// Several people chosen: all of them on the photo, them and nobody else, or at least one of them.
enum PeopleMatch: String, Hashable { case together, onlyThem, anyOfThem }

/// Where the photos come from.
enum Source: Hashable {
    case people([String], PeopleMatch)
    case place(PlaceChoice)
    case all
    case year(Int)
    case month(Int, Int)
    case album(String)
    case type(Int)              // smart album subtype (Selfies, Screenshots…)
    case kept                   // what was already kept, to look at it again
    case suggestion(Reason)     // suggested by the analysis, one by one
    case onThisDay              // taken on a day like today, in past years
    static let livePhotos = Source.type(PHAssetCollectionSubtype.smartAlbumLivePhotos.rawValue)

    var key: String {
        switch self {
        case .all: return "all"
        case let .year(a): return "y\(a)"
        case let .month(a, m): return "m\(a)-\(m)"
        case let .album(id): return "al\(id)"
        case let .type(t): return "t\(t)"
        case .kept: return "kept"
        case let .suggestion(r): return "s" + r.rawValue
        case .onThisDay: return "onThisDay"
        case let .people(l, r): return "p" + r.rawValue + l.joined(separator: "+")
        case let .place(p): return p.key
        }
    }
}

struct MonthGroup: Identifiable {
    let year: Int
    let month: Int
    var ids: [String]
    var id: String { "\(year)-\(month)" }
}

struct Album: Identifiable {
    let id: String
    let title: String       // "Folder / Album"
    var ids: [String]
    var isEditable = true   // photos can be added to it
    var name: String { title.components(separatedBy: " / ").last ?? title }
}

/// The types that Photos files by itself, as in its sidebar.
struct MediaKind: Identifiable {
    let subtype: PHAssetCollectionSubtype
    let title: String
    let icon: String
    var ids: [String] = []
    var id: Int { subtype.rawValue }

    static let all: [MediaKind] = [
        MediaKind(subtype: .smartAlbumFavorites, title: String(localized: "Favorites"), icon: "heart"),
        MediaKind(subtype: .smartAlbumSelfPortraits, title: String(localized: "Selfies"), icon: "person.crop.square"),
        MediaKind(subtype: .smartAlbumLivePhotos, title: String(localized: "Live Photos"), icon: "livephoto"),
        MediaKind(subtype: .smartAlbumDepthEffect, title: String(localized: "Portrait"), icon: "f.cursive.circle"),
        MediaKind(subtype: .smartAlbumPanoramas, title: String(localized: "Panoramas"), icon: "pano"),
        MediaKind(subtype: .smartAlbumTimelapses, title: String(localized: "Time-lapse"), icon: "timelapse"),
        MediaKind(subtype: .smartAlbumSlomoVideos, title: String(localized: "Slo-mo"), icon: "slowmo"),
        MediaKind(subtype: .smartAlbumCinematic, title: String(localized: "Cinematic"), icon: "film"),
        MediaKind(subtype: .smartAlbumBursts, title: String(localized: "Bursts"), icon: "square.stack.3d.down.right"),
        MediaKind(subtype: .smartAlbumScreenshots, title: String(localized: "Screenshots"), icon: "camera.viewfinder"),
        MediaKind(subtype: .smartAlbumLongExposures, title: String(localized: "Long Exposure"), icon: "plusminus.circle"),
        MediaKind(subtype: .smartAlbumAnimated, title: String(localized: "Animated"), icon: "square.stack.3d.forward.dottedline"),
        MediaKind(subtype: .smartAlbumRAW, title: String(localized: "RAW"), icon: "r.square"),
    ]
}

/// What the window shows: the item chosen in the sidebar.
enum Destination: Hashable {
    case home
    case sort(Source)
    case suggestions
    case suggestion(Reason)
    case freeSpace
    case similar
    case people
    case places
    case review
    case history
}
