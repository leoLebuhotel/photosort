// The rules that matter: no choice lost, never the last copy, nothing silently lost when compressing.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MapKit
import Photos
import SQLite3

setvbuf(stdout, nil, _IONBF, 0)
nonisolated(unsafe) var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { failures += 1 }; print(ok ? "  ok   \(what)" : "  FAIL \(what)") }
func title(_ t: String) { print("\n\(t)") }
let D = FileManager.default.temporaryDirectory.appendingPathComponent("tests-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: D, withIntermediateDirectories: true)

func featurePrint(_ x: [Int: Float]) -> [Float] {
    var v = [Float](repeating: 0, count: Grouping.dimension)
    for (k, y) in x { v[k] = y }
    let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
    return v.map { $0 / n }
}

/// The choices: saving, undoing, grouping, suggesting, deleting.
@MainActor func checkChoices() async throws {
    title("Absent choices")
    let t0 = Date(), old = t0.addingTimeInterval(-40 * 86400), recent = t0.addingTimeInterval(-5 * 86400)
    check(Presence.toForget(missing: ["a": old, "b": recent], total: 100, fullAccess: true) == ["a"], "forgotten only after 30 days of absence")
    check(Presence.toForget(missing: ["a": old], total: 100, fullAccess: false).isEmpty, "limited access: nothing is forgotten")
    check(Presence.toForget(missing: Dictionary(uniqueKeysWithValues: (0..<60).map { ("\($0)", old) }), total: 100, fullAccess: true).isEmpty, "another library (many absent): nothing is forgotten")

    title("Database and backups")
    let d = D.appendingPathComponent("database", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    do {
        let (b, how) = Storage.open(in: d)
        check(how == .asUsual, "first opening")
        try b.run("INSERT INTO decision(id, choice, date) VALUES('x', 'keep', 1)")
        Storage.backUp(b, in: d.appendingPathComponent("Backups"))
        check((try? b.batch([("INSERT INTO decision(id, choice, date) VALUES('y', 'keep', 1)", []), ("INSERT INTO nothing VALUES(1)", [])])) == nil, "a failed write is reported")
        var n = 0
        try b.read("SELECT COUNT(*) FROM decision") { n = Int($0.int(0)) }
        check(n == 1, "… and nothing is half written")
    }
    for s in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: d.appendingPathComponent("photosort.db").path + s) }
    try Data(repeating: 7, count: 50_000).write(to: d.appendingPathComponent("photosort.db"))
    let (b2, how) = Storage.open(in: d)
    var savedChoice: String?
    try b2.read("SELECT choice FROM decision WHERE id = 'x'") { savedChoice = $0.text(0) }
    check(how == .restored && savedChoice == "keep", "damaged file: the latest backup is restored")
    check(try FileManager.default.contentsOfDirectory(atPath: d.path).contains { $0.hasPrefix("damaged-") }, "the damaged file is set aside, not erased")

    title("Files from before version 3.2")
    let e = D.appendingPathComponent("old", isDirectory: true), oldFile = e.appendingPathComponent("photosort.db")
    try FileManager.default.createDirectory(at: e, withIntermediateDirectories: true)
    func makeOld(_ more: String = "") {
        var db: OpaquePointer?
        sqlite3_open(oldFile.path, &db)
        sqlite3_exec(db, """
        CREATE TABLE decision(id TEXT PRIMARY KEY, choix TEXT NOT NULL, reglage TEXT, raison TEXT, reference TEXT, date REAL NOT NULL, absent REAL);
        CREATE TABLE fiche(id TEXT PRIMARY KEY, modif REAL NOT NULL, total INTEGER NOT NULL, live INTEGER NOT NULL, cache INTEGER NOT NULL, raw INTEGER NOT NULL, jpeg INTEGER NOT NULL, signature TEXT NOT NULL);
        CREATE TABLE analyse(id TEXT PRIMARY KEY, signature TEXT, version INTEGER NOT NULL, cote INTEGER NOT NULL, mesures TEXT NOT NULL, vecteur BLOB);
        CREATE TABLE journal(n INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, action TEXT NOT NULL, id TEXT NOT NULL, nouveau TEXT, nom TEXT, avant INTEGER NOT NULL, apres INTEGER NOT NULL, note TEXT);
        CREATE TABLE meta(cle TEXT PRIMARY KEY, valeur TEXT);
        INSERT INTO decision VALUES('a', 'garder', NULL, NULL, NULL, 1, NULL), ('b', 'jeter', NULL, 'semblable', 'a', 2, NULL),
          ('c', 'compresser', '{"qualite":70,"cote":1920,"sansLive":true}', NULL, NULL, 3, 9), ('d', 'compresser', '{"qualite":100,"cote":0,"garde":"raw"}', NULL, NULL, 4, NULL);
        INSERT INTO fiche VALUES('a', 5, 10, 1, 2, 3, 4, 's');
        INSERT INTO analyse VALUES('a', 's', 3, 1600, '{"n":12.5,"l":0.4,"u":true,"t":3,"b":0,"v":[{"x":0.1,"y":0.2,"l":0.3,"h":0.4,"q":0.5}],"s":{"sky":0.9}}', x'0000803F');
        INSERT INTO journal(date, action, id, nom, avant, apres, note) VALUES(1, 'supprimer', 'z', 'IMG.HEIC', 9, 0, 'floue');
        INSERT INTO meta VALUES('albumsRecents', '["x"]'), ('prets', '[{"id":"c","fichier":"file:///tmp/f","nom":"a \\"nom\\": b","video":false,"avant":9,"apres":4,"signature":"s","reglage":{"qualite":70,"cote":1920,"sansLive":true}}]');
        PRAGMA user_version = 1; \(more)
        """, nil, nil, nil)
        sqlite3_close(db)
    }
    makeOld()
    do {
        let (o, how) = Storage.open(in: e)
        var l: [String: Decision] = [:], m: Measures?, file: FileSizes?
        try o.read("SELECT id, choice, setting, reason, reference FROM decision") { l[$0.text(0)!] = Decision(choice: Choice(rawValue: $0.text(1)!)!, setting: Storage.fromJSON(CompressionSetting.self, $0.text(2)), reason: $0.text(3).flatMap(Reason.init(rawValue:)), reference: $0.text(4)) }
        check(how == .asUsual && l["a"]?.choice == .keep && l["b"]?.choice == .delete && l["b"]?.reason == .similar && l["b"]?.reference == "a", "every choice is still there, with its reason")
        check(l["c"]?.setting == CompressionSetting(quality: 70, maxSide: 1920, removesMotion: true) && l["d"]?.setting == .only(.raw), "… and its compression setting")
        try o.read("SELECT measures FROM analysis") { m = Storage.fromJSON(Measures.self, $0.text(0)) }
        try o.read("SELECT total, live, hidden_original, raw, jpeg, signature FROM sizes") { file = FileSizes(total: $0.int(0), live: $0.int(1), hiddenOriginal: $0.int(2), raw: $0.int(3), jpeg: $0.int(4), signature: $0.text(5)!) }
        check(m?.sharpness == 12.5 && m?.isUtility == true && m?.faces.first?.w == 0.3 && m?.topics["sky"] == 0.9 && file == FileSizes(total: 10, live: 1, hiddenOriginal: 2, raw: 3, jpeg: 4, signature: "s"), "the analysis and the sizes don't have to be done again")
        let ready = Storage.fromJSON([PreparedItem].self, o.meta("readyItems"))?.first
        check(ready?.setting == l["c"]?.setting && ready?.after == 4 && ready?.name == "a \"nom\": b" && o.meta("recentAlbums") == #"["x"]"#, "prepared versions and recent albums follow")
        var past: [String] = []
        try o.read("SELECT action, name, bytes_before, note FROM history") { past = [$0.text(0)!, $0.text(1)!, "\($0.int(2))", $0.text(3)!] }
        check(past == ["delete", "IMG.HEIC", "9", "blurry"], "so does the history")
        check(Storage.backupList(e.appendingPathComponent("Backups")).count == 1, "a copy from before is kept with the backups")
    }
    check(Storage.open(in: e).how == .asUsual && Storage.backupList(e.appendingPathComponent("Backups")).count == 1, "converted only once")
    for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: oldFile.path + s) }
    makeOld("CREATE TABLE sizes(x);")       // in the way: the conversion fails halfway
    let stuck = Storage.open(in: e)
    var intact = 0
    var again: OpaquePointer?, row: OpaquePointer?
    sqlite3_open(oldFile.path, &again); sqlite3_prepare_v2(again, "SELECT COUNT(choix) FROM decision", -1, &row, nil)
    if sqlite3_step(row) == SQLITE_ROW { intact = Int(sqlite3_column_int(row, 0)) }
    sqlite3_finalize(row); sqlite3_close(again)
    check(stuck.how == .notConverted && stuck.database.url == nil && intact == 4, "if the conversion fails, the old file stays as it was")
    let prefs = UserDefaults(suiteName: "photosort-tests-\(ProcessInfo.processInfo.processIdentifier)")!
    prefs.set(#"{"ordre":"hasard","media":"tout","sansFavoris":true,"horsAlbum":false,"tailleMin":5,"visages":"aucun"}"#, forKey: "filtre")
    prefs.set("x", forKey: "touche.favori"); prefs.set("aucun", forKey: "objectif"); prefs.set(true, forKey: "suggestionsUneAUne")
    Upgrade.settings(prefs)
    check(Storage.fromJSON(Filter.self, prefs.string(forKey: "filter")) == Filter(order: .shuffled, hidesFavorites: true, minSize: 5, faces: .noOne), "the filter is still set")
    check(prefs.string(forKey: "key.favorite") == "x" && prefs.string(forKey: "goal") == Goal.noGoal.rawValue && prefs.bool(forKey: "suggestionsOneByOne") && prefs.object(forKey: "filtre") == nil, "so are the keys and the other settings")
    prefs.removePersistentDomain(forName: "photosort-tests-\(ProcessInfo.processInfo.processIdentifier)")

    title("Similar photos decided together")
    var draft = SimilarDraft(mainID: "b", ids: ["a", "b", "c", "d"], best: "c", previous: ["d": Decision(choice: .compress)])
    let all: Set<String> = ["a", "b", "c", "d"]
    check(draft.ids == ["b", "a", "c", "d"], "the main photo comes first, only once")
    check(draft.decisions(present: all).values.allSatisfy { $0.choice != .delete }, "without touching anything, nothing is deleted")
    draft.mark("b", .delete)
    var dl = draft.decisions(present: all)
    check(dl["b"]?.choice == .delete && dl["a"]?.choice == .keep, "the main photo can be deleted and a similar one kept")
    check(dl["b"]?.reference == "c" && dl["b"]?.reason == .similar, "the deleted one remembers the best of those that stay")
    check(dl["d"] == nil, "an earlier choice that didn't change isn't written again")
    check(draft.decisions(present: ["a", "b"])["b"]?.reference == "a", "never a missing photo as the copy that stays")
    draft.markAll(.delete)
    dl = draft.decisions(present: all, reason: .blurry)
    check(dl.count == 4 && dl.values.allSatisfy { $0.choice == .delete && $0.reference == nil }, "all deleted: none claims that one stays")
    check(dl["b"]?.reason == .blurry && dl["a"]?.reason == nil, "… and the reason of the suggestion only applies to the main one")
    draft.undo(); draft.undo()
    check(draft.choice("b") == .keep && draft.choice("d") == .compress && !draft.canUndo, "each choice in the group can be undone")
    draft.openID = "c"; draft.advance()
    check(draft.openID == "d", "in full: moves on to the next one of the group")
    draft.advance()
    check(draft.openID == nil, "… then back to the grid")
    var lg = SimilarDraft(mainID: "b", ids: ["a", "b", "c"])
    check(lg.openID == "b" && lg.isPristine, "the group opens one by one, on the main photo")
    lg.advance(); lg.openID = nil
    check(lg.resumeID == "a" && !lg.isPristine, "from the grid, back to the photo that was open")
    lg.openID = "c"; lg.advance()
    check(lg.openID == nil && lg.resumeID == "b", "all seen: start again from the first")
    lg = SimilarDraft(mainID: "b", ids: ["a", "b", "c"])
    lg.mark("b", .delete); lg.advance()
    check(!lg.isPristine, "a choice was made: Esc shows the grid instead of losing it")
    check(SimilarDraft(mainID: "b", ids: ["a"], grid: true).openID == nil, "the group can open as a grid")

    title("Videos")
    let movieA = DemoAsset.make(9001, seed: 1, variant: 0, date: t0, video: true, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    let movieB = DemoAsset.make(9002, seed: 2, variant: 0, date: t0, video: true, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    func emptyMovie() -> AVPlayerItem { AVPlayerItem(asset: AVMutableComposition()) }
    let lv = VideoPlayback(), va = UUID(), vb = UUID(), k1 = VideoPlayback.key(movieA), k2 = VideoPlayback.key(movieB)
    lv.load(movieA, viewID: va); lv.receive(emptyMovie(), k1, duration: 5)
    let firstPlayer = lv.player
    lv.load(movieB, viewID: vb); lv.leave(va); lv.receive(emptyMovie(), k2, duration: 5)
    check(firstPlayer != nil && lv.player != nil && lv.player !== firstPlayer, "the video that leaves doesn't stop the next one")
    lv.load(movieA, viewID: va); lv.leave(vb)
    check(lv.player === firstPlayer && lv.viewID == va, "going back restarts the video right away, without loading it again")
    lv.receive(emptyMovie(), "other", duration: 5)
    check(lv.player === firstPlayer, "a late answer doesn't replace the video on screen")
    lv.leave(va)
    check(lv.player == nil, "… and it stops when leaving it")
    let lp = VideoPlayback()
    lp.prepare([movieA]); lp.receive(emptyMovie(), k1, duration: 5)
    check(lp.player == nil, "a video prepared early doesn't play")
    lp.load(movieA, viewID: va)
    check(lp.player != nil, "… and starts as soon as it is shown")

    title("Freed space and library size")
    let freshLib = Library()
    for _ in 0..<200 where !freshLib.isLoaded || freshLib.measuring != nil || (freshLib.librarySize?.total ?? 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
    let sum = freshLib.allIDs.compactMap { freshLib.asset($0) }.reduce(Int64(0)) { $0 + freshLib.size($1) }
    check(freshLib.librarySize?.total == sum && freshLib.librarySize?.sorted == 0 && sum > 0, "the total size is the sum of every item")
    let movies = freshLib.allIDs.compactMap { freshLib.asset($0) }.filter { $0.mediaType == .video }, light = CompressionSetting(quality: 60, maxSide: 1920)
    freshLib.decide(movies[0].localIdentifier, Decision(choice: .delete))
    let deletedBytes = freshLib.pending.space
    freshLib.decide(movies[1].localIdentifier, Decision(choice: .compress, setting: light))
    check(deletedBytes == freshLib.size(movies[0]) && freshLib.pending.space == deletedBytes + freshLib.size(movies[1]) - Compressor.estimate(movies[1], light, freshLib.sizes(movies[1])) && freshLib.pending.gain > 0, "the space to free counts deletions and compression")
    freshLib.decide(movies[2].localIdentifier, Decision(choice: .keep))
    check(freshLib.librarySize?.sorted == movies.prefix(3).reduce(Int64(0)) { $0 + freshLib.size($1) }, "the sorted share follows each choice")
    for _ in 0..<3 { freshLib.undo() }
    check(freshLib.decisions.isEmpty && freshLib.pending.space == 0 && freshLib.librarySize?.sorted == 0, "undoing everything goes back to zero")

    title("Already kept")
    let some = Array(freshLib.allIDs.prefix(5))
    freshLib.decide(Dictionary(uniqueKeysWithValues: some.map { ($0, Decision?.some(Decision(choice: .keep))) }))
    check(freshLib.queue(.kept, Filter()) == some && freshLib.queue(.kept, Filter(order: .oldest)) == some.reversed(), "the page shows what was kept, in the chosen order")
    freshLib.decide([some[0]: Decision(choice: .delete), some[1]: Decision(choice: .delete), some[2]: Decision?.none])
    check(freshLib.queue(.kept, Filter()) == Array(some[3...]) && freshLib.pending.toDelete == 2 && freshLib.choice(some[2]) == nil, "several decisions changed at once leave it")
    freshLib.undo()
    check(freshLib.queue(.kept, Filter()) == some, "… and a single undo brings them all back")
    let three = some.prefix(3).compactMap { freshLib.asset($0) }
    try await freshLib.setFavorite(three, true)
    check(three.allSatisfy(freshLib.isFavorite) && freshLib.queue(.kept, Filter(hidesFavorites: true)).allSatisfy { !some.prefix(3).contains($0) }, "several favorites at once")
    try await freshLib.setFavorite(three, false)
    check(!three.contains(where: freshLib.isFavorite), "… and removed the same way")
    freshLib.undo()

    title("Hidden motions")
    let everything = freshLib.allIDs.compactMap { freshLib.asset($0) }, hiding = everything.filter(freshLib.hidesMotion)
    check(hiding.count == 1 && !hiding[0].mediaSubtypes.contains(.photoLive) && Compressor.estimate(hiding[0], .still, freshLib.sizes(hiding[0])) == freshLib.size(hiding[0]) - freshLib.sizes(hiding[0]).live, "a photo that isn't Live anymore but still holds its motion is found, with what it frees")
    check(freshLib.leftBehind(everything).isEmpty, "… it may have been turned off on purpose: not selected")
    freshLib.record([("INSERT INTO history(date, action, id, new_id, name, bytes_before, bytes_after) VALUES(1, 'compress', 'old', ?, 'x', 2, 1)", [.text(hiding[0].id)])])
    check(freshLib.leftBehind(everything) == hiding, "… made still by Photo Sort: selected with the others")
    // Photos doesn't say that these files changed: the sizes saved by an earlier version are measured again
    try freshLib.database.run("UPDATE sizes SET total = 1 WHERE id = ?", [.text(hiding[0].id)])
    freshLib.database.setMeta("sizesVersion", nil)
    let reopened = Library()
    for _ in 0..<200 where !reopened.isLoaded || reopened.measuring != nil || reopened.database.meta("sizesVersion") != "2" { try await Task.sleep(for: .milliseconds(20)) }
    check(reopened.size(hiding[0]) == freshLib.size(hiding[0]) && reopened.database.meta("sizesVersion") == "2", "sizes from an earlier version are measured again, and it is noted once done")
    try freshLib.database.run("DELETE FROM history")

    title("Live Photo: removing the motion")
    var lf = SimilarDraft(mainID: "a", ids: ["b", "c", "d"], previous: ["d": Decision(choice: .compress, setting: .still)])
    let four: Set<String> = ["a", "b", "c", "d"]
    check(lf.choice("d") == .keep && lf.stills == ["d"] && lf.decisions(present: four)["d"] == nil, "already still: shown as kept without motion, not written again")
    lf.toggleStill("a")
    check(lf.decisions(present: four)["a"]?.setting == .still, "kept without motion: the picture stays untouched")
    lf.mark("a", .compress, setting: CompressionSetting(quality: 70, maxSide: 0, removesMotion: true))
    lf.toggleStill("a")
    check(lf.decisions(present: four)["a"]?.setting == CompressionSetting(quality: 70, maxSide: 0), "compressed: the motion can be put back without changing the quality")
    lf.toggleStill("a")
    check(lf.decisions(present: four)["a"]?.setting == CompressionSetting(quality: 70, maxSide: 0, removesMotion: true), "… and removed the same way")
    lf.mark("a", .delete)
    check(lf.decisions(present: four)["a"]?.choice == .delete, "deleted: deleted, with or without motion")
    lf.mark("b", .compress, setting: .only(.jpeg)); lf.toggleStill("b")
    check(lf.decisions(present: four)["b"]?.setting == .only(.jpeg), "JPEG only: the setting doesn't change")
    lf.toggleStill("d")
    check(lf.decisions(present: four)["d"]?.choice == .keep, "put back on a still photo: simply kept, and so is the hidden original of an edit")
    lf.undo()
    check(lf.stills.contains("d"), "removing the motion can be undone too")

    var ld = SimilarDraft(mainID: "a", ids: ["b"])
    ld.mark("a", .compress, setting: CompressionSetting(quality: 70, maxSide: 0, removesMotion: true)); ld.mark("a", .keep)
    check(ld.decisions(present: four)["a"]?.choice == .keep, "compressed without motion, then kept after all: the motion stays")
    ld.undo()
    check(ld.decisions(present: four)["a"]?.setting?.removesMotion == true && ld.stills == ["a"], "… and undo brings the compression back, without motion")
    ld = SimilarDraft(mainID: "a", ids: ["b"]); ld.toggleStill("a")
    ld.mark("a", .compress, setting: CompressionSetting(quality: 70, maxSide: 0, removesMotion: true)); ld.mark("a", .keep)
    check(ld.decisions(present: four)["a"]?.setting == .still, "motion removed by hand first: it still goes away when kept")

    title("Trimming: the choice")
    let part = Trim(start: 2, end: 5, share: 0.25), cutOnly = CompressionSetting.trimmed(part), cutAndSmaller = light.with(trim: part)
    check(Storage.fromJSON(CompressionSetting.self, #"{"quality":70,"maxSide":1920,"removesMotion":true}"#) == CompressionSetting(quality: 70, maxSide: 1920, removesMotion: true) && Storage.fromJSON(CompressionSetting.self, Storage.json(cutAndSmaller)) == cutAndSmaller, "a setting saved before trimming existed can still be read, and a new one is read back the same")
    check(cutOnly.isOnlyTrimmed && !cutAndSmaller.isOnlyTrimmed && cutAndSmaller.with(trim: nil) == light, "only trimmed, or trimmed and compressed")
    let film = movies[0], fs = freshLib.sizes(film), whole = Compressor.estimate(film, light, fs)
    check(Compressor.estimate(film, cutOnly, fs) == Int64(Double(fs.total - fs.hiddenOriginal) * 0.25), "the size follows the part that is kept")
    let both = Compressor.estimate(film, light.with(trim: Trim(start: 0, end: film.duration / 2, share: 0.5)), fs)
    check(abs(Double(both) / Double(whole) - 0.5) < 0.02 && Compressor.estimate(film, cutAndSmaller, fs) <= Compressor.estimate(film, cutOnly, fs), "… with a compression too, and never more than without it")
    let livePhoto = freshLib.allIDs.compactMap { freshLib.asset($0) }.first { freshLib.sizes($0).live > 0 && freshLib.sizes($0).raw == 0 && !$0.hasAdjustments && $0.mediaSubtypes.contains(.photoLive) }!, ls = freshLib.sizes(livePhoto)
    check(!Compressor.canTrim(livePhoto) && Compressor.canTrim(film), "only videos can be trimmed, not Live Photos")
    let special = [PHAssetMediaSubtype.videoHighFrameRate, .videoCinematic, .spatialMedia].map { DemoAsset.make(1, seed: 3, variant: 0, date: t0, video: true, portrait: false, subtypes: $0, favorite: false, sizes: fs) }
    check(special.allSatisfy { !Compressor.canTrim($0) }, "slo-mo, cinematic and spatial videos can't be trimmed")
    check(Compressor.losses(film, cutOnly, fs).contains { $0.contains(Format.duration(film.duration)) } && !Compressor.losses(film, light, fs).contains { $0.contains(Format.duration(film.duration)) }, "what is cut is said before confirming")
    freshLib.decide(film.localIdentifier, Decision(choice: .compress, setting: cutOnly))
    check(freshLib.pending.gain == freshLib.size(film) - Compressor.estimate(film, cutOnly, fs) && freshLib.toCompress.map(\.id) == [film.id], "it waits in Review with what it frees")
    let ready = PreparedItem(id: film.id, file: D, motion: nil, name: "x", video: true, before: 10, after: 5, signature: "s", setting: cutOnly)
    check(CompressionJob.isStillValid(ready, present: true, decision: freshLib.decisions[film.id], signature: "s") && !CompressionJob.isStillValid(ready, present: true, decision: Decision(choice: .compress, setting: .trimmed(Trim(start: 2, end: 6, share: 0.3))), signature: "s"), "another cut since: the prepared version is refused")
    freshLib.undo()
    check(freshLib.decisions.isEmpty && freshLib.pending.gain == 0, "undo brings everything back")
    var lt = SimilarDraft(mainID: "a", ids: ["b", "c"], previous: ["c": Decision(choice: .compress, setting: cutOnly)], trims: ["a": part])
    check(lt.choice("c") == .keep && lt.trims["c"] == part && lt.decisions(present: four)["c"] == nil, "in a group, already trimmed: shown as kept, not written again")
    check(lt.decisions(present: four)["a"]?.setting == cutOnly && lt.decisions(present: four)["b"]?.choice == .keep, "trimmed then kept: only what was cut goes away")
    lt.mark("a", .compress, setting: CompressionSetting(quality: 70, maxSide: 0, trim: part))
    check(lt.decisions(present: four)["a"]?.setting == CompressionSetting(quality: 70, maxSide: 0, trim: part), "… compressed: both")
    lt.mark("a", .delete)
    check(lt.decisions(present: four)["a"]?.choice == .delete && lt.decisions(present: four)["a"]?.setting == nil, "… deleted: deleted")
    let loop = VideoPlayback()
    loop.load(movieA, viewID: va, trim: part); loop.receive(emptyMovie(), k1, duration: 9)
    check(loop.elapsed == 2 && loop.player?.currentItem?.forwardPlaybackEndTime.seconds == 5, "only the part that is kept plays")
    loop.trim = Trim(start: 3, end: 4, share: 0.1)
    check(loop.elapsed == 3 && loop.player?.currentItem?.forwardPlaybackEndTime.seconds == 4, "… and it follows the handles")
    loop.scrub(3.9)
    let isStill = loop.isScrubbing && loop.player?.rate == 0 && loop.elapsed == 3.9
    loop.endScrub()
    check(isStill && !loop.isScrubbing && loop.elapsed == 3 && !loop.isPaused, "a handle being moved shows its picture; released, it plays from the start")
    loop.load(movieB, viewID: va)
    check(loop.trim == nil && !loop.isScrubbing, "the next video is whole")
    loop.close()

    title("Another key photo: the choice")
    let newKey = CompressionSetting.key(1.25, still: false), newStill = CompressionSetting.key(1.25, still: true)
    check(Storage.fromJSON(CompressionSetting.self, Storage.json(newStill)) == newStill && Storage.fromJSON(CompressionSetting.self, #"{"quality":100,"maxSide":0,"untouched":true}"#)?.keyTime == nil, "read back the same, and absent from an older setting")
    check(CompressionSetting.kept(still: true, trim: nil, keyTime: 1.25) == newStill && CompressionSetting.kept(still: true, trim: nil, keyTime: nil) == .still && CompressionSetting.kept(still: false, trim: part, keyTime: nil) == cutOnly && CompressionSetting.kept(still: false, trim: nil, keyTime: nil) == nil, "kept: with another picture, without its motion, trimmed, or as it is")
    check(Compressor.estimate(livePhoto, newKey, ls) - Compressor.estimate(livePhoto, newStill, ls) == ls.live && Compressor.estimate(livePhoto, newStill, ls) <= Compressor.keyPhotoBytes, "the size counts the motion only if it stays")
    check(Compressor.losses(livePhoto, newKey, ls).contains { $0.contains(Format.pixels(livePhoto.pixelWidth, livePhoto.pixelHeight)) } && Compressor.losses(livePhoto, newStill, ls).count == Compressor.losses(livePhoto, newKey, ls).count + 1, "the size that is lost is said before confirming, and so is the motion")
    check(Compressor.losses(livePhoto, newKey, ls, newSize: "1440 × 1920").first.map { $0.contains("1440 × 1920") && $0.contains(Format.pixels(livePhoto.pixelWidth, livePhoto.pixelHeight)) } == true && Compressor.losses(livePhoto, .still, ls).allSatisfy { !$0.contains(Format.pixels(livePhoto.pixelWidth, livePhoto.pixelHeight)) }, "… first of all, with both sizes once it is ready")
    let demoPhotos = freshLib.allIDs.compactMap { freshLib.asset($0) }
    check(Compressor.canChooseKeyPhoto(livePhoto, ls) && !Compressor.canChooseKeyPhoto(film, fs) && demoPhotos.allSatisfy { !Compressor.canChooseKeyPhoto($0, freshLib.sizes($0)) || ($0.mediaSubtypes.contains(.photoLive) && !$0.hasAdjustments && freshLib.sizes($0).raw == 0) }, "only for a Live Photo that wasn't edited, without a RAW")
    var lk = SimilarDraft(mainID: "a", ids: ["b", "c"], previous: ["c": Decision(choice: .compress, setting: newStill)], keyTimes: ["a": 1.25])
    check(lk.choice("c") == .keep && lk.keyTimes["c"] == 1.25 && lk.stills == ["c"] && lk.decisions(present: four)["c"] == nil, "in a group, already chosen: shown as kept, not written again")
    check(lk.decisions(present: four)["a"]?.setting == newKey && lk.decisions(present: four)["b"]?.choice == .keep, "chosen then kept: the picture changes, the motion stays")
    lk.toggleStill("a")
    check(lk.decisions(present: four)["a"]?.setting == newStill, "… then its motion removed: the chosen picture alone")
    lk.mark("a", .delete); lk.undo(); lk.undo()
    check(lk.decisions(present: four)["a"]?.setting == newKey, "… and undo goes back one step at a time")
    lk.keyTimes["a"] = nil
    check(lk.decisions(present: four)["a"]?.setting == nil && lk.decisions(present: four)["a"]?.choice == .keep, "back to the original picture: nothing changes")

    title("L key")
    let ap = LivePress()
    var shortPresses = 0
    ap.handle(.down) { shortPresses += 1 }; ap.handle(.up) { shortPresses += 1 }
    check(shortPresses == 1 && !ap.isPlaying, "short press: removes the motion without playing it")
    ap.handle(.down) { shortPresses += 1 }; ap.handle(.repeat) { shortPresses += 1 }
    try await Task.sleep(for: .milliseconds(600))
    let wasPlaying = ap.isPlaying
    ap.handle(.up) { shortPresses += 1 }
    check(wasPlaying && !ap.isPlaying && shortPresses == 1, "held: it plays until the key is released, and nothing is removed")
    ap.handle(.down) { shortPresses += 1 }; ap.stop()
    try await Task.sleep(for: .milliseconds(600))
    ap.handle(.up) { shortPresses += 1 }
    check(!ap.isPlaying && shortPresses == 1, "photo changed or app left while pressing: everything stops")

    title("People")
    // five made-up people, thirty faces each, noise similar to real faces (0.15 between two photos of the same person)
    var rng = SeededGenerator(42)
    func face(_ who: Int, _ photo: String, _ noise: Float = 0.42) -> SeenFace {
        var g = SeededGenerator(UInt64(who) &* 7_919 &+ 17)
        let v = (0..<FaceRecognition.dimension).map { _ in Float.random(in: -1...1, using: &g) + Float.random(in: -noise...noise, using: &rng) }
        return SeenFace(photo: photo, box: FaceBox(x: 0.5, y: 0.5, w: 0.2, h: 0.2, quality: Double.random(in: 0.3...0.7, using: &rng)), vector: FaceRecognition.normalized(v))
    }
    let crowd = (0..<150).map { face($0 % 5, "ph\($0 / 2)") }
    let (fr, fp) = FaceRecognition.rebuild(crowd, pinned: [])
    func groups(_ l: [SeenFace]) -> Set<Set<Int>> { Set(Dictionary(grouping: l.indices.filter { l[$0].person != nil }, by: { l[$0].person! }).values.map(Set.init)) }
    check(fp.count == 5 && groups(fr) == Set((0..<5).map { q in Set((0..<150).filter { $0 % 5 == q }) }), "five people found, without mixing them up")
    let same = FaceRecognition.merge([face(1, "x"), face(1, "x"), face(1, "y"), face(1, "z")], known: [])
    check(Set(same.faces.filter { $0.photo == "x" }.compactMap(\.person)).count == same.faces.filter { $0.photo == "x" && $0.person != nil }.count, "never the same person twice on a photo")
    let (plus, pp) = FaceRecognition.extend(fr + [face(2, "new"), face(9, "stranger")], known: fp)
    check(zip(plus, fr).allSatisfy { $0.person == $1.person } && plus[150].person == fr[2].person && plus[151].person == nil && pp.count == 5, "one more photo joins the right person, a stranger stays alone")
    let rebuilt = FaceRecognition.rebuild(fr, pinned: [])
    check(Set(rebuilt.people.map(\.id)) == Set(fp.map(\.id)), "starting over keeps the same people")
    let ids5 = Array(fp.map(\.id).prefix(1))
    let kept = FaceRecognition.rebuild(fr, pinned: fp.filter { ids5.contains($0.id) })
    check(kept.people.contains { $0.id == ids5[0] && $0.centers == fp.first { $0.id == ids5[0] }!.centers }, "a named person isn't drawn again")
    check(Storage.fromJSON(Filter.self, #"{"media":"photos","order":"newest","notInAlbum":true,"hidesFavorites":false,"minSize":0}"#)?.notInAlbum == true, "a filter saved by an older version can still be read")
    check([0, 1, 2, 3, 9].map { n in FaceCount.allCases.filter { $0.accepts(n) }.count } == [1, 1, 1, 1, 1], "each number of faces fits in a single category")

    title("Similar photos")
    // A looks like B, B like C, but A doesn't look like C: the old version put them together and suggested deleting C
    let ch = (0..<8).map { k in Point(id: "c\(k)", date: Double(k) * 20, vector: featurePrint([k: 1, k + 1: 1])) }
    let gc = Grouping.similar(ch)
    check(gc.allSatisfy { g in g.removable.allSatisfy { x in Grouping.distance(ch.first { $0.id == x }!.vector, ch.first { $0.id == g.best }!.vector) < Grouping.maxDistance } }, "never suggested if it doesn't look like the one that stays")
    check(!gc.contains { $0.ids.contains("c0") && $0.ids.contains("c7") }, "no chain reaction")
    let burst = (0..<30).map { k in Point(id: "r\(k)", date: Double(k), vector: featurePrint([0: 1, 1 + k: 0.1]), score: k == 17 ? 2 : 1) }
    let gr = Grouping.similar(burst)
    check(gr.allSatisfy { $0.ids.count <= Grouping.maximum } && gr.reduce(0) { $0 + $1.ids.count } == 30, "a large group is split without losing a photo")
    check(gr.contains { $0.best == "r17" }, "the one with the best score is recommended")
    var fav = burst[0..<5].map { $0 }; fav[2].isPreferred = true; fav[4].score = 9
    check(Grouping.similar(fav).first?.best == "r2", "a favorite comes before anything else")
    var withFaces = burst[0..<3].map { $0 }; withFaces[0].faces = 4; withFaces[1].faces = 4; withFaces[2].faces = 1; withFaces[2].score = 9
    check(Grouping.similar(withFaces).first?.best != "r2", "not the one where someone is missing")
    check(Grouping.similar([burst[0], Point(id: "late", date: 700, vector: burst[1].vector)]).isEmpty, "more than 10 minutes apart: not a group")

    title("Duplicates")
    let a = DemoAsset.make(1, seed: 3, variant: 0, date: Date(), video: false, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    let b = DemoAsset.make(2, seed: 3, variant: 1, date: Date(), video: false, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    check(DuplicateProof.isSure(DuplicateProof.compare(a.image(2000)!, a.image(1100)!)), "the same picture, smaller: a duplicate")
    check(!DuplicateProof.isSure(DuplicateProof.compare(a.image(2000)!, b.image(2000)!)), "the next photo of the burst: not a duplicate")
    let g = CGContext(data: nil, width: 2000, height: 1500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    g.draw(a.image(2000)!, in: CGRect(x: 0, y: 0, width: 2000, height: 1500))
    check(!DuplicateProof.isSure(DuplicateProof.compare(a.image(2000)!, g.makeImage()!)), "the black and white version: not a duplicate")
    check(Grouping.merge([("a", "b"), ("b", "c"), ("x", "y")]).map(\.count).sorted() == [2, 3], "three copies merged")

    title("Never the last copy")
    let l = [a, b]
    func c(_ present: Set<String>, _ leaving: Set<String>, _ choice: Choice?) -> DeletionCheck {
        Library.check(l, reference: { $0 == a.id ? "ref" : nil }, present: present, leaving: leaving, choice: { _ in choice })
    }
    check(c(["ref"], [], .keep).heldBack.isEmpty, "the copy that stays is there: deleting is fine")
    check(c([], [], .keep).heldBack.map(\.id) == [a.id] && c([], [], .keep).ok.map(\.id) == [b.id], "it is gone: only its duplicate is held back")
    check(c(["ref"], ["ref"], .keep).heldBack.count == 1 && c(["ref"], [], .delete).heldBack.count == 1, "it is leaving too: held back")

    title("Choose, undo, redo, delete")
    let lib = Library()
    for _ in 0..<200 where !lib.isLoaded || lib.measuring != nil { try await Task.sleep(for: .milliseconds(20)) }
    let ids = Array(lib.allIDs.prefix(4)), before = lib.counts["all"]!
    for (k, id) in ids.enumerated() { lib.decide(id, Decision(choice: k % 2 == 0 ? .delete : .keep)) }
    check(lib.counts["all"] == before - 4 && lib.pending.toDelete == 2, "four choices counted")
    lib.undo(); lib.undo()
    check(lib.choice(ids[3]) == nil && lib.choice(ids[2]) == nil && lib.choice(ids[1]) == .keep && lib.undone.ids == [ids[2]], "two undos, and back to the right photo")
    lib.redo()
    check(lib.choice(ids[2]) == .delete && lib.canRedo && lib.canUndo, "redo")
    lib.decide([ids[0]: Decision(choice: .keep), ids[1]: Decision(choice: .delete)])
    lib.undo()
    check(lib.choice(ids[0]) == .delete && lib.choice(ids[1]) == .keep, "a group is undone in one go")
    var inDatabase = 0
    try lib.database.read("SELECT COUNT(*) FROM decision") { inDatabase = Int($0.int(0)) }
    check(inDatabase == lib.decisions.count, "the database says the same as the screen")
    let missingID = "GONE/L0/001"
    lib.decide(ids[3], Decision(choice: .delete, reason: .duplicate, reference: missingID))
    let n = lib.allIDs.count, s = try await lib.delete(lib.toDelete)
    check(s?.count == 2 && s?.heldBack == 1 && lib.allIDs.count == n - 2, "two deleted, the one without a copy is held back")
    check(lib.choice(ids[3]) == nil && lib.asset(ids[3]) != nil, "… and goes back to sorting")
    check(lib.history().count == 2, "everything is in the history")
    lib.undo()
    check(lib.asset(ids[0]) == nil, "undo after a deletion breaks nothing")

    title("Sort by person")
    let people = People(), analysis = Analysis()
    analysis.update(lib, auto: false)
    for _ in 0..<400 where !analysis.isReady { try await Task.sleep(for: .milliseconds(20)) }
    await people.update(lib, analysis, isActive: true)
    func demo(_ q: Set<Int>, _ ok: (Set<Int>) -> Bool) -> Set<String> { Set(lib.allIDs.filter { ok(Set((lib.asset($0) as! DemoAsset).cast)) }) }
    // which drawn character does each person found match?
    func who(_ g: Int) -> String? { people.list.first { $0.photos == demo([g]) { $0.contains(g) } }?.id }
    let emma = who(0), noah = who(1)
    check(emma != nil && noah != nil, "each person has exactly their own photos")
    if let emma, let noah {
        check(Set(lib.ids(.people([emma, noah], .together))) == demo([0, 1]) { $0.isSuperset(of: [0, 1]) }, "two people together")
        check(Set(lib.ids(.people([emma, noah], .onlyThem))) == demo([0, 1]) { $0 == [0, 1] }, "only them, nobody else")
        check(Set(lib.ids(.people([emma, noah], .anyOfThem))) == demo([0, 1]) { !$0.isDisjoint(with: [0, 1]) }, "at least one of the two")
        check(Set(lib.ids(.people([emma], .onlyThem))) == demo([0]) { $0 == [0] }, "someone alone on the photo")
        check(lib.queue(.all, Filter(faces: .noOne)).isEmpty, "a photo not analyzed yet doesn't pass for a photo with nobody")
        check([FaceCount.one, .two, .group].allSatisfy { v in Set(lib.queue(.all, Filter(faces: v))) == Set(lib.allIDs.filter { id in lib.choice(id) == nil && lib.asset(id)!.mediaType == .image && v.accepts((lib.asset(id) as! DemoAsset).cast.count) }) }, "the filter by number of faces only keeps the right photos")
        check(lib.counts(Filter())["p" + emma] == lib.remaining(.people([emma], .together), Filter()), "the number shown is the number to sort")
        people.rename(emma, " Emma ", lib)
        // seen in real use: "videos" and "no one", chosen on the home page, left every person with nothing to sort
        let hiding = Filter(media: .videos, order: .shuffled, faces: .noOne)
        check(lib.remaining(.people([emma], .together), hiding) == lib.remaining(.people([emma], .together), Filter()) && lib.counts(hiding)["p" + emma] == lib.counts(Filter())["p" + emma] && !lib.queue(.people([emma], .together), hiding).isEmpty, "a filter for videos or for no one doesn't hide people from their own page")
        check(lib.remaining(.people([emma], .together), Filter(year: 1950)) == 0, "… the other filters still apply")
        check(hiding.applied(to: .livePhotos).media == .all && hiding.applied(to: .livePhotos).faces == .noOne && hiding.applied(to: .all) == hiding, "… nor the Live Photos, sorted one by one")
        // the filter of the grids
        let every = lib.allIDs.compactMap(lib.asset), weigh = { (a: PHAsset) in lib.size(a) }
        func grid(_ g: GridFilter) -> [String] { lib.filtered(every, g, gain: weigh).map(\.localIdentifier) }
        var g = GridFilter()
        check(grid(g).count == every.count && zip(grid(g), grid(g).dropFirst()).allSatisfy { lib.size(lib.asset($0)!) >= lib.size(lib.asset($1)!) }, "grid: everything, the largest first")
        g.filter.order = .newest
        check(grid(g) == lib.allIDs, "… the newest first"); g.filter.order = .oldest
        check(grid(g) == lib.allIDs.reversed(), "… the oldest first")
        g.people = [emma, noah]; g.match = .together
        check(Set(grid(g)) == Set(lib.ids(.people([emma, noah], .together))), "… only the photos of the people chosen")
        g.setFaces(.two)
        check(!g.people.isEmpty && Set(grid(g)).isSubset(of: lib.ids(.people([emma, noah], .together))), "… with a number of faces")
        g.setFaces(.noOne)
        check(g.people.isEmpty && grid(g).allSatisfy { lib.peopleIndex.faceCounts[$0] == 0 }, "… without faces: the people chosen are let go")
        g.people = [emma]
        check(g.filter.faces == nil && !grid(g).isEmpty, "… and choosing someone lets go of \"without faces\"")
        let yr = Int(lib.l.years[0]); g.clear(); g.filter.year = yr
        check(!grid(g).isEmpty && grid(g).allSatisfy { Int(lib.l.years[lib.l.rank[$0]!]) == yr }, "… a single year")
        g.clear(); check(!g.isActive && g.filter.order == .oldest, "… and clearing keeps the order")
        check(lib.title(.people([emma], .together)) == "Emma", "the name becomes the title of the sorting page")
        let union = Set(lib.ids(.people([emma, noah], .anyOfThem)))
        let survivor = people.merge([noah, emma], lib)
        check(survivor == emma && people.person(emma)?.photos == union && people.person(noah) == nil && people.person(emma)?.name == "Emma", "two groups merged: a single person, with their name")
        let readBack = People()
        await readBack.update(lib, analysis, isActive: true)
        check(readBack.person(emma)?.photos == union && readBack.person(emma)?.name == "Emma", "everything is still there at the next launch")
    }
    people.erase(lib)
    check(people.list.isEmpty && lib.peopleIndex.photos.isEmpty, "erasing forgets everything")

    title("Sort by place")
    let places = Places()
    await places.update(lib)
    let spots = lib.placeIndex.spots
    func isAt(_ c: String?, _ v: String? = nil) -> Set<String> { Set(lib.allIDs.filter { id in let p = (lib.asset(id) as! DemoAsset).place; return p != nil && p?.name?.country == c && (v == nil || p?.name?.city == v) }) }
    check(lib.placeIndex.isReady && spots.count == lib.allIDs.filter { lib.asset($0)?.location != nil }.count, "every photo with coordinates is on the map")
    check(Set(lib.ids(.place(.city("FR", "Paris")))) == isAt("FR", "Paris") && Set(lib.ids(.place(.country("FR")))) == isAt("FR") && !isAt("FR", "Paris").isEmpty, "a city and a country have exactly their photos")
    check(Set(lib.ids(.place(.unnamed))) == isAt(nil) && Set(lib.ids(.place(.nowhere))) == Set(lib.allIDs.filter { lib.asset($0)?.location == nil }), "photos without a name or without a place are kept apart")
    let pc = lib.counts(Filter())
    check([PlaceChoice.country("FR"), .city("FR", "Paris"), .city("JP", "Kyoto"), .unnamed, .nowhere].allSatisfy { (pc[$0.key] ?? 0) == lib.remaining(.place($0), Filter()) }, "the number shown is the number to sort")
    let secondRun = Places(), savedNames = lib.placeIndex.spots.compactMapValues(\.name)
    await secondRun.update(lib)
    var inPlaces = 0
    try lib.database.read("SELECT COUNT(*) FROM place") { inPlaces = Int($0.int(0)) }
    check(inPlaces == savedNames.count && lib.placeIndex.spots.compactMapValues(\.name) == savedNames, "place names are saved for the next launch")
    let mp = lib.allIDs.compactMap { spots[$0] }.map { MKMapPoint($0.coordinate) }
    let levels = [1e7, 1e6, 1e5, 1e4, 1e3].map { MapGrouping.groups(mp, cell: $0) }
    check(levels.allSatisfy { $0.flatMap { $0 }.sorted() == Array(mp.indices) }, "each photo is in one group, at every zoom level")
    check(zip(levels, levels.dropFirst()).allSatisfy { $0.count <= $1.count } && levels[0].count < levels[4].count, "zooming in splits the groups")
    check(MapGrouping.groups([MKMapPoint(x: 999, y: 5), MKMapPoint(x: 1001, y: 5)], cell: 1000).count == 1, "two photos on either side of a grid line stay together")
    let aPlace = MapGroup(ids: Set(lib.allIDs.prefix(3)), title: "x")
    check(lib.ids(.place(.group(aPlace))) == Array(lib.allIDs.prefix(3)) && lib.title(.place(.group(aPlace))) == "x", "a group clicked on the map gives its photos, newest first")

    title("Camera and place")
    let ip = CameraInfo(make: "Apple", model: "iPhone 16 Pro", lens: "iPhone 16 Pro back triple camera 6.765mm f/1.78", focalLength: 24, aperture: 1.78)
    check(ip.camera == "iPhone 16 Pro" && ip.lens == nil && ip.optics?.hasPrefix("24 mm ƒ/1") == true, "iPhone: the lens isn't repeated")
    check(CameraInfo(make: "NIKON CORPORATION", model: "NIKON Z 6").camera == "NIKON Z 6" && CameraInfo(make: "SONY", model: "ILCE-7M4", lens: "FE 35mm F1.4 GM").camera == "Sony ILCE-7M4", "the brand is written once")
    check(CameraInfo(make: " ", model: "", lens: nil, focalLength: 0, aperture: 0, iso: 0).isEmpty, "empty fields are ignored")
    check(PhotosMetadata.place(Data()) == nil && PhotosMetadata.place(Data("not a place".utf8)) == nil, "an unreadable place is ignored")
    check(Format.coordinate(.init(latitude: -33.86, longitude: 151.21)).contains("33"), "without a name, the coordinates are shown")

    title("Prepared versions")
    let reg = CompressionSetting(quality: 70, maxSide: 0)
    let p = PreparedItem(id: a.id, file: D, motion: nil, name: "x", video: false, before: 10, after: 5, signature: "s1", setting: reg)
    let ok = Decision(choice: .compress, setting: reg)
    check(CompressionJob.isStillValid(p, present: true, decision: ok, signature: "s1"), "unchanged: it can be replaced")
    check(!CompressionJob.isStillValid(p, present: true, decision: ok, signature: "s2"), "edited in Photos since: refused")
    check(!CompressionJob.isStillValid(p, present: true, decision: Decision(choice: .compress, setting: CompressionSetting(quality: 40, maxSide: 0)), signature: "s1"), "setting changed: refused")
    check(!CompressionJob.isStillValid(p, present: true, decision: Decision(choice: .keep), signature: "s1"), "choice changed: refused")

    check(Library.holdsOnly([1: 100, 9: 40], "1:100|9:40") && Library.holdsOnly([1: 100, 5: 50, 7: 9], "1:100|5:50|7:12"), "the new item holds exactly what was prepared")
    check(!Library.holdsOnly([1: 100, 9: 40], "1:100|9:900") && !Library.holdsOnly([1: 100], "1:100|9:900") && !Library.holdsOnly([1: 100], "1:100|4:3000"), "the full motion or the RAW came back: refused")

    title("Prepare, then replace")
    let at = CompressionJob(), lives = lib.allIDs.compactMap { lib.asset($0) }.filter { lib.sizes($0).live > 0 && lib.choice($0) == nil }.prefix(3)
    for x in lives { lib.decide(x.id, Decision(choice: .compress, setting: .still)) }
    let expected = lib.pending.gain
    at.discardStale(lib)
    at.start(lib)
    for _ in 0..<400 where at.status != .idle { try await Task.sleep(for: .milliseconds(20)) }
    check(at.readyItems.count == 3 && at.failures.isEmpty && at.readyGain == expected, "three items prepared, the announced gain is exact")
    lib.decide(lives[0].id, Decision(choice: .keep))
    at.discardStale(lib)
    check(at.readyItems.count == 2, "a change of mind drops the prepared version")
    let done = try await at.replace(lib)
    check(done?.count == 2 && at.readyItems.isEmpty && lib.toCompress.isEmpty, "the other two are replaced")
    check(try FileManager.default.contentsOfDirectory(atPath: Compressor.folder.path).isEmpty, "no file left behind on disk")

    title("Suggestions")
    func info(_ id: String, n: Double, isKept: Bool = false, isProtected: Bool = false, isScreenshot: Bool = false, days: Double = 400) -> Suggestions.Info {
        .init(id: id, measures: Measures(sharpness: n, light: 0.5, contrast: 0.2, aesthetics: 0.3), vector: featurePrint([1: 1]), video: false, duration: 0, date: Date().addingTimeInterval(-days * 86400), isScreenshot: isScreenshot, isProtected: isProtected, isKept: isKept)
    }
    let (su, _, learned) = Suggestions.compute([info("blurry", n: 3), info("sharp", n: 40), info("favorite", n: 3, isProtected: true), info("kept", n: 3, isKept: true), info("group", n: 3), info("old", n: 30, isScreenshot: true), info("new", n: 30, isScreenshot: true, days: 3)], excluded: ["group"], database: b2)
    check(su[.blurry] == ["blurry"] && !learned, "only the blurry one: no favorite, nothing already kept, no member of a group")
    check(su[.screenshot] == ["old"], "a recent screenshot isn't suggested")

    var letter = Measures(sharpness: 30, light: 0.5, contrast: 0.2, aesthetics: 0.3); letter.topics = ["handwriting": 0.2]; letter.letters = 80; letter.textConfidence = 0.6
    var printed = letter; printed.textConfidence = 0.95
    var slidePhoto = Measures(sharpness: 30, light: 0.5, contrast: 0.2, aesthetics: 0.3); slidePhoto.topics = ["television": 0.5]; slidePhoto.letters = 60
    check(letter.isHandwriting && !printed.isHandwriting, "a text that is hard to read settles it: handwritten, or printed")
    check(slidePhoto.isSlide && !letter.isSlide && Predictor.contentKind(slidePhoto) == .slide, "a photo of a slide is recognized")
    var oldMeasures = letter; oldMeasures.textConfidence = nil
    check(oldMeasures.isHandwritingUnsure && !letter.isHandwritingUnsure, "only unsure photos are read again")
    let (sn, pn, _) = Suggestions.compute([.init(id: "letter", measures: letter, vector: featurePrint([1: 1]), video: false, duration: 0, date: Date().addingTimeInterval(-400 * 86400), isScreenshot: false, isProtected: false, isKept: false),
                                            .init(id: "protected", measures: letter, vector: featurePrint([1: 1]), video: false, duration: 0, date: Date().addingTimeInterval(-400 * 86400), isScreenshot: false, isProtected: true, isKept: false)], excluded: [], database: b2)
    check(sn[.handwriting] == ["letter"] && pn["letter"]! <= Predictor.threshold, "a letter is shown, not checked in advance, and never if it is protected")

    title("Space taken")
    let T = PHAssetResourceType.self
    let f = FileSizes([(T.photo.rawValue, 3_000, false), (T.pairedVideo.rawValue, 2_000, false), (T.fullSizePhoto.rawValue, 4_000, false), (T.fullSizePairedVideo.rawValue, 1_500, false), (T.adjustmentData.rawValue, 10, false)], video: false)
    check(f.total == 10_510 && f.live == 1_500 && f.hiddenOriginal == 5_010, "edited Live Photo: motion and hidden original")
    check(f.motions == 3_500 && f.bytes(.photo, .fullSizePhoto) == 7_000, "an edited Live Photo has two motions: both go away")
    let w = FileSizes([(T.photo.rawValue, 14_000, false), (T.alternatePhoto.rawValue, 33_000, true)], video: false)
    check(w.raw == 33_000 && w.jpeg == 14_000 && w.hiddenOriginal == 0, "RAW + JPEG")
    check(Compressor.estimate(a, CompressionSetting(quality: 100, maxSide: 0, keptFile: .jpeg), w) == 14_000, "keep only the JPEG")

    title("Demo")
    let sameA = DemoAsset.make(1, seed: 3, variant: 0, date: Date(), video: false, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    check(a == sameA && a != b && Set([a, sameA, b]).count == 2, "two fake photos can be compared without crashing the app")
    check(Storage.folder.path.contains("PhotoSort-demo"), "tests don't write to the real choices")
}

/// Compressing photos: lighter, and nothing silently lost.
@MainActor func checkPhotos() async throws {
    let a = DemoAsset.make(1, seed: 3, variant: 0, date: Date(), video: false, portrait: false, subtypes: [], favorite: false, sizes: FileSizes())
    title("Compressing a photo")
    let src = D.appendingPathComponent("source.heic"), output = D.appendingPathComponent("output.heic"), im = a.image(4032)!
    let dst = CGImageDestinationCreateWithURL(src as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, im, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    // a fake depth map, like that of a portrait
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_DisparityFloat16, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
    var type: NSString?
    if let pb, let dd = try? AVDepthData(fromDictionaryRepresentation: [kCGImageAuxiliaryDataInfoData as String: Data(count: 320 * 240 * 2), kCGImageAuxiliaryDataInfoDataDescription as String: ["PixelFormat": Int(CVPixelBufferGetPixelFormatType(pb)), "Width": 320, "Height": 240, "BytesPerRow": 640]] as [AnyHashable: Any]),
       let rep = dd.dictionaryRepresentation(forAuxiliaryDataType: &type), let type { CGImageDestinationAddAuxiliaryDataInfo(dst, type, rep as CFDictionary) }
    CGImageDestinationFinalize(dst)
    check(Compressor.extras(src).contains("depth"), "(test photo with a depth map)")
    let beforeBytes = CompressionJob.bytes(src), afterBytes = try Compressor.encodePhoto(src, q: 70, maxSide: 0, bytes: beforeBytes, output: output)
    check(afterBytes < beforeBytes && Compressor.extras(output).contains("depth"), "lighter, and the portrait depth is kept")
    check((try? Compressor.verify(photo: output, original: src, maxSide: 0)) != nil, "the check accepts it")
    let bare = D.appendingPathComponent("bare.heic"), dn = CGImageDestinationCreateWithURL(bare as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dn, im, nil); CGImageDestinationFinalize(dn)
    check((try? Compressor.verify(photo: bare, original: src, maxSide: 0)) == nil, "without the depth, the check refuses")
    _ = try Compressor.encodePhoto(src, q: 60, maxSide: 2560, bytes: beforeBytes, output: output)
    check((try? Compressor.verify(photo: output, original: src, maxSide: 2560)) != nil && Compressor.dimensions(output)?.0 == 2560, "reduced to the right size")
    // date, place, camera, caption, and Lightroom settings that Apple's encoder forgets by itself
    let rich = D.appendingPathComponent("rich.jpg"), md = CGImageMetadataCreateMutable()
    CGImageMetadataRegisterNamespaceForPrefix(md, "http://ns.adobe.com/camera-raw-settings/1.0/" as CFString, "crs" as CFString, nil)
    CGImageMetadataSetValueWithPath(md, nil, "crs:Exposure2012" as CFString, "+0.35" as CFString)
    CGImageMetadataSetValueWithPath(md, nil, "xmp:Rating" as CFString, "4" as CFString)
    let p0: [CFString: Any] = [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 10:20:30", kCGImagePropertyExifLensModel: "Test 28mm"],
                               kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
                               kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "One"], kCGImageDestinationLossyCompressionQuality: 0.95]
    let plain = D.appendingPathComponent("plain.jpg"), dr = CGImageDestinationCreateWithURL(plain as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dr, im, p0.filter { $0.key != kCGImageDestinationMetadata && $0.key != kCGImageDestinationMergeMetadata } as CFDictionary); CGImageDestinationFinalize(dr)
    let sr = CGImageSourceCreateWithURL(plain as CFURL, nil)!, dj = CGImageDestinationCreateWithURL(rich as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationCopyImageSource(dj, sr, [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil)
    check(Compressor.imageMetadata(rich).keys.contains("XMP.crs:Exposure2012") && Compressor.imageMetadata(rich)["GPS.Latitude"] != nil, "(test photo with date, place and settings)")
    _ = try Compressor.encodePhoto(rich, q: 70, maxSide: 0, bytes: CompressionJob.bytes(rich), output: output)
    check(Compressor.lostInformation(output, rich).isEmpty && (try? Compressor.verify(photo: output, original: rich, maxSide: 0)) != nil, "all the information follows, Lightroom settings included")
    check((try? Compressor.verify(photo: bare, original: rich, maxSide: 0)) == nil, "without the date and place, the check refuses")
    let good = Compressor.similarity(im, im), other = Compressor.similarity(im, DemoAsset.make(9, seed: 8, variant: 0, date: Date(), video: false, portrait: false, subtypes: [], favorite: false, sizes: FileSizes()).image(4032)!)
    print("       (measured: \(Int(good)) and \(Int(other)))")
    check(good > 99.9 && other < good - 3 && Compressor.grade(good).level == 0, "the measured quality tells the original from another picture")

    let extraExif = Compressor.missingExif(bare, date: ISO8601DateFormatter().date(from: "2024-07-01T18:11:29Z"), isScreenshot: true)
    _ = try Compressor.encodePhoto(bare, q: 60, maxSide: 0, bytes: CompressionJob.bytes(bare), output: output, exif: extraExif)
    let readBack = Compressor.imageMetadata(output), local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX"); local.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
    check((readBack["Exif.DateTimeOriginal"] ?? "") + (readBack["Exif.OffsetTimeOriginal"] ?? "") == local.string(from: ISO8601DateFormatter().date(from: "2024-07-01T18:11:29Z")!) && readBack["Exif.UserComment"] == "Screenshot", "no date in the file: the one from Photos is written, with the time zone of that day")
    check(Compressor.missingExif(output, date: Date(), isScreenshot: true).isEmpty, "a date that is already there is never replaced")
    let gif = D.appendingPathComponent("animated.gif"), dg = CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 2, nil)!
    CGImageDestinationAddImage(dg, a.image(200)!, nil); CGImageDestinationAddImage(dg, a.image(200)!, nil); CGImageDestinationFinalize(dg)
    check((try? Compressor.encodePhoto(gif, q: 70, maxSide: 0, bytes: 1_000_000, output: output)) == nil, "an animated picture is refused, not frozen")

    // two XMP blocks in a JPEG, like the ones Lightroom then Apple leave there: ImageIO only reads the second
    let two = D.appendingPathComponent("two.jpg"), dd2 = CGImageDestinationCreateWithURL(two as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dd2, im, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary); CGImageDestinationFinalize(dd2)
    func block(_ x: String) -> Data {
        let t = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" \(x)/></rdf:RDF></x:xmpmeta>".utf8)
        return Data([0xFF, 0xE1, UInt8((t.count + 2) >> 8), UInt8((t.count + 2) & 255)]) + t
    }
    var combined = try Data(contentsOf: two)
    combined.insert(contentsOf: block("xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\" crs:Exposure2012=\"+1.95\"") + block("xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:CreatorTool=\"Test\""), at: 2)
    try combined.write(to: two)
    _ = try Compressor.encodePhoto(two, q: 60, maxSide: 0, bytes: CompressionJob.bytes(two), output: output)
    let keptInfo = Compressor.imageMetadata(output)
    check(keptInfo["XMP.crs:Exposure2012"] != nil && keptInfo["XMP.xmp:CreatorTool"] != nil, "Lightroom settings kept, even in a block ImageIO doesn't read")
    check((try? Compressor.verify(photo: output, original: two, maxSide: 0)) != nil, "… and the check accepts it")
    _ = try Compressor.heic(two, quality: 0.5, maxSide: 0, output: output)
    check((try? Compressor.verify(photo: output, original: two, maxSide: 0)) == nil, "… but refuses if they are missing")

    title("What was typed in Photos")
    let typed = PhotoText(title: "Garden", description: "In spring", keywords: ["trip"])
    check(typed.isKept(in: PhotoText(title: "Garden", description: "In spring", keywords: ["flowers", "trip"])) && PhotoText().isKept(in: nil), "title, caption and keywords all there: accepted")
    check(!typed.isKept(in: nil) && !typed.isKept(in: PhotoText(description: "In spring", keywords: ["trip"])) && !typed.isKept(in: PhotoText(title: "Garden", keywords: ["trip"])) && !typed.isKept(in: PhotoText(title: "Garden", description: "In spring")), "one of them missing, or impossible to read back: the original stays")

    title("Notes of the camera maker")
    // a block like Ricoh's: its notes point to a place counted from the start of the block, not from their own
    func le(_ x: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((x >> (8 * $0)) & 255) } }
    let maker = [UInt8]("RICOH\0II".utf8) + le(150, 4) + (0..<180).map { UInt8($0) }
    var tiff = [UInt8]("II".utf8) + le(42, 2) + le(8, 4) + le(2, 2)                                             // main: at 8, two fields
    tiff += le(0x010F, 2) + le(2, 2) + le(6, 4) + le(38, 4) + le(0x8769, 2) + le(4, 2) + le(1, 4) + le(44, 4) + le(0, 4)
    tiff += [UInt8]("RICOH\0".utf8) + le(3, 2)                                                                 // Exif: at 44, three fields
    tiff += le(0x9003, 2) + le(2, 2) + le(20, 4) + le(86, 4) + le(0x927C, 2) + le(7, 2) + le(maker.count, 4) + le(106, 4) + le(0xA40B, 2) + le(7, 2) + le(4, 4) + [1, 2, 3, 4] + le(0, 4)
    tiff += [UInt8]("2024:05:01 10:20:30\0".utf8) + maker
    func segment(_ kind: UInt8, _ t: Data) -> Data { Data([0xFF, kind, UInt8((t.count + 2) >> 8), UInt8((t.count + 2) & 255)]) + t }
    func jpeg(_ name: String, _ blocks: Data) throws -> URL {
        let f = D.appendingPathComponent(name), dn = CGImageDestinationCreateWithURL(f as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dn, im, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary); CGImageDestinationFinalize(dn)
        let d = try Data(contentsOf: f)
        // the pictures ImageIO writes already have an Exif block: only what isn't information about them stays
        var r = Data([0xFF, 0xD8]) + blocks, p = 2
        while d[p + 1] != 0xDA { let e = p + 2 + (Int(d[p + 2]) << 8 | Int(d[p + 3])); if d[p + 1] != 0xE1 { r += d[p..<e] }; p = e }
        try (r + d[p...]).write(to: f)
        return f
    }
    let ricoh = try jpeg("ricoh.jpg", segment(0xE1, Data("Exif\0\0".utf8) + Data(tiff)))
    check(ExifBlock.read(ricoh)?.foreignNotes == maker && ExifBlock.read(ricoh)?.maker == "RICOH", "(test photo with notes)")
    _ = try Compressor.heic(ricoh, quality: 0.6, maxSide: 0, output: output)
    check(ExifBlock.read(output)?.foreignNotes == nil && (try? Compressor.verify(photo: output, original: ricoh, maxSide: 0)) == nil && Compressor.mayLackCameraNotes(output), "Apple's encoder drops them: the check refuses")
    for side in [0, 2560] {
        _ = try Compressor.encodePhoto(ricoh, q: 60, maxSide: side, bytes: CompressionJob.bytes(ricoh), output: output)
        let e = ExifBlock.read(output)
        check(e?.foreignNotes == maker && e?.notes?.lowerBound == 106 && e?.exif.first { $0.tag == 0xA40B }?.value == [1, 2, 3, 4], "they follow to the byte, at the same place, with the rare fields (\(side == 0 ? "full size" : "reduced"))")
        check((try? Compressor.verify(photo: output, original: ricoh, maxSide: side)) != nil && Compressor.imageMetadata(output)["Exif.DateTimeOriginal"] == "2024:05:01 10:20:30" && !Compressor.mayLackCameraNotes(output), "… and the check accepts it")
    }
    // edited in Photos: the edited picture has lost the notes, the original has them
    for (name, type) in [("edited.jpg", "public.jpeg"), ("edited.heic", "public.heic")] {
        let f = D.appendingPathComponent(name), dn = CGImageDestinationCreateWithURL(f as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(dn, TestMedia.frame(7), [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "RICOH"], kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 10:20:30"]] as CFDictionary); CGImageDestinationFinalize(dn)
        let before = Compressor.imageMetadata(f), shown = Compressor.thumbnail(f)!
        try Compressor.restoreCameraNotes(f, from: ricoh, onlyNotes: true)
        check(ExifBlock.read(f)?.foreignNotes == maker && Compressor.imageMetadata(f) == before && Compressor.similarity(shown, Compressor.thumbnail(f)!) > 99.99, "an edited picture takes them back from its original (\(name))")
        try Compressor.restoreCameraNotes(f, from: ricoh, onlyNotes: true)
        check(ExifBlock.read(f)?.foreignNotes == maker, "… and doing it twice changes nothing")
    }
    let gopro = try jpeg("gopro.jpg", segment(0xE6, Data("GoPro\0DEVC".utf8)))
    _ = try Compressor.encodePhoto(gopro, q: 60, maxSide: 0, bytes: CompressionJob.bytes(gopro), output: output)
    check(!Compressor.keepsCameraNotes(output, gopro) && (try? Compressor.verify(photo: output, original: gopro, maxSide: 0)) == nil, "notes that a HEIC can't hold (GoPro): refused, left untouched")
    // prepared by an earlier version, and still waiting to be replaced
    _ = try Compressor.heic(ricoh, quality: 0.6, maxSide: 0, output: output)
    func waiting(_ checked: Bool?) -> PreparedItem { PreparedItem(id: "a", file: output, motion: nil, name: "R.HEIC", video: false, before: 2, after: 1, signature: "", setting: CompressionSetting(quality: 60, maxSide: 0), notesChecked: checked) }
    check(CompressionJob.lacksNotes(waiting(nil)) && !CompressionJob.lacksNotes(waiting(true)), "a photo prepared without its notes by an earlier version is prepared again, once")

    title("Live Photo with another key photo")
    // the picture was taken at frame 45; "Make Key Photo" in Photos chose frame 20. What Photos writes was read from its own editing engine.
    let T = PHAssetResourceType.self, id = "11111111-2222-3333-4444-555555555555"
    func adjustments(_ l: String, format: String = "com.apple.photo") throws -> URL {
        let f = D.appendingPathComponent("\(UUID().uuidString).plist"), j = Data(#"{"formatVersion":1,"metadata":{"masterHeight":3024,"masterWidth":4032,"orientation":1},"adjustments":[\#(l)]}"#.utf8)
        try (["adjustmentFormatIdentifier": format, "adjustmentFormatVersion": "1.4", "adjustmentData": try (j as NSData).compressed(using: .zlib)] as NSDictionary).write(to: f)
        return f
    }
    let keyPhoto = #"{"formatVersion":1,"settings":{"time":{"flags":1,"value":400,"epoch":0,"timescale":600}},"identifier":"LivePhotoKeyFrame","formatIdentifier":"com.apple.photo"}"#
    let filter = #"{"formatVersion":1,"enabled":true,"settings":{"auto":false},"identifier":"SmartBlackAndWhite","formatIdentifier":"com.apple.photo"}"#
    let chosen = try adjustments(filter + "," + keyPhoto), filtered = try adjustments(filter), unreadable = D.appendingPathComponent("unreadable.plist")
    try Data("?".utf8).write(to: unreadable)
    check(Compressor.drawsFromMotion(chosen) && !Compressor.drawsFromMotion(filtered), "a key photo chosen in the motion is told from a simple filter")
    check(try Compressor.drawsFromMotion(adjustments(#"{"identifier":"AutoLoop"}"#)) && Compressor.drawsFromMotion(unreadable) && !Compressor.drawsFromMotion(adjustments("", format: "com.example.editor")), "a long exposure counts too, and so does an edit that can't be read; not one made in another app")
    let original = D.appendingPathComponent("IMG_1.heic"), shown = D.appendingPathComponent("FullSizeRender.heic")
    TestMedia.still(original, 45, id: id); TestMedia.still(shown, 20, id: id)
    func number(_ f: URL) -> Int? { Compressor.thumbnail(f).map { TestMedia.recognize($0, among: [0, 19, 20, 21, 44, 45, 46, 89]).n } }
    func isClose(_ f: URL, to g: URL) -> Bool { let s = Compressor.similarity(Compressor.thumbnail(g)!, Compressor.thumbnail(f)!); print(String(format: "       (measured: %.1f)", s)); return s > 97 }
    check(number(original) == 45 && number(shown) == 20 && Compressor.similarity(Compressor.thumbnail(shown)!, Compressor.thumbnail(original)!) < 85, "(the two pictures are easy to tell apart)")
    _ = try Compressor.encodePhoto(shown, q: 70, maxSide: 0, bytes: CompressionJob.bytes(shown), output: output)
    check(number(output) == 20 && isClose(output, to: shown) && (try? Compressor.verify(photo: output, original: shown, maxSide: 0)) != nil, "compressed: the chosen frame, not the original one")
    let motion = D.appendingPathComponent("motion.mov"); try await TestMedia.movie(motion, frames: 60, id: id, stillFrame: 20)
    let kept = try await CompressionJob.copyMotion(.init(mainFile: shown, motion: motion, name: "IMG_1.HEIC", bytes: 1), "test", with: output)
    check(kept.map { FileManager.default.contentsEqual(atPath: $0.path, andPath: motion.path) } == true && Compressor.liveIdentifier(output) == id, "… and its motion stays linked to it, untouched")
    if let kept { try? FileManager.default.removeItem(at: kept) }
    // an edit that doesn't need the motion: every file goes back, so it can still be changed
    let source = [(T.photo, original), (.fullSizePhoto, shown), (.adjustmentData, filtered)].map { Compressor.FilePart(kind: $0.0.rawValue, file: $0.1, name: $0.1.lastPathComponent) }
    let still = try await CompressionJob.editedParts(source, .still, "test")
    let same = try zip(still, source).map { x, y in (x.kind == y.kind, try Data(contentsOf: x.file), try Data(contentsOf: y.file)) }
    check(still.count == 3 && same.allSatisfy { $0.0 && $0.1.starts(with: $0.2) } && same[1].1 == same[1].2 && same[2].1 == same[2].2, "an edited photo made still: original, edited picture and adjustments, to the byte")
    // Photos links a new item to the files of an old one if their pictures are the same file: seen in Photos, the motion came back in full
    check(same[0].1.count > same[0].2.count && same[0].1.count < same[0].2.count + 100, "… and the original ends with a few neutral bytes, so that Photos doesn't bring the motion back")
    for (name, type) in [("mark.heic", "public.heic"), ("mark.jpg", "public.jpeg"), ("mark.png", "public.png"), ("mark.tiff", "public.tiff")] {
        let f = D.appendingPathComponent(name), dm = CGImageDestinationCreateWithURL(f as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(dm, TestMedia.frame(7), p0.filter { $0.key != kCGImageDestinationMetadata && $0.key != kCGImageDestinationMergeMetadata } as CFDictionary); CGImageDestinationFinalize(dm)
        let before = Compressor.imageMetadata(f), im = Compressor.thumbnail(f)!, d0 = try Data(contentsOf: f)
        try Compressor.makeDistinct(f)
        let d1 = try Data(contentsOf: f)
        check(d1 != d0 && d1.starts(with: d0) && Compressor.imageMetadata(f) == before && !before.isEmpty && Compressor.thumbnail(f).map { Compressor.similarity(im, $0) > 99.99 } == true, "… nothing changes in the picture or its information (\(name.suffix(4)))")
    }
    let depth = D.appendingPathComponent("depth.heic"); try FileManager.default.copyItem(at: src, to: depth); try Compressor.makeDistinct(depth)
    check(Compressor.extras(depth) == Compressor.extras(src) && (try? Compressor.verify(photo: depth, original: src, maxSide: 0)) != nil, "… nor in the depth of a portrait")
    for p in still { try? FileManager.default.removeItem(at: p.file) }
    let lighter = try await CompressionJob.editedParts(source, CompressionSetting(quality: 60, maxSide: 0, removesMotion: true), "test")
    check(number(lighter[0].file) == 45 && number(lighter[1].file) == 20 && isClose(lighter[1].file, to: shown), "… compressed: each picture stays in its place")
    for p in lighter { try? FileManager.default.removeItem(at: p.file) }
}

/// Compressing videos.
@MainActor func checkVideos() async throws {
    title("Compressing a video")
    let v = D.appendingPathComponent("v.mov"), v2 = D.appendingPathComponent("v2.mov")
    let lensKey = AVMetadataItem.identifier(forKey: "com.apple.quicktime.camera.lens_model", keySpace: .quickTimeMetadata)!
    func recordMovie(_ v: URL, withInfo: Bool) async throws {
        let e = try AVAssetWriter(outputURL: v, fileType: .mov)
        let x = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000]])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: x, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080])
        func info(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem { let m = AVMutableMetadataItem(); m.identifier = id; m.value = v as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String; return m }
        if withInfo { e.metadata = [info(.quickTimeMetadataCreationDate, "2025-05-10T01:58:21+0200")] }
        if withInfo { x.metadata = [info(lensKey, "Test lens")] }
        e.add(x); e.startWriting(); e.startSession(atSourceTime: .zero)
        for k in 0..<45 {
            while !x.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var t: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &t)
            CVPixelBufferLockBaseAddress(t!, [])
            let g = CGContext(data: CVPixelBufferGetBaseAddress(t!), width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(t!), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            g.setFillColor(CGColor(red: 0.1, green: Double(k) / 45, blue: 0.6, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
            g.setFillColor(.white); g.fill(CGRect(x: k * 30, y: 400, width: 200, height: 200))
            CVPixelBufferUnlockBaseAddress(t!, [])
            ad.append(t!, withPresentationTime: CMTime(value: Int64(k), timescale: 30))
        }
        x.markAsFinished(); await e.finishWriting()
    }
    try await recordMovie(v, withInfo: true)
    try await Compressor.encodeVideo(v, q: 50, maxSide: 1280, output: v2, onProgress: { _ in })
    let i2 = try await Compressor.videoInfo(v2)
    check(i2.w == 1280 && abs(i2.duration - 1.5) < 0.1, "reduced to 720p, full length, every frame read back")
    check(MovieDates.read(v2) == UInt64(ISO8601DateFormatter().date(from: "2025-05-09T23:58:21Z")!.timeIntervalSince1970 + MovieDates.since1904), "the internal date is when it was taken, not compressed")
    check(MovieDates.all(v2).map { $0.count >= 3 && Set($0).count == 1 } == true, "… for the movie and each of its tracks")
    let pv2 = try await AVURLAsset(url: v2).loadTracks(withMediaType: .video).first!, keptMetadata = try await pv2.load(.metadata)
    check(keptMetadata.contains { $0.identifier == lensKey && $0.stringValue == "Test lens" }, "the lens name is kept")
    try MovieDates.write(0, in: v2)
    let reread: Void? = try? await Compressor.verify(video: v2, original: AVURLAsset(url: v), images: 45, sound: false)
    check(MovieDates.read(v2) == 0 && reread != nil, "changing the date doesn't touch the picture")
    let bareMovie = D.appendingPathComponent("bare.mov")
    try await recordMovie(bareMovie, withInfo: false)
    let bareResult: Void? = try? await Compressor.verify(video: bareMovie, original: AVURLAsset(url: v), images: 45, sound: false)
    check(bareResult == nil, "date or lens missing from the result: refused, the original stays")
    let truncated = AVURLAsset(url: v2)
    check((try? await Compressor.verify(video: v2, original: truncated, images: 200, sound: false)) == nil, "missing frames: refused")
}

/// Trimming: exactly the part that was chosen, and nothing left of the rest. Then the frames of a Live Photo.
@MainActor func checkTrims() async throws {
    let livePhotoForStrip = DemoAsset.make(1, seed: 3, variant: 0, date: Date(), video: false, portrait: false, subtypes: .photoLive, favorite: false, sizes: FileSizes())
    title("Trimming a video")
    let v = D.appendingPathComponent("long.mov"), o = D.appendingPathComponent("cut.mov"), every = Array(0..<120), a = AVURLAsset(url: v)
    try await TestMedia.movie(v, frames: 120, spatial: true, timecode: 5000)
    guard let table = await FrameTable.read(a) else { return check(false, "the frames of a video can be listed") }
    check(table.times.count == 120 && table.cleanStarts.count > 2 && table.cleanEnds.count < 120 && table.cleanEnds.last == 4, "(a video where only some frames can be cut without encoding)")
    /// Trims, and says what is left in the file.
    func cut(_ src: URL, _ s: Double, _ e: Double, q: Int = 100, side: Int = 0) async throws -> (cut: FrameTable.Cut, numbers: [Int]) {
        let t = await FrameTable.read(AVURLAsset(url: src))!, trim = t.trim(from: s, to: e)
        if q == 100 { try await Compressor.trimVideo(src, trim, output: o) } else { try await Compressor.encodeVideo(src, q: q, maxSide: side, output: o, trim: trim, onProgress: { _ in }) }
        return (t.cut(trim), try await TestMedia.numbers(o, among: every))
    }
    func image(_ u: URL, _ t: Double) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: CMTime(seconds: t, preferredTimescale: 6000)).image
    }

    // anywhere: frames 40 to 85, between two complete frames
    var r = try await cut(v, 40.0 / 30 + 0.01, 86.0 / 30 - 0.01)
    check(!r.cut.isClean && r.numbers == Array(40..<86), "exactly the frames between the two handles, from the one on screen at the start to the one at the end")
    let same = Compressor.similarity(try await image(v, 50.5 / 30), try await image(o, 10.5 / 30))
    print(String(format: "       (measured: %.1f)", same))
    check(same > 97.5 && Compressor.grade(same).level == 0, "encoded again: identical to the eye")
    var left = try await Trim.hidden(AVURLAsset(url: o))
    check(left.video < 0.001 && left.sound < 0.05, "no hidden frame, and no more than the silence that starts the sound")
    let before = try await Compressor.information(a), after = try await Compressor.information(AVURLAsset(url: o))
    check(before == after && before["date"] != nil && before["location"] != nil && before["model"] != nil && before["lens"] == "Test lens", "date, place, camera and lens are still there")
    check(MovieDates.read(o) == UInt64(ISO8601DateFormatter().date(from: "2025-05-09T23:58:21Z")!.timeIntervalSince1970 + MovieDates.since1904), "… and the internal date is when it was taken")
    // the tone rises every half second: at 1.33 s it is 800 Hz, and it changes 0.17 s later
    let heard = try await TestMedia.listen(o), space = try await TestMedia.listen(o, track: 1)
    print("       (heard: " + heard.map { "\(Int($0.tone)) at \(Int($0.levels[0] * 100))" }.joined(separator: ", ") + ")")
    let tones = [(0, 800.0), (2, 1000), (3, 1000), (8, 1200), (12, 1400)]          // the very first packet, 0.02 s, fades in
    check(tones.allSatisfy { k, x in abs(heard[k].tone - x) < (k == 0 ? 80 : 15) } && heard[0].levels[0] > 0.2 && (14...16).contains(heard.count), "the sound stays in step with the picture")
    check(space.count >= 14 && abs(space[3].tone - 1000) < 15 && space.dropLast().allSatisfy { x in (0..<4).allSatisfy { abs(x.levels[$0] - x.levels[0] / Double(1 << $0)) < 0.01 } && x.levels[0] > 0.2 }, "so does the spatial sound, each channel at its own level")
    let code = try await TestMedia.timecode(o)
    check(code == 5040, "the timecode moves with the start")

    // on complete frames: everything is copied
    let from = table.cleanStarts[1], to = table.cleanEnds.last { $0 < 3.2 }!, first = Int((from * 30).rounded()), last = Int((to * 30).rounded())
    r = try await cut(v, from, to)
    let source = Set(try await TestMedia.rawFrames(v)), copied = try await TestMedia.rawFrames(o)
    check(r.cut.isClean && r.numbers == Array(first..<last) && copied.count == last - first && copied.allSatisfy(source.contains), "cut where the video allows it: every frame is copied, to the byte")
    let file = try Data(contentsOf: o), gone = source.subtracting(copied)
    check(gone.count == 120 - copied.count && gone.allSatisfy { file.range(of: $0.suffix(200)) == nil } && copied.allSatisfy { file.range(of: $0.suffix(200)) != nil }, "the bytes of the frames that were cut are nowhere in the file")
    check(abs(Double(file.count) / Double(CompressionJob.bytes(v)) - table.trim(from: from, to: to).share) < 0.03, "the size shown while moving the handles is the right one")
    // Apple's own quick export keeps frames behind the start: the check has to see them
    let quick = D.appendingPathComponent("quick.mov"), x = AVAssetExportSession(asset: a, presetName: AVAssetExportPresetPassthrough)!
    x.timeRange = CMTimeRange(start: CMTime(seconds: 1.6, preferredTimescale: 600), end: CMTime(seconds: 2.6, preferredTimescale: 600)); x.outputURL = quick; x.outputFileType = .mov
    await x.export()
    left = try await Trim.hidden(AVURLAsset(url: quick))
    print(String(format: "       (hidden by the quick export: %.2f s)", left.video))
    func isAccepted(_ f: URL, _ images: Int, _ s: Double, _ e: Double) async -> Bool { (try? await Compressor.verify(video: f, original: a, images: images, sound: true, cut: table.cut(Trim(start: s, end: e, share: 1)))) != nil }
    var accepted = await isAccepted(quick, 30, 1.6, 2.6)
    check(left.video > 0.3 && !accepted, "a file that still hides what was cut is refused")

    title("Trimming and compressing")
    r = try await cut(v, 1, 3, q: 50, side: 1280)
    let small = try await Compressor.videoInfo(o)
    check(r.numbers == Array(30..<90) && small.w == 1280 && abs(small.duration - 2) < 0.04 && CompressionJob.bytes(o) < Int64(Double(CompressionJob.bytes(v)) * r.cut.range.duration.seconds / 4), "both at once: the right frames, smaller")
    left = try await Trim.hidden(AVURLAsset(url: o))
    let info = try await Compressor.information(AVURLAsset(url: o))
    check(left.video < 0.001 && info == before, "… nothing hidden, and the same information")
    accepted = await isAccepted(o, 60, 1, 3)
    check(accepted, "… and the check accepts it")
    accepted = await isAccepted(o, 60, 1.5, 3.5)
    check(!accepted, "another part than the one chosen is refused")
    accepted = await isAccepted(o, 60, 1, 3.5)
    check(!accepted, "… and so is a shorter one")

    title("Unusual videos")
    let odd = D.appendingPathComponent("odd.mov")
    try await TestMedia.movie(odd, frames: 60, hiddenFrames: 13)
    r = try await cut(odd, 0.5, 1)
    check(r.numbers == Array(28..<43), "a video that already hides its first frames: counted from what is shown")
    r = try await cut(odd, 0, 1)
    left = try await Trim.hidden(AVURLAsset(url: o))
    check(r.numbers == Array(13..<43) && left.video < 0.001, "… and they are gone too")
    try await TestMedia.movie(odd, frames: 30, pause: 3)          // frame 15 stays on screen from 0.5 to 3.53 s
    r = try await cut(odd, 1, 3)
    var length = try await AVURLAsset(url: o).load(.duration).seconds
    check(r.numbers == [15] && abs(length - 2) < 0.1, "a picture that stays on screen is cut in the middle, not kept whole")
    r = try await cut(odd, 0.2, 2)
    length = try await AVURLAsset(url: o).load(.duration).seconds
    check(r.numbers == Array(6...15) && abs(length - 1.8) < 0.1, "… at its end too")

    title("A video that says when a photo was taken")
    let id = "11111111-2222-3333-4444-555555555555", photo = D.appendingPathComponent("live.heic"), motion = D.appendingPathComponent("live.mov")
    TestMedia.still(photo, 45, id: id)
    try await TestMedia.movie(motion, frames: 90, id: id, stillFrame: 45, pcm: true)
    let s = Compressor.Sources(mainFile: photo, motion: motion, name: "IMG_1.HEIC", bytes: 1), mt = await FrameTable.read(AVURLAsset(url: motion))!
    let short = D.appendingPathComponent("short.mov"), n = AVURLAsset(url: short)
    try await Compressor.trimVideo(motion, mt.trim(from: 31.0 / 30, to: 2), output: short)
    let numbers = try await TestMedia.numbers(short, among: every), linked = try await Compressor.contentIdentifier(n)
    check(numbers == Array(31..<60) && linked == id, "only the chosen part, with its identifier")
    let moment = await Trim.stillTime(n)
    check(moment.map { abs($0 - 14.0 / 30) < 0.002 } == true, "the moment of the picture follows")
    left = try await Trim.hidden(n)
    let first10 = try await TestMedia.listen(short).first
    check(left.video < 0.001 && left.sound < 0.001 && first10.map { abs($0.tone - 800) < 15 } == true, "nothing hidden, not even a sample of sound")
    let shorter = CompressionJob.bytes(short)
    check(shorter < CompressionJob.bytes(motion) / 2, "and it weighs less")
    try? FileManager.default.removeItem(at: short)
    // the strip: where its handles can go
    let strip = StripContent()
    await strip.load(AVURLAsset(url: motion), duration: 3)
    check(strip.pictures.count == StripContent.count && strip.stillTime.map { abs($0 - 1.5) < 0.002 } == true, "the strip has its pictures, and knows when the photo was taken")
    check(strip.place(2.5, isStart: true, other: 3, duration: 3, reach: 0) == strip.stillTime && strip.place(0.4, isStart: false, other: 0, duration: 3, reach: 0) > 1.5, "its handles stop at the moment of the photo")
    let hook = mt.cleanStarts[1]
    check(strip.place(hook + 0.03, isStart: true, other: 3, duration: 3, reach: 0.05) == hook && strip.place(hook + 0.08, isStart: true, other: 3, duration: 3, reach: 0.05) == hook + 0.08, "they catch on the frames that can be copied as they are, when close enough")
    check(strip.trim(from: 0, to: 3, of: 3) == nil && strip.place(0.02, isStart: true, other: 3, duration: 3, reach: 0.05) == 0, "both ends put back: nothing is trimmed anymore")
    var refusal = ""
    do { try await Compressor.trimVideo(motion, mt.trim(from: 0, to: 1), output: short) } catch { refusal = error.localizedDescription }
    check(refusal.contains("moment the photo was taken"), "a cut that leaves out the moment of the picture is refused, with the reason")

    title("Another key photo")
    let chosen = strip.keyTime(at: 20.5 / 30, of: 3, reach: 0.01)
    check(chosen.map { abs($0 - 20.0 / 30) < 0.001 } == true && strip.keyTime(at: 1.505, of: 3, reach: 0) == nil && strip.keyTime(at: 1.45, of: 3, reach: 0.06) == nil, "the strip gives the frame under the pointer, and the original picture at its own moment")
    check(strip.keyTime(at: -1, of: 3, reach: 0) == 0 && strip.keyTime(at: 9, of: 3, reach: 0).map { abs($0 - 89.0 / 30) < 0.001 } == true, "… up to the first and the last one")
    let (made, moved) = try await CompressionJob.newKeyPhoto(s, at: chosen!, keepsMotion: true, "test", date: nil), copy = AVURLAsset(url: moved!)
    let picture = Compressor.thumbnail(made)!, seen = TestMedia.recognize(picture, among: [0, 19, 20, 21, 44, 45, 46])
    print(String(format: "       (frame %d: %.1f, the next best: %.1f)", seen.n, seen.score, seen.next))
    check(seen.n == 20 && seen.score > 90 && picture.width == 1440 && picture.height == 1080, "the chosen frame, exactly, at the full size of the video")
    let was = Compressor.imageMetadata(photo), isNow = Compressor.imageMetadata(made)
    check(["Exif.DateTimeOriginal", "Exif.OffsetTimeOriginal", "GPS.Latitude", "GPS.Longitude", "TIFF.Make", "TIFF.Model", "Apple.17"].allSatisfy { was[$0] != nil && was[$0] == isNow[$0] }, "date, place and camera are still there")
    let movedTo = await Trim.stillTime(copy), movedID = try await Compressor.contentIdentifier(copy), framesBefore = try await TestMedia.rawFrames(motion), framesAfter = try await TestMedia.rawFrames(moved!)
    check(movedTo.map { abs($0 - chosen!) < 0.002 } == true && movedID == id && framesAfter == framesBefore, "the motion says its picture is that frame; its own frames haven't changed")
    let pair = await withCheckedContinuation { (c: CheckedContinuation<PHLivePhoto?, Never>) in
        PHLivePhoto.request(withResourceFileURLs: [made, moved!], placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { p, info in
            if (info[PHLivePhotoInfoIsDegradedKey] as? Bool) != true { c.resume(returning: p) }
        }
    }
    check(pair.map { $0.size == CGSize(width: 1440, height: 1080) } == true, "macOS accepts the two as a Live Photo")
    let alone = try await CompressionJob.newKeyPhoto(s, at: 0, keepsMotion: false, "test", date: nil)
    check(alone.motion == nil && Compressor.thumbnail(alone.photo).map { TestMedia.recognize($0, among: [0, 1, 45]).n } == 0, "without the motion: the picture alone, even from the very first frame")
    // a photo held upright: the camera writes it lying down, with a note to turn it
    let tall = D.appendingPathComponent("tall.heic"), dt = CGImageDestinationCreateWithURL(tall as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dt, TestMedia.frame(45, 4032, 3024), [kCGImagePropertyOrientation: 6, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:05:10 01:58:21"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "One", kCGImagePropertyTIFFOrientation: 6]] as CFDictionary); CGImageDestinationFinalize(dt)
    let upright = TestMedia.frame(7, 1080, 1440)
    try Compressor.writeKeyPhoto(upright, original: tall, output: made, date: nil)
    check(Compressor.thumbnail(made).map { $0.width == 1080 && Compressor.similarity(upright, $0) > 90 } == true && Compressor.imageMetadata(made)["TIFF.Orientation"].map { $0 == "1" } ?? true, "a photo held upright stays upright, turned only once")
    for f in [made, moved!] { try? FileManager.default.removeItem(at: f) }
    // the class behind the strip: reads the motion, shows the frame, cleans up
    let kp = KeyPicture()
    await kp.load(livePhotoForStrip); kp.show(1)
    for _ in 0..<100 where kp.image == nil { try await Task.sleep(for: .milliseconds(20)) }
    let motionFile = kp.motion?.url
    check(kp.image != nil && kp.assetID == livePhotoForStrip.localIdentifier && motionFile.map { FileManager.default.fileExists(atPath: $0.path) } == true, "the chosen frame is read from the motion")
    kp.show(nil)
    let isBack = kp.image == nil
    kp.close()
    check(isBack && kp.motion == nil && motionFile.map { !FileManager.default.fileExists(atPath: $0.path) } == true, "… and nothing is left behind")
}

Task { @MainActor in
    let part = CommandLine.arguments.last ?? ""
    do {
        let parts: [(String, @MainActor () async throws -> Void)] = [("choices", checkChoices), ("photos", checkPhotos), ("videos", checkVideos), ("trims", checkTrims)]
        for (name, f) in parts where part == name || !parts.contains(where: { $0.0 == part }) { try await f() }
    } catch { failures += 1; print("  FAIL \(error)") }
    try? FileManager.default.removeItem(at: D)
    print("\n\(checks) checks, \(failures) failed\(failures > 1 ? "s" : "")")
    exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
