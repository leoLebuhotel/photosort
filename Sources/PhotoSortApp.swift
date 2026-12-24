// Photo Sort: sort an Apple Photos library with the keyboard or by dragging: left to delete, right to keep,
// down to compress. A sidebar, as in Photos; every action is also in the menus.
import MapKit
import Photos
import SwiftUI

@main
struct PhotoSortApp: App {
    @State private var library: Library
    @State private var analysis = Analysis()
    @State private var job = CompressionJob()
    @State private var people = People()
    @State private var places = Places()
    @State private var nav: Navigation

    init() {
        Upgrade.settings()          // before anything reads them
        _library = State(initialValue: Library())
        _nav = State(initialValue: Navigation())
    }

    var body: some Scene {
        Window("Photo Sort", id: "main") {
            RootView()
                .environment(library).environment(analysis).environment(job).environment(people).environment(places).environment(nav)
                .frame(minWidth: 860, minHeight: 580)
        }
        .defaultSize(width: 1240, height: 820)
        .windowToolbarStyle(.unified)
        .commands { AppMenus(library: library, nav: nav, analysis: analysis) }

        Settings {
            SettingsView().environment(library).environment(analysis).environment(people).environment(nav)
        }
    }
}

/// What can be done with the photo on screen: with the keyboard, the mouse or the menus.
enum Action: String, CaseIterable, Identifiable {
    case delete, keep, compress, raw, jpeg, favorite, album, zoom, compare, similar, info, live, playPause, sound, grid, keyPhoto
    var id: String { rawValue }

    /// Those whose key can be changed in the settings (the arrows don't change).
    /// The newest ones come last: if someone already uses G or K for something else, their key keeps its action.
    static let customizable: [Action] = [.raw, .jpeg, .favorite, .album, .zoom, .compare, .similar, .info, .live, .sound, .grid, .keyPhoto]

    var title: String {
        switch self {
        case .delete: return String(localized: "Delete")
        case .keep: return String(localized: "Keep")
        case .compress: return String(localized: "Compress")
        case .raw: return String(localized: "Keep Only the RAW")
        case .jpeg: return String(localized: "Keep Only the JPEG")
        case .favorite: return String(localized: "Favorite")
        case .album: return String(localized: "Add to Album")
        case .zoom: return String(localized: "Zoom")
        case .compare: return String(localized: "Compare with a Similar Photo")
        case .similar: return String(localized: "See Similar Photos Together")
        case .info: return String(localized: "Show Info")
        case .live: return String(localized: "Remove Live Photo Motion")
        case .playPause: return String(localized: "Play or Pause")
        case .sound: return String(localized: "Sound")
        case .grid: return String(localized: "Similar Photos: Grid or One by One")
        case .keyPhoto: return String(localized: "Choose the Live Photo's Key Photo")
        }
    }

    var defaultKey: String {
        switch self {
        case .raw: return "r"
        case .jpeg: return "j"
        case .favorite: return "f"
        case .album: return "a"
        case .zoom: return "z"
        case .compare: return "c"
        case .similar: return "s"
        case .info: return "i"
        case .live: return "l"
        case .sound: return "m"
        case .grid: return "g"
        case .keyPhoto: return "k"
        default: return ""
        }
    }

    var shortcutKey: String {
        get { UserDefaults.standard.string(forKey: "key." + rawValue) ?? defaultKey }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "key." + rawValue) }
    }
}

/// Where the person is in the app, and the link between the menus and the page on screen.
@MainActor
@Observable
final class Navigation {
    var destination: Destination? = .home
    /// Years expanded on the home page: still open when coming back to it.
    var openYears: Set<Int>?
    var filter: Filter { didSet { UserDefaults.standard.set(Storage.json(filter), forKey: "filter") } }
    /// The filter of the grids that free up space.
    var gridFilter = GridFilter()
    var showsInfo = false
    /// The people chosen on their page.
    var chosenPeople: [String] = []
    /// What the map of the places showed last.
    @ObservationIgnored var mapVisible: MKMapRect?
    /// Set by the sorting page while a photo is shown.
    @ObservationIgnored private var handler: (key: UUID, f: (Action) -> Void)?
    private(set) var canAct = false
    /// Set while choosing among similar photos: ⌘Z then undoes those choices, not the earlier ones.
    var undoDraft: (() -> Void)?

    init() { filter = Storage.fromJSON(Filter.self, UserDefaults.standard.string(forKey: "filter")) ?? Filter() }

    func connect(_ key: UUID, _ f: @escaping (Action) -> Void) { handler = (key, f); canAct = true }
    func disconnect(_ key: UUID) { if handler?.key == key { handler = nil; canAct = false } }
    func perform(_ a: Action) { handler?.f(a) }
}

struct AppMenus: Commands {
    let library: Library
    let nav: Navigation
    let analysis: Analysis

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { undo { if let f = nav.undoDraft { f() } else { library.undo() } } text: { $0.undo() } }.keyboardShortcut("z").disabled(nav.undoDraft == nil && !library.canUndo)
            Button("Redo") { undo { library.redo() } text: { $0.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(nav.undoDraft != nil || !library.canRedo)
        }
        SidebarCommands()
        CommandGroup(after: .toolbar) {
            goTo("Home", .home, "h", [.command, .shift])
            goTo("To Sort", .sort(.all), "1")
            goTo("Suggestions", .suggestions, "2")
            goTo("Similar Photos", .similar, "3")
            goTo("Free Up Space", .freeSpace, "4")
            goTo("Review", .review, "5")
            if FaceRecognition.isAvailable { goTo("People", .people, "6") }
            goTo("Places", .places, "7")
            Divider()
        }
        CommandMenu("Photo") {
            action(.keep, .rightArrow)
            action(.delete, .delete)
            action(.compress, "k")
            action(.raw, "r")
            action(.jpeg, "j")
            action(.live, "l", [.command, .shift])
            action(.keyPhoto, "k", [.command, .shift])
            Divider()
            action(.favorite, "l")
            action(.album, "a", [.command, .shift])
            Divider()
            action(.zoom, "=")
            action(.compare, "d")
            action(.similar, "d", [.command, .shift])
            action(.grid, "g")
            action(.info, "i")
        }
        CommandGroup(replacing: .help) {
            Link("Photo Sort Help", destination: Bundle.main.url(forResource: "Help", withExtension: "txt") ?? URL(fileURLWithPath: "/"))
        }
    }

