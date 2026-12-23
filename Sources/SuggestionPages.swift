// Suggestions: one card per reason, then pages that are already checked. Uncheck what should stay, then confirm.
import Photos
import SwiftUI

struct SuggestionsPage: View {
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(Navigation.self) private var nav

    var body: some View {
        let duplicates = analysis.openGroups(library, duplicates: true), similar = analysis.openGroups(library, duplicates: false)
        let reasons = Reason.allCases.filter { !analysis.suggestions($0, library).isEmpty }
        ScrollView {
            if duplicates.isEmpty && similar.isEmpty && reasons.isEmpty {
                ContentUnavailableView {
                    if analysis.isReady && !analysis.isRunning { Label("Nothing to Suggest", systemImage: "checkmark.circle") } else { ProgressView() }
                } description: {
                    Text(analysis.isReady && !analysis.isRunning ? "New photos are checked automatically." : "Photo Sort is looking through your photos. You can sort meanwhile.")
                }
                .padding(.top, 120)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 18)], spacing: 18) {
                    if !duplicates.isEmpty { card(.duplicate, Format.n(duplicates.count, .group), duplicates.flatMap(\.ids), .suggestion(.duplicate)) }
                    if !similar.isEmpty { card(.similar, Format.n(similar.count, .group), similar.map(\.best), .similar) }
                    ForEach(reasons) { r in
                        let l = analysis.suggestions(r, library)
                        card(r, Format.n(l.count, r == .screenRecording || r == .tooShort ? .video : .item), l, .suggestion(r))
                    }
                }
                .padding(24)
                Text("Suggestions are made on this Mac. Favorites are never suggested, and nothing is deleted until you confirm in Review.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 24)
                if !analysis.hasLearned && analysis.isReady {
                    Text("Keep sorting: after about 60 photos kept and 60 deleted, Photo Sort learns what you usually let go.").font(.footnote).foregroundStyle(.secondary).padding(.bottom, 24)
                }
            }
        }
        .navigationTitle("Suggestions")
        .navigationSubtitle("")
    }

    private func card(_ r: Reason, _ count: String, _ ids: [String], _ d: Destination) -> some View {
        let l = ids.prefix(4).compactMap { library.asset($0) }, o = ids.reduce(Int64(0)) { $0 + (library.asset($1).map { library.size($0) } ?? 0) }
        return Button { nav.destination = d } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) { ForEach(l) { PhotoView(asset: $0, fills: true, allowsNetwork: false).accessibilityHidden(true) } }.frame(height: 130).clipped()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label(r.title, systemImage: r.icon).font(.headline)
                        Spacer()
                        Text(count).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(r.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if r != .similar && r != .duplicate { Text(Format.size(o)).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(14)
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

/// A category of suggestions: in a grid, with checkmarks, or one by one as when sorting (left, right).
struct SuggestionPage: View {
    let reason: Reason
    @AppStorage("suggestionsOneByOne") private var oneByOne = false

    var body: some View {
        Group { if oneByOne { SortPage(source: .suggestion(reason)) } else { SuggestionGrid(reason: reason) } }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $oneByOne) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(false)
                        Label("One by One", systemImage: "rectangle.portrait.on.rectangle.portrait.angled").tag(true)
                    }
                    .pickerStyle(.segmented).labelStyle(.titleAndIcon).fixedSize()
                    .help("Check several at once, or decide one by one: ← delete, → keep")
                }
            }
    }
}

private struct SuggestionGrid: View {
    let reason: Reason
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(Navigation.self) private var nav
    @State private var page: [PHAsset] = []
    @State private var checked: Set<String> = []
    @State private var previewed: PHAsset?
    private static let pageSize = 40

    var body: some View {
        let remaining = analysis.suggestions(reason, library).count
        VStack(spacing: 0) {
            if page.isEmpty {
                ContentUnavailableView { Label("All Done", systemImage: "checkmark.circle") } description: { Text(reason.title) } actions: {
                    Button("Other Suggestions") { nav.destination = .suggestions }.buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    Text("Checked photos will be marked to delete, the others kept. Click a photo to change it, double-click to see it bigger.")
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 14)
                    PhotoGrid(items: page, selection: $checked, checkable: true, previewed: $previewed) { a in Text("\(Format.date(a.creationDate)) · \(Format.size(library.size(a)))") }.padding(20)
                }
                HStack(spacing: 12) {
                    Button(checked.count == page.count ? "Uncheck All" : "Check All") { checked = checked.count == page.count ? [] : Set(page.map(\.id)) }
                    Spacer()
                    let o = page.filter { checked.contains($0.id) }.reduce(Int64(0)) { $0 + library.size($1) }
                    Text("Delete \(Format.number(checked.count)), keep \(Format.number(page.count - checked.count)) · \(Format.size(o))").foregroundStyle(.secondary)
                    Button(remaining > page.count ? "Confirm and Continue" : "Confirm") { confirm() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
        .navigationTitle(reason.title)
        .navigationSubtitle(page.isEmpty ? "" : String(localized: "\(Format.number(remaining)) left"))
        .toolbar { ToolbarItem(placement: .navigation) { Button { nav.destination = .suggestions } label: { Label("Back", systemImage: "chevron.left") } } }
        .previewSheet($previewed, page)
        .onAppear { if page.isEmpty { nextPage() } }
        .onChange(of: library.undone.n) { nextPage() }
    }

    private func confirm() {
        var m: [String: Decision?] = [:]
        for a in page { m[a.id] = checked.contains(a.id) ? Decision(choice: .delete, reason: reason) : Decision(choice: .keep) }
        library.decide(m)
        nextPage()
    }

    private func nextPage() {
        page = analysis.suggestions(reason, library).prefix(Self.pageSize).compactMap { library.asset($0) }
        checked = Set(page.map(\.id).filter { analysis.isPreselected($0, reason) })
    }
}
