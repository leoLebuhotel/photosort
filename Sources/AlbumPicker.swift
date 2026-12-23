// Adds one or several photos to an album without leaving the page: recent albums first, a search, or a new album.
import Photos
import SwiftUI

struct AlbumPicker: View {
    let assets: [PHAsset]
    var hint: LocalizedStringKey? = "You still choose to keep or delete it."
    let onDone: (String) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selectedID: String?
    @State private var isRunning = false
    @State private var errorText: String?
    @FocusState private var fieldFocused: Bool

    private var name: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var list: [Album] { name.isEmpty ? library.editableAlbums : library.editableAlbums.filter { $0.title.localizedCaseInsensitiveContains(name) } }
    private var canCreate: Bool { !name.isEmpty && !library.editableAlbums.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to Album").font(.headline)
            TextField("Search, or type a new name", text: $search)
                .textFieldStyle(.roundedBorder).focused($fieldFocused).onSubmit { confirm() }
                .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
            ScrollViewReader { d in
                List(selection: $selectedID) {
                    ForEach(list) { a in
                        HStack {
                            Label(a.title, systemImage: "rectangle.stack")
                            Spacer()
                            if assets.allSatisfy({ library.isIn(a.id, $0) }) { Text("Already in").font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(a.id)
                    }
                    if canCreate { Label("New album “\(name)”", systemImage: "plus").tag("+") }
                }
                .listStyle(.bordered).frame(height: 260)
                .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { _ in confirm() }
                .onChange(of: selectedID) { if let selectedID { d.scrollTo(selectedID) } }
            }
            if let errorText { Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            HStack {
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") { confirm() }.keyboardShortcut(.defaultAction).disabled(selectedID == nil || isRunning)
            }
        }
        .padding(20).frame(width: 440)
        .onAppear { selectedID = list.first?.id; fieldFocused = true }
        .onChange(of: search) { selectedID = list.first?.id ?? (canCreate ? "+" : nil) }
    }

    private func moveSelection(_ n: Int) {
        let l = list.map(\.id) + (canCreate ? ["+"] : [])
        guard !l.isEmpty else { return }
        selectedID = l[min(l.count - 1, max(0, (selectedID.flatMap { l.firstIndex(of: $0) } ?? 0) + n))]
    }

    private func confirm() {
        guard !isRunning, let c = selectedID else { return }
        isRunning = true
        errorText = nil
        Task {
            defer { isRunning = false }
            do {
                if c == "+" { try await library.createAlbum(name, with: assets); onDone(String(localized: "Added to “\(name)”")) }
                else { try await library.add(assets, album: c); onDone(String(localized: "Added to “\(library.albums.first { $0.id == c }?.name ?? "")”")) }
                dismiss()
            } catch { errorText = error.localizedDescription }
        }
    }
}