    /// In a text field, ⌘Z undoes the typing, not the last choice.
    private func undo(_ perform: () -> Void, text: (UndoManager) -> Void) {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, let u = t.undoManager { text(u) } else { perform() }
    }

    private func goTo(_ t: LocalizedStringKey, _ d: Destination, _ k: KeyEquivalent, _ m: EventModifiers = .command) -> some View {
        Button(t) { nav.destination = d }.keyboardShortcut(k, modifiers: m)
    }

    private func action(_ a: Action, _ k: KeyEquivalent, _ m: EventModifiers = .command) -> some View {
        Button(a.title) { nav.perform(a) }.keyboardShortcut(k, modifiers: m).disabled(!nav.canAct)
    }
}

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(CompressionJob.self) private var job
    @Environment(People.self) private var people
    @Environment(Places.self) private var places
    @Environment(Navigation.self) private var nav
    @AppStorage("autoAnalyze") private var auto = true
    @AppStorage(People.settingKey) private var groupByPerson = true

    var body: some View {
        @Bindable var nav = nav
        Group {
            if !library.hasAccess {
                WelcomePage()
            } else if !library.isLoaded {
                ProgressView("Reading your photo library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NavigationSplitView {
                    Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
                } detail: {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: "\(library.version)-\(library.isLoaded)-\(library.measuring == nil)-\(auto)") {
            guard library.isLoaded else { return }
            job.discardStale(library)
            try? await Task.sleep(for: .seconds(1))          // not for every photo when sorting fast
            if !Task.isCancelled { update() }
        }
        // faces come after the analysis, which says where there are some
        .task(id: "\(library.isLoaded)-\(library.allIDs.count)-\(library.allIDs.first ?? "")-\(analysis.isRunning)-\(analysis.isComparing)-\(groupByPerson)") {
            guard library.isLoaded else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await people.update(library, analysis, isActive: groupByPerson) }
        }
        .task(id: "\(library.isLoaded)-\(library.allIDs.count)-\(library.allIDs.first ?? "")") {
            guard library.isLoaded else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await places.update(library) }
        }
        .alert("Photo Sort", isPresented: Binding(get: { library.notice != nil }, set: { if !$0 { library.notice = nil } })) {
            Button("OK") { library.notice = nil }
        } message: { Text(library.notice ?? "") }
    }

    /// The analysis only starts again if the library changed, not with every choice.
    @State private var lastSeen = ""
    private func update() {
        let key = "\(library.allIDs.count)-\(library.allIDs.first ?? "")-\(library.sizesByID.count)-\(auto)"
        guard key != lastSeen || analysis.newCount(library) > 0 else { return }
        lastSeen = key
        analysis.update(library, auto: auto)
    }

    @ViewBuilder private var detail: some View {
        switch nav.destination ?? .home {
        case .home: HomePage()
        case .sort(.kept): KeptPage()
        case .sort(.livePhotos): LivePhotosPage()
        case let .sort(s): SortPage(source: s).id(s)
        case .suggestions: SuggestionsPage()
        case .suggestion(.duplicate): GroupsPage(duplicates: true)
        case let .suggestion(r): SuggestionPage(reason: r).id(r)
        case .freeSpace: FreeSpacePage()
        case .people: PeoplePage()
        case .places: PlacesPage()
        case .similar: GroupsPage(duplicates: false).id("similar")
        case .review: ReviewPage()
        case .history: HistoryPage()
        }
    }
}

/// First page: explain, then ask for access to the photos.
struct WelcomePage: View {
    @Environment(Library.self) private var library

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Welcome to Photo Sort").font(.largeTitle.bold()).padding(.top, 16)
            VStack(alignment: .leading, spacing: 22) {
                point("hand.draw", "Decide quickly", "Swipe or use the arrow keys: left to delete, right to keep, down to compress.")
                point("sparkles.rectangle.stack", "Start with suggestions", "Duplicates, similar shots, blurry photos and old screenshots, found on this Mac.")
                point("checkmark.shield", "Nothing changes until you confirm", "Your Mac asks every time, and deleted photos stay 30 days in Recently Deleted.")
                point("lock", "Private", "Your photos stay on this Mac. They are never sent anywhere.")
            }
            .frame(maxWidth: 440).padding(.vertical, 36)
            if library.authorization == .denied || library.authorization == .restricted {
                Text("Photo Sort isn't allowed to see your photos. In System Settings, choose Full Access for Photo Sort.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420).padding(.bottom, 14)
                Button("Open System Settings") { openPrivacySettings() }.controlSize(.extraLarge).buttonStyle(.borderedProminent)
            } else {
                Button("Continue") { Task { await library.requestAccess() } }
                    .controlSize(.extraLarge).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func point(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).font(.title).foregroundStyle(.tint).frame(width: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
