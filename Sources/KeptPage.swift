// What was already kept: a grid to look over it all, or one by one as when sorting. From the grid: favorites, albums, or another decision.
import Photos
import SwiftUI

struct KeptPage: View {
    @State private var oneByOne = false
    /// The photo selected in the grid: going one by one starts there.
    @State private var first: String?

    var body: some View {
        Group { if oneByOne { SortPage(source: .kept, first: first) } else { KeptGrid(first: $first) } }
            .toolbar { ViewPicker(oneByOne: $oneByOne, hint: "See everything you kept, or go through it one by one") }
    }
}

/// The two ways to look at a page: all at once, or one photo at a time.
struct ViewPicker: ToolbarContent {
    @Binding var oneByOne: Bool
    let hint: LocalizedStringKey

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $oneByOne) {
                Label("Grid", systemImage: "square.grid.2x2").tag(false)
                Label("One by One", systemImage: "rectangle.portrait.on.rectangle.portrait.angled").tag(true)
            }
            .pickerStyle(.segmented).labelStyle(.titleAndIcon).fixedSize()
            .help(hint)
        }
    }
}

private struct KeptGrid: View {
    @Binding var first: String?
    @Environment(Library.self) private var library
    @Environment(Navigation.self) private var nav
    @AppStorage("goal") private var goal: Goal = .noGoal
    @State private var items: [PHAsset] = []
    @State private var selection: Set<String> = []
    @State private var previewed: PHAsset?
    @State private var addsToAlbum = false
    @State private var compression: PHAsset?
    @State private var message: String?
    @State private var key = UUID()
    @FocusState private var focus: Bool

