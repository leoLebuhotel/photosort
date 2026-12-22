// Photo Sort : trier sa photothèque Apple Photos au clavier ou en glissant, à gauche pour jeter, à droite pour garder,
// vers le bas pour compresser. Une barre latérale, comme dans Photos ; toutes les actions sont aussi dans les menus.
import Photos
import SwiftUI

@main
struct PhotoSortApp: App {
    @State private var biblio = Bibliotheque()
    @State private var analyse = Analyse()
    @State private var atelier = Atelier()
    @State private var personnes = Personnes()
    @State private var nav = Navigation()

    var body: some Scene {
        Window("Photo Sort", id: "principale") {
            Racine()
                .environment(biblio).environment(analyse).environment(atelier).environment(personnes).environment(nav)
                .frame(minWidth: 860, minHeight: 580)
        }
        .defaultSize(width: 1240, height: 820)
        .windowToolbarStyle(.unified)
        .commands { Menus(biblio: biblio, nav: nav, analyse: analyse) }

        Settings {
            Reglages().environment(biblio).environment(analyse).environment(personnes).environment(nav)
        }
    }
}

/// Ce que l'on peut faire sur la photo affichée : au clavier, à la souris, dans les menus.
enum Action: String, CaseIterable, Identifiable {
    case jeter, garder, compresser, raw, jpeg, favori, album, zoom, comparer, semblables, infos, live, lecture, son, grille
    var id: String { rawValue }

    /// Celles dont on peut changer la touche dans les réglages (les flèches ne changent pas).
    /// La grille est en dernier : si quelqu'un a déjà mis G ailleurs, sa touche garde son action.
    static let reglables: [Action] = [.raw, .jpeg, .favori, .album, .zoom, .comparer, .semblables, .infos, .live, .son, .grille]

    var titre: String {
        switch self {
        case .jeter: return String(localized: "Delete")
        case .garder: return String(localized: "Keep")
        case .compresser: return String(localized: "Compress")
        case .raw: return String(localized: "Keep Only the RAW")
        case .jpeg: return String(localized: "Keep Only the JPEG")
        case .favori: return String(localized: "Favorite")
        case .album: return String(localized: "Add to Album")
        case .zoom: return String(localized: "Zoom")
        case .comparer: return String(localized: "Compare with a Similar Photo")
        case .semblables: return String(localized: "See Similar Photos Together")
        case .infos: return String(localized: "Show Info")
        case .live: return String(localized: "Remove Live Photo Motion")
        case .lecture: return String(localized: "Play or Pause")
        case .son: return String(localized: "Sound")
        case .grille: return String(localized: "Similar Photos: Grid or One by One")
        }
    }

    var parDefaut: String {
        switch self {
        case .raw: return "r"
        case .jpeg: return "j"
        case .favori: return "f"
        case .album: return "a"
        case .zoom: return "z"
        case .comparer: return "c"
        case .semblables: return "s"
        case .infos: return "i"
        case .live: return "l"
        case .son: return "m"
        case .grille: return "g"
        default: return ""
        }
    }

    var touche: String {
        get { UserDefaults.standard.string(forKey: "touche." + rawValue) ?? parDefaut }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "touche." + rawValue) }
    }
}

/// Où l'on est dans l'app, et le lien entre les menus et l'écran affiché.
@MainActor
@Observable
final class Navigation {
    var destination: Destination? = .accueil
    /// Années dépliées sur l'accueil : on les retrouve en y revenant.
    var anneesOuvertes: Set<Int>?
    var filtre: Filtre { didSet { UserDefaults.standard.set(Stockage.json(filtre), forKey: "filtre") } }
    var infos = false
    /// Les personnes choisies sur leur page.
    var gensChoisis: [String] = []
    /// Posé par l'écran de tri quand une photo est affichée.
    @ObservationIgnored private var executant: (cle: UUID, f: (Action) -> Void)?
    private(set) var peutAgir = false
    /// Posé pendant que l'on choisit parmi des semblables : ⌘Z défait alors ces choix-là, pas ceux d'avant.
    var annulerBrouillon: (() -> Void)?

    init() { filtre = Stockage.deJson(Filtre.self, UserDefaults.standard.string(forKey: "filtre")) ?? Filtre() }

    func brancher(_ cle: UUID, _ f: @escaping (Action) -> Void) { executant = (cle, f); peutAgir = true }
    func debrancher(_ cle: UUID) { if executant?.cle == cle { executant = nil; peutAgir = false } }
    func faire(_ a: Action) { executant?.f(a) }
}

struct Menus: Commands {
    let biblio: Bibliotheque
    let nav: Navigation
    let analyse: Analyse

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { annuler { if let f = nav.annulerBrouillon { f() } else { biblio.annuler() } } texte: { $0.undo() } }.keyboardShortcut("z").disabled(nav.annulerBrouillon == nil && !biblio.peutAnnuler)
            Button("Redo") { annuler { biblio.refaire() } texte: { $0.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(nav.annulerBrouillon != nil || !biblio.peutRefaire)
        }
        SidebarCommands()
        CommandGroup(after: .toolbar) {
            aller("Home", .accueil, "h", [.command, .shift])
            aller("To Sort", .trier(.tout), "1")
            aller("Suggestions", .suggestions, "2")
            aller("Similar Photos", .semblables, "3")
            aller("Free Up Space", .espace, "4")
            aller("Review", .revue, "5")
            if Reconnaissance.possible { aller("People", .personnes, "6") }
            Divider()
        }
        CommandMenu("Photo") {
            action(.garder, .rightArrow)
            action(.jeter, .delete)
            action(.compresser, "k")
            action(.raw, "r")
            action(.jpeg, "j")
            action(.live, "l", [.command, .shift])
            Divider()
            action(.favori, "l")
            action(.album, "a", [.command, .shift])
            Divider()
            action(.zoom, "=")
            action(.comparer, "d")
            action(.semblables, "d", [.command, .shift])
            action(.grille, "g")
            action(.infos, "i")
        }
        CommandGroup(replacing: .help) {
            Link("Photo Sort Help", destination: Bundle.main.url(forResource: "Help", withExtension: "txt") ?? URL(fileURLWithPath: "/"))
        }
    }

