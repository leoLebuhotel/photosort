// The app's database (SQLite, which comes with macOS): choices, analysis, sizes, history.
// A single file, copied every day; if the file is damaged, the latest copy is restored.
import Foundation
import SQLite3

enum SQLValue {
    case text(String), int(Int64), real(Double), blob(Data), null
    init(_ s: String?) { self = s.map(SQLValue.text) ?? .null }
    init(_ d: Double?) { self = d.map(SQLValue.real) ?? .null }
}

struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A row being read. Only valid during the call.
struct Row {
    fileprivate let s: OpaquePointer
    func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func real(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func realOrNil(_ i: Int32) -> Double? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : real(i) }
    func blob(_ i: Int32) -> Data? {
        guard let p = sqlite3_column_blob(s, i) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
    }
}

/// Every operation goes through a single queue: it can be called from anywhere.
final class Database: @unchecked Sendable {
    /// nil: in memory, nothing is saved.
    let url: URL?
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "photosort.database", qos: .userInitiated)
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static let schema = """
    CREATE TABLE IF NOT EXISTS decision(id TEXT PRIMARY KEY, choice TEXT NOT NULL, setting TEXT, reason TEXT, reference TEXT, date REAL NOT NULL, absent REAL);
    CREATE TABLE IF NOT EXISTS sizes(id TEXT PRIMARY KEY, modified REAL NOT NULL, total INTEGER NOT NULL, live INTEGER NOT NULL, hidden_original INTEGER NOT NULL, raw INTEGER NOT NULL, jpeg INTEGER NOT NULL, signature TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS analysis(id TEXT PRIMARY KEY, signature TEXT, version INTEGER NOT NULL, side INTEGER NOT NULL, measures TEXT NOT NULL, vector BLOB);
    CREATE TABLE IF NOT EXISTS pair(a TEXT NOT NULL, b TEXT NOT NULL, sa TEXT, sb TEXT, score REAL NOT NULL, worst REAL NOT NULL, PRIMARY KEY(a, b));
    CREATE TABLE IF NOT EXISTS example(id TEXT PRIMARY KEY, deleted INTEGER NOT NULL, measures TEXT NOT NULL, vector BLOB NOT NULL);
    CREATE TABLE IF NOT EXISTS history(n INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, action TEXT NOT NULL, id TEXT NOT NULL, new_id TEXT, name TEXT, bytes_before INTEGER NOT NULL, bytes_after INTEGER NOT NULL, note TEXT);
    CREATE TABLE IF NOT EXISTS face(photo TEXT NOT NULL, rank INTEGER NOT NULL, x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL, quality REAL NOT NULL, vector BLOB NOT NULL, person TEXT, PRIMARY KEY(photo, rank));
    CREATE TABLE IF NOT EXISTS faces_seen(photo TEXT PRIMARY KEY, signature TEXT NOT NULL, model TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS person(id TEXT PRIMARY KEY, name TEXT, hidden INTEGER NOT NULL, centers BLOB NOT NULL);
    CREATE TABLE IF NOT EXISTS place(id TEXT PRIMARY KEY, latitude REAL NOT NULL, longitude REAL NOT NULL, city TEXT, country TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
    PRAGMA user_version = 2;
    """

    /// `backups`: where to put a copy if the file still has to be converted.
    init(_ url: URL?, backups: URL? = nil) throws {
        self.url = url
        guard sqlite3_open_v2(url?.path ?? ":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "?"
            sqlite3_close(db)
            throw DatabaseError(message: m)
        }
        sqlite3_busy_timeout(db, 5000)
        do {
            try exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
            var ok = false
            try query("PRAGMA quick_check(1)", []) { ok = $0.text(0) == "ok" }
            guard ok else { throw DatabaseError(message: "quick_check") }
            var isOld = false
            try query(Upgrade.isOld, []) { _ in isOld = true }
            if isOld { try upgrade(backups) }
            try exec(Self.schema)
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    private func upgrade(_ backups: URL?) throws {
        if let backups {
            try? FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let u = backups.appendingPathComponent("photosort-\(Storage.day)-before-update.db")
            if !FileManager.default.fileExists(atPath: u.path) {
                do { try query("VACUUM INTO ?", [.text(u.path)]) { _ in } } catch { try? FileManager.default.removeItem(at: u) }
            }
        }
        do {
            try exec("BEGIN IMMEDIATE")
            for t in Upgrade.tables {
                var exists = false
                try query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [.text(t.old)]) { _ in exists = true }
                guard exists else { continue }
                if t.old != t.new { try exec("ALTER TABLE \(t.old) RENAME TO \(t.new)") }
                for (old, new) in t.columns { try exec("ALTER TABLE \(t.new) RENAME COLUMN \(old) TO \(new)") }
            }
            try exec(Self.schema)
            for sql in Upgrade.values { try exec(sql) }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw UpgradeError()
        }
    }

    private var lastError: DatabaseError { DatabaseError(message: String(cString: sqlite3_errmsg(db))) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError }
    }

    private func prepare(_ sql: String, _ v: [SQLValue]) throws -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw lastError }
        for (k, x) in v.enumerated() {
            let i = Int32(k + 1)
            switch x {
            case let .text(t): sqlite3_bind_text(s, i, t, -1, Self.transient)
            case let .int(n): sqlite3_bind_int64(s, i, n)
            case let .real(d): sqlite3_bind_double(s, i, d)
            case let .blob(d): _ = d.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32(d.count), Self.transient) }
            case .null: sqlite3_bind_null(s, i)
            }
        }
        return s
    }

    private func query(_ sql: String, _ v: [SQLValue], _ row: (Row) -> Void) throws {
        let s = try prepare(sql, v)
        defer { sqlite3_finalize(s) }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: row(Row(s: s))
            case SQLITE_DONE: return
            default: throw lastError
            }
        }
    }

    func read(_ sql: String, _ v: [SQLValue] = [], _ row: (Row) -> Void) throws { try queue.sync { try query(sql, v, row) } }
    func run(_ sql: String, _ v: [SQLValue] = []) throws { try queue.sync { try query(sql, v) { _ in } } }

    /// Several writes at once: all of them, or none.
    func batch(_ l: [(String, [SQLValue])]) throws {
        guard !l.isEmpty else { return }
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                for (sql, v) in l { try query(sql, v) { _ in } }
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    func meta(_ key: String) -> String? {
        var r: String?
        try? read("SELECT value FROM meta WHERE key = ?", [.text(key)]) { r = $0.text(0) }
        return r
    }

    func setMeta(_ key: String, _ v: String?) { try? run("INSERT OR REPLACE INTO meta VALUES(?, ?)", [.text(key), SQLValue(v)]) }

    /// A clean copy of the database, in another file.
    func copy(to u: URL) throws {
        try? FileManager.default.removeItem(at: u)
        try run("VACUUM INTO ?", [.text(u.path)])
    }
}

