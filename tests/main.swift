// Les règles qui comptent : aucun choix perdu, jamais la dernière copie, rien de perdu en silence à la compression.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Photos
import SQLite3

setvbuf(stdout, nil, _IONBF, 0)
nonisolated(unsafe) var rates = 0, faits = 0
func verifier(_ ok: Bool, _ quoi: String) { faits += 1; if !ok { rates += 1 }; print(ok ? "  ok   \(quoi)" : "  RATÉ \(quoi)") }
func titre(_ t: String) { print("\n\(t)") }
let D = FileManager.default.temporaryDirectory.appendingPathComponent("tests-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: D, withIntermediateDirectories: true)

func empreinte(_ x: [Int: Float]) -> [Float] {
    var v = [Float](repeating: 0, count: Regroupement.dimension)
    for (k, y) in x { v[k] = y }
    let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
    return v.map { $0 / n }
}

@MainActor func tout() async throws {
    titre("Choix absents")
    let t0 = Date(), vieux = t0.addingTimeInterval(-40 * 86400), recent = t0.addingTimeInterval(-5 * 86400)
    verifier(Presence.aOublier(absents: ["a": vieux, "b": recent], total: 100, accesComplet: true) == ["a"], "oublié seulement après 30 jours d'absence")
    verifier(Presence.aOublier(absents: ["a": vieux], total: 100, accesComplet: false).isEmpty, "accès limité : rien n'est oublié")
    verifier(Presence.aOublier(absents: Dictionary(uniqueKeysWithValues: (0..<60).map { ("\($0)", vieux) }), total: 100, accesComplet: true).isEmpty, "autre photothèque (beaucoup d'absents) : rien n'est oublié")

    titre("Base et copies de secours")
    let d = D.appendingPathComponent("base", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    do {
        let (b, reprise) = Stockage.ouvrir(dans: d)
        verifier(!reprise, "première ouverture")
        try b.executer("INSERT INTO decision(id, choix, date) VALUES('x', 'garder', 1)")
        Stockage.sauvegarder(b, dans: d.appendingPathComponent("Backups"))
        verifier((try? b.lot([("INSERT INTO decision(id, choix, date) VALUES('y', 'garder', 1)", []), ("INSERT INTO rien VALUES(1)", [])])) == nil, "une écriture ratée est signalée")
        var n = 0
        try b.lire("SELECT COUNT(*) FROM decision") { n = Int($0.entier(0)) }
        verifier(n == 1, "… et rien n'est écrit à moitié")
    }
    for s in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: d.appendingPathComponent("photosort.db").path + s) }
    try Data(repeating: 7, count: 50_000).write(to: d.appendingPathComponent("photosort.db"))
    let (b2, reprise) = Stockage.ouvrir(dans: d)
    var garde: String?
    try b2.lire("SELECT choix FROM decision WHERE id = 'x'") { garde = $0.texte(0) }
    verifier(reprise && garde == "garder", "fichier abîmé : la dernière copie est reprise")
    verifier(try FileManager.default.contentsOfDirectory(atPath: d.path).contains { $0.hasPrefix("damaged-") }, "le fichier abîmé est mis de côté, pas effacé")

    titre("Semblables décidées ensemble")
    var lot = Lot(principale: "b", ids: ["a", "b", "c", "d"], meilleure: "c", deja: ["d": Decision(choix: .compresser)])
    let tous: Set<String> = ["a", "b", "c", "d"]
    verifier(lot.ids == ["b", "a", "c", "d"], "la photo principale est la première, une seule fois")
    verifier(lot.decisions(presents: tous).values.allSatisfy { $0.choix != .jeter }, "sans rien toucher, rien n'est supprimé")
    lot.marquer("b", .jeter)
    var dl = lot.decisions(presents: tous)
    verifier(dl["b"]?.choix == .jeter && dl["a"]?.choix == .garder, "on peut supprimer la principale et garder une semblable")
    verifier(dl["b"]?.reference == "c" && dl["b"]?.raison == .semblable, "la supprimée retient la meilleure de celles qui restent")
    verifier(dl["d"] == nil, "un choix d'avant, non modifié, n'est pas réécrit")
    verifier(lot.decisions(presents: ["a", "b"])["b"]?.reference == "a", "jamais une photo disparue comme exemplaire gardé")
    lot.tout(.jeter)
    dl = lot.decisions(presents: tous, raison: .floue)
    verifier(dl.count == 4 && dl.values.allSatisfy { $0.choix == .jeter && $0.reference == nil }, "toutes supprimées : aucune ne prétend qu'il en reste une")
    verifier(dl["b"]?.raison == .floue && dl["a"]?.raison == nil, "… et la raison de la suggestion ne vaut que pour la principale")
    lot.annuler(); lot.annuler()
    verifier(lot.etat("b") == .garder && lot.etat("d") == .compresser && !lot.peutAnnuler, "chaque choix du groupe s'annule")
    lot.vue = "c"; lot.avancer()
    verifier(lot.vue == "d", "en grand : on passe à la suivante du groupe")
    lot.avancer()
    verifier(lot.vue == nil, "… puis on revient à la grille")
    var lg = Lot(principale: "b", ids: ["a", "b", "c"])
    verifier(lg.vue == "b" && lg.intact, "le groupe s'ouvre une par une, sur la photo principale")
    lg.avancer(); lg.vue = nil
    verifier(lg.reprise == "a" && !lg.intact, "de la grille, on revient à la photo où l'on en était")
    lg.vue = "c"; lg.avancer()
    verifier(lg.vue == nil && lg.reprise == "b", "tout est passé : on reprend au début")
    lg = Lot(principale: "b", ids: ["a", "b", "c"])
    lg.marquer("b", .jeter); lg.avancer()
    verifier(!lg.intact, "un choix est fait : Échap montre la grille au lieu de le perdre")
    verifier(Lot(principale: "b", ids: ["a"], grille: true).vue == nil, "le groupe peut s'ouvrir en grille")

    titre("Vidéos")
    let filmA = ElementDemo.creer(9001, graine: 1, variante: 0, date: t0, video: true, portrait: false, genres: [], favori: false, fiche: Fiche())
    let filmB = ElementDemo.creer(9002, graine: 2, variante: 0, date: t0, video: true, portrait: false, genres: [], favori: false, fiche: Fiche())
    func film() -> AVPlayerItem { AVPlayerItem(asset: AVMutableComposition()) }
    let lv = LecteurVideo(), va = UUID(), vb = UUID(), k1 = LecteurVideo.cle(filmA), k2 = LecteurVideo.cle(filmB)
    lv.charger(filmA, vue: va); lv.recevoir(film(), k1, duree: 5)
    let premier = lv.lecteur
    lv.charger(filmB, vue: vb); lv.quitter(va); lv.recevoir(film(), k2, duree: 5)
    verifier(premier != nil && lv.lecteur != nil && lv.lecteur !== premier, "la vidéo qui sort n'arrête pas la suivante")
    lv.charger(filmA, vue: va); lv.quitter(vb)
    verifier(lv.lecteur === premier && lv.vue == va, "revenir en arrière relance la vidéo tout de suite, sans la recharger")
    lv.recevoir(film(), "autre", duree: 5)
    verifier(lv.lecteur === premier, "une réponse en retard ne remplace pas la vidéo affichée")
    lv.quitter(va)
    verifier(lv.lecteur == nil, "… et elle s'arrête quand on la quitte")
    let lp = LecteurVideo()
    lp.preparer([filmA]); lp.recevoir(film(), k1, duree: 5)
    verifier(lp.lecteur == nil, "une vidéo préparée d'avance ne joue pas")
    lp.charger(filmA, vue: va)
    verifier(lp.lecteur != nil, "… et part dès qu'on y arrive")

    titre("Place libérée et taille de la photothèque")
    let bt = Bibliotheque()
    for _ in 0..<200 where !bt.charge || bt.mesure != nil || (bt.place?.total ?? 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
    let somme = bt.tous.compactMap { bt.asset($0) }.reduce(Int64(0)) { $0 + bt.taille($1) }
    verifier(bt.place?.total == somme && bt.place?.triee == 0 && somme > 0, "la taille totale est la somme de tous les éléments")
    let films = bt.tous.compactMap { bt.asset($0) }.filter { $0.mediaType == .video }, leger = Reglage(qualite: 60, cote: 1920)
    bt.decider(films[0].localIdentifier, Decision(choix: .jeter))
    let jete = bt.bilan.place
    bt.decider(films[1].localIdentifier, Decision(choix: .compresser, reglage: leger))
    verifier(jete == bt.taille(films[0]) && bt.bilan.place == jete + bt.taille(films[1]) - Compresseur.estimer(films[1], leger, bt.fiche(films[1])) && bt.bilan.gain > 0, "la place à libérer compte les suppressions et la compression")
    bt.decider(films[2].localIdentifier, Decision(choix: .garder))
    verifier(bt.place?.triee == films.prefix(3).reduce(Int64(0)) { $0 + bt.taille($1) }, "la part triée suit chaque choix")
    for _ in 0..<3 { bt.annuler() }
    verifier(bt.decisions.isEmpty && bt.bilan.place == 0 && bt.place?.triee == 0, "tout annuler ramène à zéro")

    titre("Live Photo : retirer l'animation")
    var lf = Lot(principale: "a", ids: ["b", "c", "d"], deja: ["d": Decision(choix: .compresser, reglage: .fixe)])
    let quatre: Set<String> = ["a", "b", "c", "d"]
    verifier(lf.etat("d") == .garder && lf.fixes == ["d"] && lf.decisions(presents: quatre)["d"] == nil, "déjà fixe : montrée gardée sans animation, pas réécrite")
    lf.basculerFixe("a")
    verifier(lf.decisions(presents: quatre)["a"]?.reglage == .fixe, "gardée sans animation : l'image reste intacte")
    lf.marquer("a", .compresser, reglage: Reglage(qualite: 70, cote: 0, sansLive: true))
    lf.basculerFixe("a")
    verifier(lf.decisions(presents: quatre)["a"]?.reglage == Reglage(qualite: 70, cote: 0), "compressée : l'animation se remet sans toucher à la qualité")
    lf.basculerFixe("a")
    verifier(lf.decisions(presents: quatre)["a"]?.reglage == Reglage(qualite: 70, cote: 0, sansLive: true), "… et se retire de même")
    lf.marquer("a", .jeter)
    verifier(lf.decisions(presents: quatre)["a"]?.choix == .jeter, "supprimée : supprimée, avec ou sans animation")
    lf.marquer("b", .compresser, reglage: .seul(.jpeg)); lf.basculerFixe("b")
    verifier(lf.decisions(presents: quatre)["b"]?.reglage == .seul(.jpeg), "JPEG seul : le réglage ne change pas")
    lf.basculerFixe("d")
    verifier(lf.decisions(presents: quatre)["d"]?.choix == .garder, "remise sur une photo fixe : simplement gardée, l'original caché d'une retouche aussi")
    lf.annuler()
    verifier(lf.fixes.contains("d"), "retirer l'animation s'annule aussi")

    titre("Touche L")
    let ap = AppuiLive()
    var brefs = 0
    ap.touche(.down) { brefs += 1 }; ap.touche(.up) { brefs += 1 }
    verifier(brefs == 1 && !ap.joue, "appui bref : retire l'animation, sans la jouer")
    ap.touche(.down) { brefs += 1 }; ap.touche(.repeat) { brefs += 1 }
    try await Task.sleep(for: .milliseconds(600))
    let jouait = ap.joue
    ap.touche(.up) { brefs += 1 }
    verifier(jouait && !ap.joue && brefs == 1, "maintenue : elle joue jusqu'au relâchement, et rien n'est retiré")
    ap.touche(.down) { brefs += 1 }; ap.arreter()
    try await Task.sleep(for: .milliseconds(600))
    ap.touche(.up) { brefs += 1 }
    verifier(!ap.joue && brefs == 1, "photo changée ou app quittée pendant l'appui : tout s'arrête")

    titre("Personnes")
    // cinq personnes inventées, trente visages chacune, bruit comparable aux vrais visages (0,15 entre deux photos de la même)
    var hasard = SystemeFixe(42)
    func visage(_ qui: Int, _ photo: String, _ bruit: Float = 0.42) -> VisageVu {
        var g = SystemeFixe(UInt64(qui) &* 7_919 &+ 17)
        let v = (0..<Reconnaissance.dimension).map { _ in Float.random(in: -1...1, using: &g) + Float.random(in: -bruit...bruit, using: &hasard) }
        return VisageVu(photo: photo, place: Visage(x: 0.5, y: 0.5, l: 0.2, h: 0.2, q: Double.random(in: 0.3...0.7, using: &hasard)), v: Reconnaissance.norme(v))
    }
    let foule = (0..<150).map { visage($0 % 5, "ph\($0 / 2)") }
    let (fr, fp) = Reconnaissance.refaire(foule, fixes: [])
    func groupes(_ l: [VisageVu]) -> Set<Set<Int>> { Set(Dictionary(grouping: l.indices.filter { l[$0].personne != nil }, by: { l[$0].personne! }).values.map(Set.init)) }
    verifier(fp.count == 5 && groupes(fr) == Set((0..<5).map { q in Set((0..<150).filter { $0 % 5 == q }) }), "cinq personnes retrouvées, sans mélange")
    let meme = Reconnaissance.reunir([visage(1, "x"), visage(1, "x"), visage(1, "y"), visage(1, "z")], connues: [])
    verifier(Set(meme.visages.filter { $0.photo == "x" }.compactMap(\.personne)).count == meme.visages.filter { $0.photo == "x" && $0.personne != nil }.count, "jamais deux fois la même personne sur une photo")
    let (plus, pp) = Reconnaissance.completer(fr + [visage(2, "neuve"), visage(9, "inconnu")], connues: fp)
    verifier(zip(plus, fr).allSatisfy { $0.personne == $1.personne } && plus[150].personne == fr[2].personne && plus[151].personne == nil && pp.count == 5, "une photo de plus rejoint la bonne personne, un inconnu reste seul")
    let refait = Reconnaissance.refaire(fr, fixes: [])
    verifier(Set(refait.personnes.map(\.id)) == Set(fp.map(\.id)), "tout refaire garde les mêmes personnes")
    let ids5 = Array(fp.map(\.id).prefix(1))
    let gardee = Reconnaissance.refaire(fr, fixes: fp.filter { ids5.contains($0.id) })
    verifier(gardee.personnes.contains { $0.id == ids5[0] && $0.centres == fp.first { $0.id == ids5[0] }!.centres }, "une personne nommée n'est pas redessinée")
    verifier(Stockage.deJson(Filtre.self, #"{"media":"photos","ordre":"recents","horsAlbum":true,"sansFavoris":false,"tailleMin":0}"#)?.horsAlbum == true, "un filtre enregistré avant cette version se relit")
    verifier([0, 1, 2, 3, 9].map { n in NombreVisages.allCases.filter { $0.accepte(n) }.count } == [1, 1, 1, 1, 1], "chaque nombre de visages entre dans une seule catégorie")

    titre("Photos semblables")
    // A ressemble à B, B à C, mais pas A à C : l'ancienne version les mettait ensemble et proposait de jeter C
    let ch = (0..<8).map { k in Point(id: "c\(k)", date: Double(k) * 20, v: empreinte([k: 1, k + 1: 1])) }
    let gc = Regroupement.semblables(ch)
    verifier(gc.allSatisfy { g in g.proches.allSatisfy { x in Regroupement.distance(ch.first { $0.id == x }!.v, ch.first { $0.id == g.meilleure }!.v) < Regroupement.ecart } }, "jamais proposée si elle ne ressemble pas à celle qui reste")
    verifier(!gc.contains { $0.ids.contains("c0") && $0.ids.contains("c7") }, "pas de réaction en chaîne")
    let rafale = (0..<30).map { k in Point(id: "r\(k)", date: Double(k), v: empreinte([0: 1, 1 + k: 0.1]), note: k == 17 ? 2 : 1) }
    let gr = Regroupement.semblables(rafale)
    verifier(gr.allSatisfy { $0.ids.count <= Regroupement.maximum } && gr.reduce(0) { $0 + $1.ids.count } == 30, "un grand groupe est coupé sans perdre de photo")
    verifier(gr.contains { $0.meilleure == "r17" }, "la mieux notée est conseillée")
    var fav = rafale[0..<5].map { $0 }; fav[2].prefere = true; fav[4].note = 9
    verifier(Regroupement.semblables(fav).first?.meilleure == "r2", "une favorite passe avant tout")
    var gens = rafale[0..<3].map { $0 }; gens[0].visages = 4; gens[1].visages = 4; gens[2].visages = 1; gens[2].note = 9
    verifier(Regroupement.semblables(gens).first?.meilleure != "r2", "pas celle où il manque quelqu'un")
    verifier(Regroupement.semblables([rafale[0], Point(id: "tard", date: 700, v: rafale[1].v)]).isEmpty, "plus de 10 minutes d'écart : pas un groupe")

    titre("Doublons")
    let a = ElementDemo.creer(1, graine: 3, variante: 0, date: Date(), video: false, portrait: false, genres: [], favori: false, fiche: Fiche())
    let b = ElementDemo.creer(2, graine: 3, variante: 1, date: Date(), video: false, portrait: false, genres: [], favori: false, fiche: Fiche())
    verifier(Preuve.sure(Preuve.comparer(a.image(2000)!, a.image(1100)!)), "la même image, plus petite : double")
    verifier(!Preuve.sure(Preuve.comparer(a.image(2000)!, b.image(2000)!)), "la photo suivante de la rafale : pas un double")
    let g = CGContext(data: nil, width: 2000, height: 1500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    g.draw(a.image(2000)!, in: CGRect(x: 0, y: 0, width: 2000, height: 1500))
    verifier(!Preuve.sure(Preuve.comparer(a.image(2000)!, g.makeImage()!)), "la version en noir et blanc : pas un double")
    verifier(Regroupement.reunir([("a", "b"), ("b", "c"), ("x", "y")]).map(\.count).sorted() == [2, 3], "trois exemplaires réunis")

    titre("Jamais la dernière copie")
    let l = [a, b]
    func c(_ presents: Set<String>, _ partants: Set<String>, _ choix: Choix?) -> Controle {
        Bibliotheque.controler(l, reference: { $0 == a.id ? "ref" : nil }, presents: presents, partants: partants, choix: { _ in choix })
    }
    verifier(c(["ref"], [], .garder).retenus.isEmpty, "l'exemplaire gardé est là : on peut supprimer")
    verifier(c([], [], .garder).retenus.map(\.id) == [a.id] && c([], [], .garder).ok.map(\.id) == [b.id], "il a disparu : seul son double est retenu")
    verifier(c(["ref"], ["ref"], .garder).retenus.count == 1 && c(["ref"], [], .jeter).retenus.count == 1, "il part aussi : retenu")

    titre("Choix, annuler, rétablir, supprimer")
    let bib = Bibliotheque()
    for _ in 0..<200 where !bib.charge || bib.mesure != nil { try await Task.sleep(for: .milliseconds(20)) }
    let ids = Array(bib.tous.prefix(4)), avant = bib.comptes["tout"]!
    for (k, id) in ids.enumerated() { bib.decider(id, Decision(choix: k % 2 == 0 ? .jeter : .garder)) }
    verifier(bib.comptes["tout"] == avant - 4 && bib.bilan.aSupprimer == 2, "quatre choix comptés")
    bib.annuler(); bib.annuler()
    verifier(bib.choix(ids[3]) == nil && bib.choix(ids[2]) == nil && bib.choix(ids[1]) == .garder && bib.retour.ids == [ids[2]], "deux annulations, et l'on revient sur la bonne photo")
    bib.refaire()
    verifier(bib.choix(ids[2]) == .jeter && bib.peutRefaire && bib.peutAnnuler, "rétablir")
    bib.decider([ids[0]: Decision(choix: .garder), ids[1]: Decision(choix: .jeter)])
    bib.annuler()
    verifier(bib.choix(ids[0]) == .jeter && bib.choix(ids[1]) == .garder, "un groupe s'annule d'un coup")
    var enBase = 0
    try bib.base.lire("SELECT COUNT(*) FROM decision") { enBase = Int($0.entier(0)) }
    verifier(enBase == bib.decisions.count, "la base dit la même chose que l'écran")
    let absente = "DISPARUE/L0/001"
    bib.decider(ids[3], Decision(choix: .jeter, raison: .doublon, reference: absente))
    let n = bib.tous.count, s = try await bib.supprimer(bib.aSupprimer)
    verifier(s?.nombre == 2 && s?.retenus == 1 && bib.tous.count == n - 2, "deux supprimées, celle sans copie est retenue")
    verifier(bib.choix(ids[3]) == nil && bib.asset(ids[3]) != nil, "… et remise à trier")
    verifier(bib.journal().count == 2, "tout est dans l'historique")
    bib.annuler()
    verifier(bib.asset(ids[0]) == nil, "annuler après une suppression ne casse rien")

    titre("Trier par personne")
    let pers = Personnes(), ana = Analyse()
    ana.suivre(bib, auto: false)
    for _ in 0..<400 where !ana.pret { try await Task.sleep(for: .milliseconds(20)) }
    await pers.suivre(bib, ana, actif: true)
    func demo(_ q: Set<Int>, _ ok: (Set<Int>) -> Bool) -> Set<String> { Set(bib.tous.filter { ok(Set((bib.asset($0) as! ElementDemo).gens)) }) }
    // à quel personnage dessiné correspond chaque personne trouvée ?
    func qui(_ g: Int) -> String? { pers.liste.first { $0.photos == demo([g]) { $0.contains(g) } }?.id }
    let emma = qui(0), noah = qui(1)
    verifier(emma != nil && noah != nil, "chaque personne a exactement ses photos")
    if let emma, let noah {
        verifier(Set(bib.ids(.personnes([emma, noah], .ensemble))) == demo([0, 1]) { $0.isSuperset(of: [0, 1]) }, "deux personnes ensemble")
        verifier(Set(bib.ids(.personnes([emma, noah], .seules))) == demo([0, 1]) { $0 == [0, 1] }, "elles seulement, personne d'autre")
        verifier(Set(bib.ids(.personnes([emma, noah], .uneAuMoins))) == demo([0, 1]) { !$0.isDisjoint(with: [0, 1]) }, "au moins l'une des deux")
        verifier(Set(bib.ids(.personnes([emma], .seules))) == demo([0]) { $0 == [0] }, "quelqu'un seul sur la photo")
        verifier(bib.file(.tout, Filtre(visages: .aucun)).isEmpty, "une photo pas encore analysée ne passe pas pour une photo sans personne")
        verifier([NombreVisages.un, .deux, .groupe].allSatisfy { v in Set(bib.file(.tout, Filtre(visages: v))) == Set(bib.tous.filter { id in bib.choix(id) == nil && bib.asset(id)!.mediaType == .image && v.accepte((bib.asset(id) as! ElementDemo).gens.count) }) }, "le filtre par nombre de visages ne garde que les bonnes photos")
        verifier(bib.comptes(Filtre())["p" + emma] == bib.reste(.personnes([emma], .ensemble), Filtre()), "le nombre affiché est celui que l'on triera")
        pers.nommer(emma, " Emma ", bib)
        verifier(bib.titre(.personnes([emma], .ensemble)) == "Emma", "le nom devient le titre du tri")
        let union = Set(bib.ids(.personnes([emma, noah], .uneAuMoins)))
        let reste = pers.reunir([noah, emma], bib)
        verifier(reste == emma && pers.personne(emma)?.photos == union && pers.personne(noah) == nil && pers.personne(emma)?.nom == "Emma", "deux groupes réunis : une seule personne, avec son nom")
        let relu = Personnes()
        await relu.suivre(bib, ana, actif: true)
        verifier(relu.personne(emma)?.photos == union && relu.personne(emma)?.nom == "Emma", "tout se retrouve au prochain lancement")
    }
    pers.effacer(bib)
    verifier(pers.liste.isEmpty && bib.gens.photos.isEmpty, "effacer oublie tout")

    titre("Versions préparées")
    let reg = Reglage(qualite: 70, cote: 0)
    let p = Pret(id: a.id, fichier: D, anime: nil, nom: "x", video: false, avant: 10, apres: 5, signature: "s1", reglage: reg)
    let ok = Decision(choix: .compresser, reglage: reg)
    verifier(Atelier.valable(p, present: true, decision: ok, signature: "s1"), "inchangée : on peut remplacer")
    verifier(!Atelier.valable(p, present: true, decision: ok, signature: "s2"), "retouchée depuis dans Photos : refusée")
    verifier(!Atelier.valable(p, present: true, decision: Decision(choix: .compresser, reglage: Reglage(qualite: 40, cote: 0)), signature: "s1"), "réglage changé : refusée")
    verifier(!Atelier.valable(p, present: true, decision: Decision(choix: .garder), signature: "s1"), "choix changé : refusée")

    titre("Préparer puis remplacer")
    let at = Atelier(), lives = bib.tous.compactMap { bib.asset($0) }.filter { bib.fiche($0).live > 0 && bib.choix($0) == nil }.prefix(3)
    for x in lives { bib.decider(x.id, Decision(choix: .compresser, reglage: .fixe)) }
    let prevu = bib.bilan.gain
    at.verifier(bib)
    at.lancer(bib)
    for _ in 0..<400 where at.etat != .repos { try await Task.sleep(for: .milliseconds(20)) }
    verifier(at.prets.count == 3 && at.erreurs.isEmpty && at.gainPret == prevu, "trois éléments préparés, gain annoncé exact")
    bib.decider(lives[0].id, Decision(choix: .garder))
    at.verifier(bib)
    verifier(at.prets.count == 2, "un avis changé retire la version préparée")
    let fait = try await at.remplacer(bib)
    verifier(fait?.nombre == 2 && at.prets.isEmpty && bib.aCompresser.isEmpty, "les deux autres sont remplacées")
    verifier(try FileManager.default.contentsOfDirectory(atPath: Compresseur.dossier.path).isEmpty, "aucun fichier oublié sur le disque")

    titre("Suggestions")
    func info(_ id: String, n: Double, garde: Bool = false, protege: Bool = false, capture: Bool = false, jours: Double = 400) -> Suggestions.Info {
        .init(id: id, m: Mesures(n: n, l: 0.5, c: 0.2, e: 0.3), v: empreinte([1: 1]), video: false, duree: 0, date: Date().addingTimeInterval(-jours * 86400), capture: capture, protege: protege, garde: garde)
    }
    let (su, _, appris) = Suggestions.calculer([info("floue", n: 3), info("nette", n: 40), info("favorite", n: 3, protege: true), info("gardee", n: 3, garde: true), info("groupe", n: 3), info("vieille", n: 30, capture: true), info("neuve", n: 30, capture: true, jours: 3)], exclus: ["groupe"], base: b2)
    verifier(su[.floue] == ["floue"] && !appris, "seulement la floue : ni favorite, ni déjà gardée, ni membre d'un groupe")
    verifier(su[.capture] == ["vieille"], "une capture d'écran récente n'est pas proposée")

    var lettre = Mesures(n: 30, l: 0.5, c: 0.2, e: 0.3); lettre.s = ["handwriting": 0.2]; lettre.t = 80; lettre.f = 0.6
    var imprime = lettre; imprime.f = 0.95
    var diapo = Mesures(n: 30, l: 0.5, c: 0.2, e: 0.3); diapo.s = ["television": 0.5]; diapo.t = 60
    verifier(lettre.manuscrit && !imprime.manuscrit, "un texte difficile à lire tranche : écrit à la main, ou imprimé")
    verifier(diapo.diapo && !lettre.diapo && Predicteur.nature(diapo) == .diapo, "une diapo prise en photo est reconnue")
    var vieuxCalcul = lettre; vieuxCalcul.f = nil
    verifier(vieuxCalcul.manuscritDouteux && !lettre.manuscritDouteux, "seules les photos douteuses sont relues")
    let (sn, pn, _) = Suggestions.calculer([.init(id: "lettre", m: lettre, v: empreinte([1: 1]), video: false, duree: 0, date: Date().addingTimeInterval(-400 * 86400), capture: false, protege: false, garde: false),
                                            .init(id: "protegee", m: lettre, v: empreinte([1: 1]), video: false, duree: 0, date: Date().addingTimeInterval(-400 * 86400), capture: false, protege: true, garde: false)], exclus: [], base: b2)
    verifier(sn[.manuscrit] == ["lettre"] && pn["lettre"]! <= Predicteur.seuil, "une lettre est montrée, pas cochée d'avance, et jamais si elle est protégée")

    titre("Place prise")
    let T = PHAssetResourceType.self
    let f = Fiche([(T.photo.rawValue, 3_000, false), (T.pairedVideo.rawValue, 2_000, false), (T.fullSizePhoto.rawValue, 4_000, false), (T.fullSizePairedVideo.rawValue, 1_500, false), (T.adjustmentData.rawValue, 10, false)], video: false)
    verifier(f.total == 10_510 && f.live == 1_500 && f.cache == 5_010, "Live Photo retouchée : animation et original caché")
    verifier(f.animations == 3_500 && f.octets(.photo, .fullSizePhoto) == 7_000, "une Live Photo retouchée a deux animations : les deux partent")
    let w = Fiche([(T.photo.rawValue, 14_000, false), (T.alternatePhoto.rawValue, 33_000, true)], video: false)
    verifier(w.raw == 33_000 && w.jpeg == 14_000 && w.cache == 0, "RAW + JPEG")
    verifier(Compresseur.estimer(a, Reglage(qualite: 100, cote: 0, garde: .jpeg), w) == 14_000, "ne garder que le JPEG")

    titre("Compresser une photo")
    let src = D.appendingPathComponent("source.heic"), sortie = D.appendingPathComponent("sortie.heic"), im = a.image(4032)!
    let dst = CGImageDestinationCreateWithURL(src as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, im, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    // une fausse carte de profondeur, comme celle d'un portrait
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_DisparityFloat16, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
    var type: NSString?
    if let pb, let dd = try? AVDepthData(fromDictionaryRepresentation: [kCGImageAuxiliaryDataInfoData as String: Data(count: 320 * 240 * 2), kCGImageAuxiliaryDataInfoDataDescription as String: ["PixelFormat": Int(CVPixelBufferGetPixelFormatType(pb)), "Width": 320, "Height": 240, "BytesPerRow": 640]] as [AnyHashable: Any]),
       let rep = dd.dictionaryRepresentation(forAuxiliaryDataType: &type), let type { CGImageDestinationAddAuxiliaryDataInfo(dst, type, rep as CFDictionary) }
    CGImageDestinationFinalize(dst)
    verifier(Compresseur.contenu(src).contains("depth"), "(photo d'essai avec une profondeur)")
    let avantO = Atelier.octets(src), apresO = try Compresseur.encoderPhoto(src, q: 70, cote: 0, octets: avantO, sortie: sortie)
    verifier(apresO < avantO && Compresseur.contenu(sortie).contains("depth"), "plus légère, et la profondeur du portrait est gardée")
    verifier((try? Compresseur.verifier(photo: sortie, original: src, cote: 0)) != nil, "le contrôle l'accepte")
    let nu = D.appendingPathComponent("nu.heic"), dn = CGImageDestinationCreateWithURL(nu as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dn, im, nil); CGImageDestinationFinalize(dn)
    verifier((try? Compresseur.verifier(photo: nu, original: src, cote: 0)) == nil, "sans la profondeur, le contrôle refuse")
    _ = try Compresseur.encoderPhoto(src, q: 60, cote: 2560, octets: avantO, sortie: sortie)
    verifier((try? Compresseur.verifier(photo: sortie, original: src, cote: 2560)) != nil && Compresseur.dimensions(sortie)?.0 == 2560, "réduite à la bonne taille")
    // date, lieu, appareil, légende, et des réglages Lightroom que l'encodeur d'Apple oublie de lui-même
    let riche = D.appendingPathComponent("riche.jpg"), md = CGImageMetadataCreateMutable()
    CGImageMetadataRegisterNamespaceForPrefix(md, "http://ns.adobe.com/camera-raw-settings/1.0/" as CFString, "crs" as CFString, nil)
    CGImageMetadataSetValueWithPath(md, nil, "crs:Exposure2012" as CFString, "+0.35" as CFString)
    CGImageMetadataSetValueWithPath(md, nil, "xmp:Rating" as CFString, "4" as CFString)
    let p0: [CFString: Any] = [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 10:20:30", kCGImagePropertyExifLensModel: "Essai 28mm"],
                               kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
                               kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Essai", kCGImagePropertyTIFFModel: "Un"], kCGImageDestinationLossyCompressionQuality: 0.95]
    let brut = D.appendingPathComponent("brut.jpg"), dr = CGImageDestinationCreateWithURL(brut as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dr, im, p0.filter { $0.key != kCGImageDestinationMetadata && $0.key != kCGImageDestinationMergeMetadata } as CFDictionary); CGImageDestinationFinalize(dr)
    let sr = CGImageSourceCreateWithURL(brut as CFURL, nil)!, dj = CGImageDestinationCreateWithURL(riche as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationCopyImageSource(dj, sr, [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil)
    verifier(Compresseur.metadonnees(riche).keys.contains("XMP.crs:Exposure2012") && Compresseur.metadonnees(riche)["GPS.Latitude"] != nil, "(photo d'essai avec date, lieu et réglages)")
    _ = try Compresseur.encoderPhoto(riche, q: 70, cote: 0, octets: Atelier.octets(riche), sortie: sortie)
    verifier(Compresseur.informationsPerdues(sortie, riche).isEmpty && (try? Compresseur.verifier(photo: sortie, original: riche, cote: 0)) != nil, "toutes les informations suivent, réglages Lightroom compris")
    verifier((try? Compresseur.verifier(photo: nu, original: riche, cote: 0)) == nil, "sans la date ni le lieu, le contrôle refuse")
    let bon = Compresseur.ressemblance(im, im), autre = Compresseur.ressemblance(im, ElementDemo.creer(9, graine: 8, variante: 0, date: Date(), video: false, portrait: false, genres: [], favori: false, fiche: Fiche()).image(4032)!)
    print("       (mesuré : \(Int(bon)) et \(Int(autre)))")
    verifier(bon > 99.9 && autre < bon - 3 && Compresseur.note(bon).niveau == 0, "la qualité mesurée distingue l'original d'une autre image")

    let nue = Compresseur.exifManquant(nu, date: ISO8601DateFormatter().date(from: "2024-07-01T18:11:29Z"), capture: true)
    _ = try Compresseur.encoderPhoto(nu, q: 60, cote: 0, octets: Atelier.octets(nu), sortie: sortie, exif: nue)
    let relu = Compresseur.metadonnees(sortie), local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX"); local.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
    verifier((relu["Exif.DateTimeOriginal"] ?? "") + (relu["Exif.OffsetTimeOriginal"] ?? "") == local.string(from: ISO8601DateFormatter().date(from: "2024-07-01T18:11:29Z")!) && relu["Exif.UserComment"] == "Screenshot", "sans date dans le fichier : celle de Photos y est écrite, avec le fuseau de ce jour-là")
    verifier(Compresseur.exifManquant(sortie, date: Date(), capture: true).isEmpty, "une date déjà là n'est jamais remplacée")
    let gif = D.appendingPathComponent("anime.gif"), dg = CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 2, nil)!
    CGImageDestinationAddImage(dg, a.image(200)!, nil); CGImageDestinationAddImage(dg, a.image(200)!, nil); CGImageDestinationFinalize(dg)
    verifier((try? Compresseur.encoderPhoto(gif, q: 70, cote: 0, octets: 1_000_000, sortie: sortie)) == nil, "une image animée est refusée, pas figée")

    // deux blocs XMP dans un JPEG, comme ceux que Lightroom puis Apple y laissent : ImageIO ne lit que le second
    let deux = D.appendingPathComponent("deux.jpg"), dd2 = CGImageDestinationCreateWithURL(deux as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dd2, im, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary); CGImageDestinationFinalize(dd2)
    func bloc(_ x: String) -> Data {
        let t = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" \(x)/></rdf:RDF></x:xmpmeta>".utf8)
        return Data([0xFF, 0xE1, UInt8((t.count + 2) >> 8), UInt8((t.count + 2) & 255)]) + t
    }
    var assemble = try Data(contentsOf: deux)
    assemble.insert(contentsOf: bloc("xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\" crs:Exposure2012=\"+1.95\"") + bloc("xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:CreatorTool=\"Essai\""), at: 2)
    try assemble.write(to: deux)
    _ = try Compresseur.encoderPhoto(deux, q: 60, cote: 0, octets: Atelier.octets(deux), sortie: sortie)
    let gardees = Compresseur.metadonnees(sortie)
    verifier(gardees["XMP.crs:Exposure2012"] != nil && gardees["XMP.xmp:CreatorTool"] != nil, "réglages Lightroom gardés, même dans un bloc qu'ImageIO ne lit pas")
    verifier((try? Compresseur.verifier(photo: sortie, original: deux, cote: 0)) != nil, "… et le contrôle l'accepte")
    _ = try Compresseur.heic(deux, qualite: 0.5, cote: 0, sortie: sortie)
    verifier((try? Compresseur.verifier(photo: sortie, original: deux, cote: 0)) == nil, "… mais refuse s'ils manquent")

    titre("Compresser une vidéo")
    let v = D.appendingPathComponent("v.mov"), v2 = D.appendingPathComponent("v2.mov")
    let objectif = AVMetadataItem.identifier(forKey: "com.apple.quicktime.camera.lens_model", keySpace: .quickTimeMetadata)!
    func filmer(_ v: URL, infos: Bool) async throws {
        let e = try AVAssetWriter(outputURL: v, fileType: .mov)
        let x = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000]])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: x, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080])
        func info(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem { let m = AVMutableMetadataItem(); m.identifier = id; m.value = v as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String; return m }
        if infos { e.metadata = [info(.quickTimeMetadataCreationDate, "2025-05-10T01:58:21+0200")] }
        if infos { x.metadata = [info(objectif, "Objectif d'essai")] }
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
    try await filmer(v, infos: true)
    try await Compresseur.encoderVideo(v, q: 50, cote: 1280, sortie: v2, avance: { _ in })
    let i2 = try await Compresseur.infos(v2)
    verifier(i2.l == 1280 && abs(i2.duree - 1.5) < 0.1, "réduite en 720p, durée entière, toutes les images relues")
    verifier(DatesVideo.lire(v2) == UInt64(ISO8601DateFormatter().date(from: "2025-05-09T23:58:21Z")!.timeIntervalSince1970 + DatesVideo.depuis1904), "la date interne est celle de la prise de vue, pas de la compression")
    let pv2 = try await AVURLAsset(url: v2).loadTracks(withMediaType: .video).first!, gardes = try await pv2.load(.metadata)
    verifier(gardes.contains { $0.identifier == objectif && $0.stringValue == "Objectif d'essai" }, "le nom de l'objectif est gardé")
    try DatesVideo.poser(0, dans: v2)
    let relue: Void? = try? await Compresseur.verifier(video: v2, original: AVURLAsset(url: v), images: 45, son: false)
    verifier(DatesVideo.lire(v2) == 0 && relue != nil, "changer la date ne touche pas à l'image")
    let muette = D.appendingPathComponent("muette.mov")
    try await filmer(muette, infos: false)
    let vide: Void? = try? await Compresseur.verifier(video: muette, original: AVURLAsset(url: v), images: 45, son: false)
    verifier(vide == nil, "date ou objectif absents du résultat : refusée, l'original reste")
    let coupee = AVURLAsset(url: v2)
    verifier((try? await Compresseur.verifier(video: v2, original: coupee, images: 200, son: false)) == nil, "des images manquent : refusée")

    titre("Démonstration")
    let memeA = ElementDemo.creer(1, graine: 3, variante: 0, date: Date(), video: false, portrait: false, genres: [], favori: false, fiche: Fiche())
    verifier(a == memeA && a != b && Set([a, memeA, b]).count == 2, "deux fausses photos se comparent sans arrêter l'app")
    verifier(Stockage.dossier.path.contains("PhotoSort-demo"), "les essais n'écrivent pas dans les vrais choix")
}

Task { @MainActor in
    do { try await tout() } catch { rates += 1; print("  RATÉ \(error)") }
    try? FileManager.default.removeItem(at: D)
    print("\n\(faits) vérifications, \(rates) ratée\(rates > 1 ? "s" : "")")
    exit(rates == 0 ? 0 : 1)
}
RunLoop.main.run()