    /// Dans un champ de texte, ⌘Z annule la frappe, pas le dernier choix.
    private func annuler(_ choix: () -> Void, texte: (UndoManager) -> Void) {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, let u = t.undoManager { texte(u) } else { choix() }
    }

    private func aller(_ t: LocalizedStringKey, _ d: Destination, _ k: KeyEquivalent, _ m: EventModifiers = .command) -> some View {
        Button(t) { nav.destination = d }.keyboardShortcut(k, modifiers: m)
    }

    private func action(_ a: Action, _ k: KeyEquivalent, _ m: EventModifiers = .command) -> some View {
        Button(a.titre) { nav.faire(a) }.keyboardShortcut(k, modifiers: m).disabled(!nav.peutAgir)
    }
}

struct Racine: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Atelier.self) private var atelier
    @Environment(Personnes.self) private var personnes
    @Environment(Navigation.self) private var nav
    @AppStorage("analyseAuto") private var auto = true
    @AppStorage(Personnes.cle) private var parPersonne = true

    var body: some View {
        @Bindable var nav = nav
        Group {
            if !biblio.acces {
                Bienvenue()
            } else if !biblio.charge {
                ProgressView("Reading your photo library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NavigationSplitView {
                    BarreLaterale().navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
                } detail: {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: "\(biblio.version)-\(biblio.charge)-\(biblio.mesure == nil)-\(auto)") {
            guard biblio.charge else { return }
            atelier.verifier(biblio)
            try? await Task.sleep(for: .seconds(1))          // pas à chaque photo quand on trie vite
            if !Task.isCancelled { suivre() }
        }
        // les visages passent après l'analyse, qui dit où il y en a
        .task(id: "\(biblio.charge)-\(biblio.tous.count)-\(biblio.tous.first ?? "")-\(analyse.enCours)-\(analyse.comparaison)-\(parPersonne)") {
            guard biblio.charge else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await personnes.suivre(biblio, analyse, actif: parPersonne) }
        }
        .alert("Photo Sort", isPresented: Binding(get: { biblio.avis != nil }, set: { if !$0 { biblio.avis = nil } })) {
            Button("OK") { biblio.avis = nil }
        } message: { Text(biblio.avis ?? "") }
    }

    /// L'analyse ne repart que si la photothèque a changé, pas à chaque choix.
    @State private var dejaVu = ""
    private func suivre() {
        let cle = "\(biblio.tous.count)-\(biblio.tous.first ?? "")-\(biblio.fiches.count)-\(auto)"
        guard cle != dejaVu || analyse.nouveaux(biblio) > 0 else { return }
        dejaVu = cle
        analyse.suivre(biblio, auto: auto)
    }

    @ViewBuilder private var detail: some View {
        switch nav.destination ?? .accueil {
        case .accueil: Accueil()
        case let .trier(s): Tri(source: s).id(s)
        case .suggestions: ToutesSuggestions()
        case .suggestion(.doublon): Groupes(doublons: true)
        case let .suggestion(r): PageSuggestion(raison: r).id(r)
        case .espace: Espace()
        case .personnes: PagePersonnes()
        case .semblables: Groupes(doublons: false).id("semblables")
        case .revue: Revue()
        case .historique: Historique()
        }
    }
}

/// Premier écran : expliquer, puis demander l'accès aux photos.
struct Bienvenue: View {
    @Environment(Bibliotheque.self) private var biblio

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Welcome to Photo Sort").font(.largeTitle.bold()).padding(.top, 16)
            VStack(alignment: .leading, spacing: 22) {
                point("hand.draw", "Decide quickly", "Swipe or use the arrow keys: left to delete, right to keep, down to compress.")
                point("sparkles.rectangle.stack", "Start with suggestions", "Duplicates, similar shots, blurry photos and old screenshots, found on this Mac.")
                point("checkmark.shield", "Nothing changes until you confirm", "Your Mac asks every time, and deleted photos stay 30 days in Recently Deleted.")
                point("lock", "Private", "Your photos stay on this Mac. Nothing is sent anywhere.")
            }
            .frame(maxWidth: 440).padding(.vertical, 36)
            if biblio.autorisation == .denied || biblio.autorisation == .restricted {
                Text("Photo Sort isn't allowed to see your photos. In System Settings, choose Full Access for Photo Sort.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420).padding(.bottom, 14)
                Button("Open System Settings") { ouvrirReglages() }.controlSize(.extraLarge).buttonStyle(.borderedProminent)
            } else {
                Button("Continue") { Task { await biblio.demanderAcces() } }
                    .controlSize(.extraLarge).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func point(_ icone: String, _ titre: LocalizedStringKey, _ texte: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icone).font(.title).foregroundStyle(.tint).frame(width: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(titre).font(.headline)
                Text(texte).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