    private var chosen: [PHAsset] { items.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty { emptyPage } else {
                ScrollView {
                    PhotoGrid(items: items, selection: $selection, previewed: $previewed) { a in Text("\(Format.date(a.creationDate)) · \(Format.size(library.size(a)))") }.padding(20)
                }
                bottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(library.title(.kept))
        .navigationSubtitle(items.isEmpty ? "" : "\(Format.n(items.count, .item)) · \(nav.filter.order.title)")
        .toolbar {
            ToolbarItem(placement: .navigation) { Button { nav.destination = .home } label: { Label("Home", systemImage: "chevron.left") }.help("Back to Home (Esc)") }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { library.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!library.canUndo).help("Undo the last choice (⌘Z)")
                FilterButton(years: Set(library.months.map(\.year)).sorted(by: >), goal: $goal)
            }
        }
        .focusable().focused($focus).focusEffectDisabled()
        .onKeyPress(phases: .down, action: handleKey)
        .overlay(alignment: .top) {
            if let message { Text(message).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(.top, 14).transition(.opacity).allowsHitTesting(false) }
        }
        .previewSheet($previewed, items)
        .sheet(isPresented: $addsToAlbum, onDismiss: { focus = true }) { AlbumPicker(assets: chosen, hint: nil) { showMessage($0) } }
        .sheet(item: $compression, onDismiss: { focus = true }) { a in
            CompressionPanel(asset: a, removesMotion: library.sizes(a).live > 0) { r in decide([a], Decision(choice: .compress, setting: r)) }
        }
        .onAppear {
            nav.connect(key) { perform($0) }
            reload()
            if let first { selection = [first] }
            DispatchQueue.main.async { focus = true }
        }
        .onDisappear { nav.disconnect(key) }
        .onChange(of: nav.filter) { items = []; reload() }
        .onChange(of: library.version) { reload() }
        .onChange(of: selection) { first = selection.count == 1 ? selection.first : nil }
        .task(id: message) {
            guard message != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { message = nil } }
        }
    }

    /// Photos leave the grid or come back to it, but those that stay don't move, even when shuffled.
    private func reload() {
        let l = library.queue(.kept, nav.filter)
        if nav.filter.order == .shuffled && !items.isEmpty {
            let kept = Set(l), here = Set(items.map(\.id))
            items = (items.map(\.id).filter(kept.contains) + l.filter { !here.contains($0) }).compactMap { library.asset($0) }
        } else { items = l.compactMap { library.asset($0) } }
        selection.formIntersection(l)
    }

    private var emptyPage: some View {
        let isFiltered = nav.filter.isActive
        return ContentUnavailableView {
            Label(isFiltered ? "Nothing Matches" : "Nothing Kept Yet", systemImage: isFiltered ? "line.3.horizontal.decrease.circle" : "checkmark.circle")
        } description: {
            Text(isFiltered ? "Nothing left here with the current filter." : "What you keep while sorting appears here.")
        } actions: {
            if isFiltered { Button("Clear Filter") { nav.filter = Filter(order: nav.filter.order) } }
        }
    }

    // MARK: - What can be done with the selection

    private var bottomBar: some View {
        let l = chosen, areFavorites = !l.isEmpty && l.allSatisfy { library.isFavorite($0) }
        return HStack(spacing: 12) {
            if l.isEmpty { Text("Select photos to change something. Double-click to see one bigger.").foregroundStyle(.secondary) }
            else {
                Text("\(Format.n(l.count, .item)) · \(Format.size(l.reduce(0) { $0 + library.size($1) }))").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Button { previewed = l.first } label: { Label("Preview", systemImage: "eye") }.labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: []).help("See it bigger (Space)")
                Button { perform(.favorite) } label: { Label(areFavorites ? "Remove from Favorites" : "Favorite", systemImage: areFavorites ? "heart.fill" : "heart") }.help("Favorite in Photos (F)")
                Button { perform(.album) } label: { Label("Add to Album", systemImage: "rectangle.stack.badge.plus") }.help("Add to an album (A)")
            }
            Spacer(minLength: 8)
            Button(selection.count == items.count ? "Deselect All" : "Select All") { toggleAll() }.keyboardShortcut("a").help("Select or deselect everything (⌘A or Ctrl-A)")
                .background { Button("Select All") { toggleAll() }.keyboardShortcut("a", modifiers: .control).hidden().accessibilityHidden(true) }
            Menu("Change Decision") {
                Button { perform(.delete) } label: { Label("Delete", systemImage: "trash") }
                Button { perform(.compress) } label: { Label("Compress…", systemImage: "arrow.down.right.and.arrow.up.left") }.disabled(l.count != 1 || l.first.map { library.isProtected($0.id) } ?? true)
                Button { decide(l, nil) } label: { Label("Sort Again", systemImage: "photo.on.rectangle") }
            }
            .fixedSize().disabled(l.isEmpty)
        }
        .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
    }

    private func toggleAll() { selection = selection.count == items.count ? [] : Set(items.map(\.id)) }

    private func handleKey(_ k: KeyPress) -> KeyPress.Result {
        guard k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        if k.key == .escape { if selection.isEmpty { nav.destination = .home } else { selection = [] }; return .handled }
        guard let a = [Action.favorite, .album].first(where: { $0.shortcutKey == k.characters.lowercased() }) else { return .ignored }
        perform(a)
        return .handled
    }

    private func perform(_ a: Action) {
        let l = chosen
        guard !l.isEmpty else { return }
        switch a {
        case .favorite: toggleFavorite(l)
        case .album: addsToAlbum = true
        case .delete: decide(l, Decision(choice: .delete))
        case .compress: if l.count == 1 { if library.isProtected(l[0].id) { showMessage(String(localized: "Protected: never compressed")) } else { compression = l[0] } }
        default: break
        }
    }

    /// All at once: a single undo brings them all back.
    private func decide(_ l: [PHAsset], _ d: Decision?) {
        library.decide(Dictionary(uniqueKeysWithValues: l.map { ($0.id, d) }))
        showMessage(d == nil ? String(localized: "Back in To Sort: \(Format.number(l.count))") : String(localized: "Waiting in Review: \(Format.number(l.count))"))
    }

    private func toggleFavorite(_ l: [PHAsset]) {
        let wanted = !l.allSatisfy { library.isFavorite($0) }
        Task {
            do {
                try await library.setFavorite(l, wanted)
                showMessage(l.count > 1 ? String(localized: "Favorites updated: \(Format.number(l.count))") : wanted ? String(localized: "Added to Favorites") : String(localized: "Removed from Favorites"))
            } catch { showMessage(error.localizedDescription) }
        }
    }

    private func showMessage(_ m: String) { withAnimation { message = m } }
}
