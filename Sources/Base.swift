// La base de données de l'app (SQLite, fourni avec macOS) : choix, analyses, tailles, journal.
// Un seul fichier, copié chaque jour ; si le fichier est abîmé, la dernière copie est reprise.
import Foundation
import SQLite3

enum Valeur {
    case texte(String), entier(Int64), reel(Double), blob(Data), nul
    init(_ s: String?) { self = s.map(Valeur.texte) ?? .nul }
    init(_ d: Double?) { self = d.map(Valeur.reel) ?? .nul }
}

struct ErreurBase: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Une ligne lue. Valable seulement pendant l'appel.
struct Ligne {
    fileprivate let s: OpaquePointer
    func texte(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
    func entier(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func reel(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func reelOuNul(_ i: Int32) -> Double? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : reel(i) }
    func blob(_ i: Int32) -> Data? {
        guard let p = sqlite3_column_blob(s, i) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
    }
}

/// Toutes les opérations passent par une file unique : on peut l'appeler de partout.
final class Base: @unchecked Sendable {
    let url: URL
    private var db: OpaquePointer?
    private let file = DispatchQueue(label: "photosort.base", qos: .userInitiated)
    private static let transitoire = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static let schema = """
    CREATE TABLE IF NOT EXISTS decision(id TEXT PRIMARY KEY, choix TEXT NOT NULL, reglage TEXT, raison TEXT, reference TEXT, date REAL NOT NULL, absent REAL);
    CREATE TABLE IF NOT EXISTS fiche(id TEXT PRIMARY KEY, modif REAL NOT NULL, total INTEGER NOT NULL, live INTEGER NOT NULL, cache INTEGER NOT NULL, raw INTEGER NOT NULL, jpeg INTEGER NOT NULL, signature TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS analyse(id TEXT PRIMARY KEY, signature TEXT, version INTEGER NOT NULL, cote INTEGER NOT NULL, mesures TEXT NOT NULL, vecteur BLOB);
    CREATE TABLE IF NOT EXISTS paire(a TEXT NOT NULL, b TEXT NOT NULL, sa TEXT, sb TEXT, score REAL NOT NULL, pire REAL NOT NULL, PRIMARY KEY(a, b));
    CREATE TABLE IF NOT EXISTS exemple(id TEXT PRIMARY KEY, jetee INTEGER NOT NULL, mesures TEXT NOT NULL, vecteur BLOB NOT NULL);
    CREATE TABLE IF NOT EXISTS journal(n INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, action TEXT NOT NULL, id TEXT NOT NULL, nouveau TEXT, nom TEXT, avant INTEGER NOT NULL, apres INTEGER NOT NULL, note TEXT);
    CREATE TABLE IF NOT EXISTS visage(photo TEXT NOT NULL, rang INTEGER NOT NULL, x REAL NOT NULL, y REAL NOT NULL, l REAL NOT NULL, h REAL NOT NULL, q REAL NOT NULL, v BLOB NOT NULL, personne TEXT, PRIMARY KEY(photo, rang));
    CREATE TABLE IF NOT EXISTS visagesvus(photo TEXT PRIMARY KEY, signature TEXT NOT NULL, modele TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS personne(id TEXT PRIMARY KEY, nom TEXT, cachee INTEGER NOT NULL, centres BLOB NOT NULL);
    CREATE TABLE IF NOT EXISTS meta(cle TEXT PRIMARY KEY, valeur TEXT);
    PRAGMA user_version = 1;
    """

    init(_ url: URL) throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "?"
            sqlite3_close(db)
            throw ErreurBase(message: m)
        }
        sqlite3_busy_timeout(db, 5000)
        do {
            try direct("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
            var ok = false
            try lireDirect("PRAGMA quick_check(1)", []) { ok = $0.texte(0) == "ok" }
            guard ok else { throw ErreurBase(message: "quick_check") }
            try direct(Self.schema)
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    private var erreur: ErreurBase { ErreurBase(message: String(cString: sqlite3_errmsg(db))) }

    private func direct(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw erreur }
    }

    private func preparer(_ sql: String, _ v: [Valeur]) throws -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw erreur }
        for (k, x) in v.enumerated() {
            let i = Int32(k + 1)
            switch x {
            case let .texte(t): sqlite3_bind_text(s, i, t, -1, Self.transitoire)
            case let .entier(n): sqlite3_bind_int64(s, i, n)
            case let .reel(d): sqlite3_bind_double(s, i, d)
            case let .blob(d): _ = d.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32(d.count), Self.transitoire) }
            case .nul: sqlite3_bind_null(s, i)
            }
        }
        return s
    }

    private func lireDirect(_ sql: String, _ v: [Valeur], _ ligne: (Ligne) -> Void) throws {
        let s = try preparer(sql, v)
        defer { sqlite3_finalize(s) }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: ligne(Ligne(s: s))
            case SQLITE_DONE: return
            default: throw erreur
            }
        }
    }

    func lire(_ sql: String, _ v: [Valeur] = [], _ ligne: (Ligne) -> Void) throws { try file.sync { try lireDirect(sql, v, ligne) } }
    func executer(_ sql: String, _ v: [Valeur] = []) throws { try file.sync { try lireDirect(sql, v) { _ in } } }

    /// Plusieurs écritures en une fois : toutes, ou aucune.
    func lot(_ l: [(String, [Valeur])]) throws {
        guard !l.isEmpty else { return }
        try file.sync {
            try direct("BEGIN IMMEDIATE")
            do {
                for (sql, v) in l { try lireDirect(sql, v) { _ in } }
                try direct("COMMIT")
            } catch {
                try? direct("ROLLBACK")
                throw error
            }
        }
    }

    func meta(_ cle: String) -> String? {
        var r: String?
        try? lire("SELECT valeur FROM meta WHERE cle = ?", [.texte(cle)]) { r = $0.texte(0) }
        return r
    }

    func poserMeta(_ cle: String, _ v: String?) { try? executer("INSERT OR REPLACE INTO meta VALUES(?, ?)", [.texte(cle), Valeur(v)]) }

    /// Copie propre de la base dans un autre fichier.
    func copier(vers u: URL) throws {
        try? FileManager.default.removeItem(at: u)
        try executer("VACUUM INTO ?", [.texte(u.path)])
    }
}

