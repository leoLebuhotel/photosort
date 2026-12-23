// Mac images and text formatting, for the language and region.
import AppKit
import Photos
import SwiftUI

typealias PlatformImage = NSImage

extension Image {
    init(platform: NSImage) { self.init(nsImage: platform) }
}

extension NSImage {
    var cg: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    convenience init(cg: CGImage) { self.init(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
}

func openPrivacySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
}

/// What is being counted, with its singular and plural.
enum Noun { case photo, video, item, group }

enum Format {
    /// The language of the app, with the region of the Mac: no French dates in English sentences.
    static let locale = Locale(identifier: (Bundle.main.preferredLocalizations.first ?? "en") + "_" + (Locale.current.region?.identifier ?? "US"))

    static func size(_ n: Int64) -> String { n.formatted(.byteCount(style: .file).locale(locale)) }

    static func date(_ d: Date?) -> String {
        guard let d else { return String(localized: "No Date") }
        return d.formatted(.dateTime.day().month(.wide).year().locale(locale))
    }

    static func time(_ d: Date?) -> String { d?.formatted(.dateTime.hour().minute().locale(locale)) ?? "" }

    static func duration(_ s: TimeInterval) -> String {
        let t = Int(max(0, s).rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// A moment or a length in a video: to the tenth of a second when the whole is short.
    static func seconds(_ s: TimeInterval, of whole: TimeInterval) -> String {
        whole < 9.95 ? max(0, s).formatted(.number.precision(.fractionLength(1)).locale(locale)) + "\u{202F}s" : duration(s)
    }

    /// Time left, in words.
    static func timeLeft(_ s: TimeInterval?) -> String {
        guard let s, s.isFinite else { return String(localized: "Estimating time…") }
        if s < 60 { return String(localized: "Less than a minute left") }
        let d = Duration.seconds((s / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(locale))
        return String(localized: "About \(d) left")
    }

    static func monthName(_ m: Int) -> String {
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        let n = c.standaloneMonthSymbols[max(0, min(11, m - 1))]
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    static func month(_ year: Int, _ month: Int) -> String { year == 0 ? String(localized: "No Date") : "\(monthName(month)) \(year)" }

    static func yearsAgo(_ count: Int) -> String { count == 1 ? String(localized: "1 year ago") : String(localized: "\(count) years ago") }

    /// Width and height, without separators in the numbers.
    static func pixels(_ w: Int, _ h: Int) -> String { "\(w) × \(h)" }

    static func number(_ n: Int) -> String { n.formatted(.number.locale(locale)) }

    static func n(_ n: Int, _ m: Noun) -> String {
        let isOne = locale.language.languageCode == .french ? n < 2 : n == 1, x = number(n)
        switch m {
        case .photo: return isOne ? String(localized: "\(x) photo") : String(localized: "\(x) photos")
        case .video: return isOne ? String(localized: "\(x) video") : String(localized: "\(x) videos")
        case .item: return isOne ? String(localized: "\(x) item") : String(localized: "\(x) items")
        case .group: return isOne ? String(localized: "\(x) group") : String(localized: "\(x) groups")
        }
    }

    /// What VoiceOver reads for a photo.
    static func description(_ a: PHAsset) -> String {
        let kind = a.mediaType == .video ? String(localized: "Video") : a.mediaSubtypes.contains(.photoLive) ? String(localized: "Live Photo") : String(localized: "Photo")
        return [kind, date(a.creationDate), time(a.creationDate)].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
