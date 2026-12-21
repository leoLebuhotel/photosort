// Images du Mac et mise en forme des textes, selon la langue et la région.
import AppKit
import Photos
import SwiftUI

typealias ImagePlateforme = NSImage

extension Image {
    init(plateforme: NSImage) { self.init(nsImage: plateforme) }
}

extension NSImage {
    var cg: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    convenience init(cg: CGImage) { self.init(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
}

func ouvrirReglages() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
}

/// Ce que l'on compte, avec son singulier et son pluriel.
enum Mot { case photo, video, element, groupe }

enum Format {
    /// La langue de l'app, avec la région du Mac : pas de dates françaises dans des phrases anglaises.
    static let langue = Locale(identifier: (Bundle.main.preferredLocalizations.first ?? "en") + "_" + (Locale.current.region?.identifier ?? "US"))

    static func taille(_ n: Int64) -> String { n.formatted(.byteCount(style: .file).locale(langue)) }

    static func date(_ d: Date?) -> String {
        guard let d else { return String(localized: "No Date") }
        return d.formatted(.dateTime.day().month(.wide).year().locale(langue))
    }

    static func heure(_ d: Date?) -> String { d?.formatted(.dateTime.hour().minute().locale(langue)) ?? "" }

    static func duree(_ s: TimeInterval) -> String {
        let t = Int(max(0, s).rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// Durée restante, en mots.
    static func reste(_ s: TimeInterval?) -> String {
        guard let s, s.isFinite else { return String(localized: "Estimating time…") }
        if s < 60 { return String(localized: "Less than a minute left") }
        let d = Duration.seconds((s / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(langue))
        return String(localized: "About \(d) left")
    }

    static func nomMois(_ m: Int) -> String {
        var c = Calendar(identifier: .gregorian)
        c.locale = langue
        let n = c.standaloneMonthSymbols[max(0, min(11, m - 1))]
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    static func mois(_ annee: Int, _ mois: Int) -> String { annee == 0 ? String(localized: "No Date") : "\(nomMois(mois)) \(annee)" }

    static func ilYa(_ ans: Int) -> String { ans == 1 ? String(localized: "1 year ago") : String(localized: "\(ans) years ago") }

    static func nombre(_ n: Int) -> String { n.formatted(.number.locale(langue)) }

    static func n(_ n: Int, _ m: Mot) -> String {
        let un = langue.language.languageCode == .french ? n < 2 : n == 1, x = nombre(n)
        switch m {
        case .photo: return un ? String(localized: "\(x) photo") : String(localized: "\(x) photos")
        case .video: return un ? String(localized: "\(x) video") : String(localized: "\(x) videos")
        case .element: return un ? String(localized: "\(x) item") : String(localized: "\(x) items")
        case .groupe: return un ? String(localized: "\(x) group") : String(localized: "\(x) groups")
        }
    }

    /// Ce que VoiceOver lit pour une photo.
    static func description(_ a: PHAsset) -> String {
        let quoi = a.mediaType == .video ? String(localized: "Video") : a.mediaSubtypes.contains(.photoLive) ? String(localized: "Live Photo") : String(localized: "Photo")
        return [quoi, date(a.creationDate), heure(a.creationDate)].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
