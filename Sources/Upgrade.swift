// Before version 3.2, the database and the settings used French names. They are converted once, when the app opens.
// The database is converted in one go: everything, or nothing at all. A copy is kept with the backups.
// This is the only file where the old names appear.
import Foundation

/// The file is fine but couldn't be converted (disk full, for instance): it is left as it was.
struct UpgradeError: Error {}

enum Upgrade {
    static let isOld = "SELECT 1 FROM pragma_table_info('decision') WHERE name = 'choix'"

    /// Old table, new table, and the columns that change. Tables were added over time: an old file may not have them all.
    static let tables: [(old: String, new: String, columns: KeyValuePairs<String, String>)] = [
        ("decision", "decision", ["choix": "choice", "reglage": "setting", "raison": "reason"]),
        ("fiche", "sizes", ["modif": "modified", "cache": "hidden_original"]),
        ("analyse", "analysis", ["cote": "side", "mesures": "measures", "vecteur": "vector"]),
        ("paire", "pair", ["pire": "worst"]),
        ("exemple", "example", ["jetee": "deleted", "mesures": "measures", "vecteur": "vector"]),
        ("journal", "history", ["nouveau": "new_id", "nom": "name", "avant": "bytes_before", "apres": "bytes_after"]),
        ("visage", "face", ["rang": "rank", "l": "w", "q": "quality", "v": "vector", "personne": "person"]),
        ("visagesvus", "faces_seen", ["modele": "model"]),
        ("personne", "person", ["nom": "name", "cachee": "hidden", "centres": "centers"]),
        ("meta", "meta", ["cle": "key", "valeur": "value"]),
    ]

    private static let choices: KeyValuePairs = ["garder": "keep", "jeter": "delete", "compresser": "compress"]
    private static let reasons: KeyValuePairs = ["doublon": "duplicate", "semblable": "similar", "floue": "blurry", "manuscrit": "handwriting", "diapo": "slide", "papier": "paper", "capture": "screenshot",
                                                 "objet": "object", "habitude": "habit", "ecran": "screenRecording", "courte": "tooShort"]
    private static let setting: KeyValuePairs = ["qualite": "quality", "cote": "maxSide", "garde": "keptFile", "sansLive": "removesMotion", "intact": "untouched", "sansStyle": "dropsStyle"]
    private static let ready: KeyValuePairs = ["fichier": "file", "anime": "motion", "nom": "name", "avant": "before", "apres": "after", "reglage": "setting", "retouche": "editParts", "genre": "kind"]
    private static let filter: KeyValuePairs = ["ordre": "order", "horsAlbum": "notInAlbum", "sansFavoris": "hidesFavorites", "tailleMin": "minSize", "annee": "year", "visages": "faces"]
    private static let filterValues: KeyValuePairs = ["tout": "all", "lourds": "largest", "recents": "newest", "anciens": "oldest", "hasard": "shuffled", "aucun": "noOne", "un": "one", "deux": "two", "groupe": "group"]

    /// What the converted columns contain. In JSON, `"name":` can only be a key: quotes inside a text are escaped.
    static let values: [String] = [
        "UPDATE decision SET choice = \(words("choice", choices)), reason = \(words("reason", reasons)), setting = \(keys("setting", setting))",
        "UPDATE history SET action = CASE action WHEN 'supprimer' THEN 'delete' WHEN 'compresser' THEN 'compress' ELSE action END, note = \(words("note", reasons))",
        "UPDATE meta SET key = 'readyItems', value = \(keys(keys("value", ready), setting)) WHERE key = 'prets'",
        "UPDATE meta SET key = 'recentAlbums' WHERE key = 'albumsRecents'",
    ]

    private static func words(_ column: String, _ l: KeyValuePairs<String, String>) -> String { "CASE \(column) " + l.map { "WHEN '\($0.key)' THEN '\($0.value)' " }.joined() + "ELSE \(column) END" }
    private static func keys(_ column: String, _ l: KeyValuePairs<String, String>) -> String { l.reduce(column) { "replace(\($0), '\"\($1.key)\":', '\"\($1.value)\":')" } }

    // MARK: - Settings

    /// The daily reminder may still be scheduled under this name.
    static let oldReminder = "photosort.rappel"

    private static let names: KeyValuePairs = ["analyseAuto": "autoAnalyze", "compresser1080": "compress1080p", "rappel": "reminder", "rappelHeure": "reminderHour", "personnes": "groupByPerson", "visages": "showFaces",
                                               "suggestionsUneAUne": "suggestionsOneByOne", "objectif": "goal", "filtre": "filter", "accueil.albums": "homeAlbumsOpen", "ouvert.albums": "sidebarAlbumsOpen",
                                               "ouvert.annees": "sidebarYearsOpen", "ouvert.types": "sidebarTypesOpen", "NSWindow Frame principale": "NSWindow Frame main"]
    private static let actions: KeyValuePairs = ["raw": "raw", "jpeg": "jpeg", "favori": "favorite", "album": "album", "zoom": "zoom", "comparer": "compare", "semblables": "similar", "infos": "info", "live": "live", "son": "sound", "grille": "grid"]
    private static let goals = ["aucun": "noGoal", "go5": "gb5"]

    static func settings(_ d: UserDefaults = .standard) {
        for (old, new) in names.map({ ($0.key, $0.value) }) + actions.map({ ("touche." + $0.key, "key." + $0.value) }) {
            guard var v = d.object(forKey: old) else { continue }
            if let s = v as? String, new == "goal" { v = goals[s] ?? s }
            if var s = v as? String, new == "filter" {
                for (a, b) in filter { s = s.replacingOccurrences(of: "\"\(a)\":", with: "\"\(b)\":") }
                for (a, b) in filterValues { s = s.replacingOccurrences(of: ":\"\(a)\"", with: ":\"\(b)\"") }
                v = s
            }
            if d.object(forKey: new) == nil { d.set(v, forKey: new) }
            d.removeObject(forKey: old)
        }
    }
}
