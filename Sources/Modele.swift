// Les choix, et ce que l'on trie : quelle source, quels éléments, dans quel ordre.
import Photos
import SwiftUI

enum Choix: String, Codable { case garder, jeter, compresser }

/// Photo RAW + JPEG : le seul fichier gardé, recopié tel quel (sans réencodage).
enum Garde: String, Codable { case jpeg, raw }

/// Réglage de compression d'un élément : qualité 0…100 (100 = l'original intact) et côté maximal en pixels (0 = d'origine).
struct Reglage: Codable, Hashable {
    var qualite: Int
    var cote: Int
    /// Photo RAW + JPEG : ne garder que l'un des deux fichiers (le reste est alors ignoré).
    var garde: Garde? = nil
    /// Live Photo : retirer l'animation, ne garder que la photo.
    var sansLive: Bool? = nil
    /// Image recopiée telle quelle : pour retirer seulement l'animation ou l'original caché d'une retouche.
    var intact: Bool? = nil
    /// iPhone 16 et plus récents : le style photographique ne sera plus réglable, et la personne l'a vu avant de valider.
    var sansStyle: Bool? = nil

    var estIntact: Bool { intact == true || qualite >= 100 }
    static let fixe = Reglage(qualite: 100, cote: 0, sansLive: true, intact: true)
    static func seul(_ g: Garde) -> Reglage { Reglage(qualite: 100, cote: 0, garde: g) }
    /// Le même réglage, avec ou sans l'animation. RAW ou JPEG seul : elle part de toute façon.
    func avec(sansLive s: Bool) -> Reglage { var r = self; if garde == nil { r.sansLive = s ? true : nil }; return r }
    static let sansOriginal = Reglage(qualite: 100, cote: 0, intact: true)
}

/// Pourquoi un élément est proposé à la suppression (nil dans la base : choisi à la main).
enum Raison: String, Codable, CaseIterable, Identifiable {
    case doublon, semblable, floue, manuscrit, diapo, papier, capture, objet, habitude, ecran, courte
    var id: String { rawValue }

    var titre: String {
        switch self {
        case .doublon: return String(localized: "Duplicates")
        case .semblable: return String(localized: "Similar photos")
        case .floue: return String(localized: "Blurry or dark")
        case .manuscrit: return String(localized: "Handwriting")
        case .diapo: return String(localized: "Slides, boards and screens")
        case .papier: return String(localized: "Papers and text")
        case .capture: return String(localized: "Screenshots")
        case .objet: return String(localized: "Objects and notes")
        case .habitude: return String(localized: "Like what you delete")
        case .ecran: return String(localized: "Screen recordings")
        case .courte: return String(localized: "Very short videos")
        }
    }

    var detail: String {
        switch self {
        case .doublon: return String(localized: "The same picture twice. The best copy stays.")
        case .semblable: return String(localized: "Taken minutes apart. Keep the best.")
        case .floue: return String(localized: "Out of focus, too dark or without a subject.")
        case .manuscrit: return String(localized: "Notes and letters written by hand. Only the likely ones are checked.")
        case .diapo: return String(localized: "Text on a screen or a board. Only the likely ones are checked.")
        case .papier: return String(localized: "Documents, receipts and printed pages.")
        case .capture: return String(localized: "Often useful for a day, then forgotten.")
        case .objet: return String(localized: "Practical photos with nobody in them.")
        case .habitude: return String(localized: "Learned on this Mac from your own choices.")
        case .ecran: return String(localized: "Recordings of a screen.")
        case .courte: return String(localized: "Under 2.5 seconds, often a slip of the finger.")
        }
    }

    var icone: String {
        switch self {
        case .doublon: return "plus.square.on.square"
        case .semblable: return "square.stack"
        case .floue: return "camera.metering.unknown"
        case .manuscrit: return "pencil.and.scribble"
        case .diapo: return "play.rectangle.on.rectangle"
        case .papier: return "doc.text"
        case .capture: return "camera.viewfinder"
        case .objet: return "shippingbox"
        case .habitude: return "sparkles.rectangle.stack"
        case .ecran: return "rectangle.dashed.badge.record"
        case .courte: return "timer"
        }
    }
}

/// Un choix enregistré. Rien n'est encore fait dans Photos tant qu'il n'est pas confirmé dans la revue.
struct Decision: Codable, Equatable {
    var choix: Choix
    var reglage: Reglage? = nil
    var raison: Raison? = nil
    /// L'exemplaire gardé à la place de celui-ci : vérifié dans Photos juste avant de supprimer.
    var reference: String? = nil
    var date = Date()
}

enum Media: String, CaseIterable, Identifiable, Hashable, Codable {
    case tout, photos, videos
    var id: String { rawValue }
    var titre: String {
        switch self {
        case .tout: return String(localized: "All")
        case .photos: return String(localized: "Photos")
        case .videos: return String(localized: "Videos")
        }
    }
}

enum Ordre: String, CaseIterable, Identifiable, Hashable, Codable {
    case lourds, recents, anciens, hasard
    var id: String { rawValue }
    var titre: String {
        switch self {
        case .lourds: return String(localized: "Largest First")
        case .hasard: return String(localized: "Shuffled")
        case .recents: return String(localized: "Newest First")
        case .anciens: return String(localized: "Oldest First")
        }
    }
    /// Pour les boutons côte à côte de l'accueil.
    var court: String {
        switch self {
        case .lourds: return String(localized: "Largest")
        case .hasard: return String(localized: "Shuffled")
        case .recents: return String(localized: "Newest")
        case .anciens: return String(localized: "Oldest")
        }
    }
    var icone: String {
        switch self {
        case .lourds: return "arrow.down.circle"
        case .hasard: return "shuffle"
        case .recents: return "clock"
        case .anciens: return "clock.arrow.circlepath"
        }
    }
}