/// Où sont gardés les choix : ~/Library/Application Support/PhotoSort (ou un dossier temporaire en démonstration).
enum Stockage {
    static let demo = CommandLine.arguments.contains("--demo")
    static let dossier: URL = {
        let d = demo
            ? FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-demo-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoSort", isDirectory: true)
        if demo { try? FileManager.default.removeItem(at: d) }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let config = dossier.appendingPathComponent("config.json")
    static let copies = dossier.appendingPathComponent("Backups", isDirectory: true)

    static func lire<T: Decodable>(_ t: T.Type, _ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(t, from: d)
    }

    static func json<T: Encodable>(_ v: T?) -> String? {
        guard let v, let d = try? JSONEncoder().encode(v) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func deJson<T: Decodable>(_ t: T.Type, _ s: String?) -> T? { s.flatMap { try? JSONDecoder().decode(t, from: Data($0.utf8)) } }

    /// Les copies, de la plus récente à la plus ancienne.
    static func listeCopies(_ d: URL = copies) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "db" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Ouvre la base. Fichier abîmé : il est mis de côté et la copie la plus récente qui s'ouvre est reprise.
    static func ouvrir(dans d: URL = dossier) -> (base: Base, reprise: Bool) {
        let u = d.appendingPathComponent("photosort.db")
        if let b = try? Base(u) { return (b, false) }
        let ecart = d.appendingPathComponent("damaged-\(Int(Date().timeIntervalSince1970)).db")
        for s in ["", "-wal", "-shm"] { try? FileManager.default.moveItem(atPath: u.path + s, toPath: ecart.path + s) }
        for c in listeCopies(d.appendingPathComponent("Backups", isDirectory: true)) {
            try? FileManager.default.removeItem(at: u)
            try? FileManager.default.copyItem(at: c, to: u)
            if let b = try? Base(u) { return (b, true) }
        }
        try? FileManager.default.removeItem(at: u)
        if let b = try? Base(u) { return (b, true) }
        // disque plein ou dossier illisible : on travaille en mémoire plutôt que de ne pas s'ouvrir
        return (try! Base(URL(fileURLWithPath: ":memory:")), true)
    }

    /// Une copie par jour, les 14 dernières gardées.
    static func sauvegarder(_ b: Base, dans d: URL = copies) {
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let u = d.appendingPathComponent("photosort-\(f.string(from: Date())).db")
        guard !FileManager.default.fileExists(atPath: u.path) else { return }
        try? b.copier(vers: u)
        for x in listeCopies(d).dropFirst(14) { try? FileManager.default.removeItem(at: x) }
    }
}