/// Where the choices are kept: ~/Library/Application Support/PhotoSort (or a temporary folder in the demo).
enum Storage {
    static let demo = CommandLine.arguments.contains("--demo")
    static let folder: URL = {
        let d = demo
            ? FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-demo-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoSort", isDirectory: true)
        if demo { try? FileManager.default.removeItem(at: d) }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let config = folder.appendingPathComponent("config.json")
    static let copies = folder.appendingPathComponent("Backups", isDirectory: true)

    static func read<T: Decodable>(_ t: T.Type, _ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(t, from: d)
    }

    static func json<T: Encodable>(_ v: T?) -> String? {
        guard let v, let d = try? JSONEncoder().encode(v) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func fromJSON<T: Decodable>(_ t: T.Type, _ s: String?) -> T? { s.flatMap { try? JSONDecoder().decode(t, from: Data($0.utf8)) } }

    /// The backups, newest first.
    static func backupList(_ d: URL = copies) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "db" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    enum Opening { case asUsual, restored, notConverted }

    /// Opens the database. Damaged file: it is set aside and the newest backup that opens is restored.
    static func open(in d: URL = folder) -> (database: Database, how: Opening) {
        let u = d.appendingPathComponent("photosort.db")
        let backups = d.appendingPathComponent("Backups", isDirectory: true)
        // disk full or folder unreadable: work in memory rather than not open at all
        let inMemory = { try! Database(nil) }
        do { return (try Database(u, backups: backups), .asUsual) } catch is UpgradeError { return (inMemory(), .notConverted) } catch {}
        let aside = d.appendingPathComponent("damaged-\(Int(Date().timeIntervalSince1970)).db")
        for s in ["", "-wal", "-shm"] { try? FileManager.default.moveItem(atPath: u.path + s, toPath: aside.path + s) }
        for c in backupList(backups) {
            try? FileManager.default.removeItem(at: u)
            try? FileManager.default.copyItem(at: c, to: u)
            if let b = try? Database(u) { return (b, .restored) }
        }
        try? FileManager.default.removeItem(at: u)
        if let b = try? Database(u) { return (b, .restored) }
        return (inMemory(), .restored)
    }

    /// Today, for file names.
    static var day: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// One backup a day, the last 14 are kept.
    static func backUp(_ b: Database, in d: URL = copies) {
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let u = d.appendingPathComponent("photosort-\(day).db")
        guard b.url != nil, !FileManager.default.fileExists(atPath: u.path) else { return }
        try? b.copy(to: u)
        for x in backupList(d).dropFirst(14) { try? FileManager.default.removeItem(at: x) }
    }
}