/// Ce que l'on écarte de la source choisie.
struct Filtre: Hashable, Codable {
    var media: Media = .tout
    var ordre: Ordre = .recents
    var horsAlbum = false
    var sansFavoris = false
    var tailleMin: Int64 = 0
    var annee: Int? = nil
    var visages: NombreVisages? = nil       // facultatif : les filtres enregistrés avant n'en ont pas

    var actif: Bool { media != .tout || horsAlbum || sansFavoris || tailleMin > 0 || annee != nil || visages != nil }
}

/// Combien de visages sur la photo.
enum NombreVisages: String, CaseIterable, Identifiable, Hashable, Codable {
    case aucun, un, deux, groupe
    var id: String { rawValue }
    var titre: String {
        switch self {
        case .aucun: return String(localized: "No One")
        case .un: return String(localized: "One Person")
        case .deux: return String(localized: "Two People")
        case .groupe: return String(localized: "Three or More")
        }
    }
    /// Pour les boutons côte à côte de l'accueil.
    var court: String { switch self { case .aucun: String(localized: "None"); case .un: "1"; case .deux: "2"; case .groupe: "3+" } }
    func accepte(_ n: Int) -> Bool { switch self { case .aucun: n == 0; case .un: n == 1; case .deux: n == 2; case .groupe: n >= 3 } }
}

/// Plusieurs personnes choisies : toutes sur la photo, elles et personne d'autre, ou au moins l'une d'elles.
enum Reunion: String, Hashable { case ensemble, seules, uneAuMoins }

/// Où l'on pioche.
enum Source: Hashable {
    case personnes([String], Reunion)
    case tout
    case annee(Int)
    case mois(Int, Int)
    case album(String)
    case type(Int)          // sous-type d'album intelligent (Selfies, Captures…)
    case gardees            // ce qui a déjà été gardé, pour le revoir
    case suggestion(Raison) // proposées par l'analyse, une à une
    case ceJour             // pris un jour comme aujourd'hui, les années passées

    var cle: String {
        switch self {
        case .tout: return "tout"
        case let .annee(a): return "a\(a)"
        case let .mois(a, m): return "m\(a)-\(m)"
        case let .album(id): return "al\(id)"
        case let .type(t): return "t\(t)"
        case .gardees: return "gardees"
        case let .suggestion(r): return "s" + r.rawValue
        case .ceJour: return "cejour"
        case let .personnes(l, r): return "p" + r.rawValue + l.joined(separator: "+")
        }
    }
}

struct Mois: Identifiable {
    let annee: Int
    let mois: Int
    var ids: [String]
    var id: String { "\(annee)-\(mois)" }
}

struct Album: Identifiable {
    let id: String
    let titre: String       // « Dossier / Album »
    var ids: [String]
    var modifiable = true   // on peut y ajouter des photos
    var nom: String { titre.components(separatedBy: " / ").last ?? titre }
}

/// Les types que Photos range tout seul, comme dans sa barre latérale.
struct TypeMedia: Identifiable {
    let sousType: PHAssetCollectionSubtype
    let titre: String
    let icone: String
    var ids: [String] = []
    var id: Int { sousType.rawValue }

    static let connus: [TypeMedia] = [
        TypeMedia(sousType: .smartAlbumFavorites, titre: String(localized: "Favorites"), icone: "heart"),
        TypeMedia(sousType: .smartAlbumSelfPortraits, titre: String(localized: "Selfies"), icone: "person.crop.square"),
        TypeMedia(sousType: .smartAlbumLivePhotos, titre: String(localized: "Live Photos"), icone: "livephoto"),
        TypeMedia(sousType: .smartAlbumDepthEffect, titre: String(localized: "Portrait"), icone: "f.cursive.circle"),
        TypeMedia(sousType: .smartAlbumPanoramas, titre: String(localized: "Panoramas"), icone: "pano"),
        TypeMedia(sousType: .smartAlbumTimelapses, titre: String(localized: "Time-lapse"), icone: "timelapse"),
        TypeMedia(sousType: .smartAlbumSlomoVideos, titre: String(localized: "Slo-mo"), icone: "slowmo"),
        TypeMedia(sousType: .smartAlbumCinematic, titre: String(localized: "Cinematic"), icone: "film"),
        TypeMedia(sousType: .smartAlbumBursts, titre: String(localized: "Bursts"), icone: "square.stack.3d.down.right"),
        TypeMedia(sousType: .smartAlbumScreenshots, titre: String(localized: "Screenshots"), icone: "camera.viewfinder"),
        TypeMedia(sousType: .smartAlbumLongExposures, titre: String(localized: "Long Exposure"), icone: "plusminus.circle"),
        TypeMedia(sousType: .smartAlbumAnimated, titre: String(localized: "Animated"), icone: "square.stack.3d.forward.dottedline"),
        TypeMedia(sousType: .smartAlbumRAW, titre: String(localized: "RAW"), icone: "r.square"),
    ]
}

/// Ce que l'on montre dans la fenêtre : le choix fait dans la barre latérale.
enum Destination: Hashable {
    case accueil
    case trier(Source)
    case suggestions
    case suggestion(Raison)
    case espace
    case semblables
    case personnes
    case revue
    case historique
}
