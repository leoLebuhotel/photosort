// The filter above the grids that free up space: year, faces, people, order. Everything is in sight, one click away.
import SwiftUI

struct GridFilterBar: View {
    /// Faces and people are only recognized on photos.
    let photosOnly: Bool
    @Environment(Library.self) private var library
    @Environment(People.self) private var people
    @Environment(Navigation.self) private var nav
    @State private var choosesPeople = false

    var body: some View {
        @Bindable var nav = nav
        let g = nav.gridFilter
        HStack(spacing: 10) {
            Picker("Year", selection: $nav.gridFilter.filter.year) {
                Text("Every Year").tag(Int?.none)
                ForEach(Set(library.months.map(\.year)).filter { $0 > 0 }.sorted(by: >), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
            .labelsHidden().fixedSize().help("Only one year")
            if photosOnly && people.visible && !library.peopleIndex.faceCounts.isEmpty {
                Picker("Faces", selection: Binding(get: { g.filter.faces }, set: { nav.gridFilter.setFaces($0) })) {
                    Text("With or Without Faces").tag(FaceCount?.none)
                    Text("Without Faces").tag(FaceCount?.some(.noOne))
                    Divider()
                    ForEach(FaceCount.allCases.filter { $0 != .noOne }) { Text($0.title).tag(FaceCount?.some($0)) }
                }
                .labelsHidden().fixedSize().help("How many people are in the photo")
                if !people.shown.isEmpty { peopleButton }
            }
            Menu {
                Toggle("Not in an album", isOn: $nav.gridFilter.filter.notInAlbum)
                Toggle("Hide favorites", isOn: $nav.gridFilter.filter.hidesFavorites)
            } label: { Text(g.filter.notInAlbum || g.filter.hidesFavorites ? "More (On)" : "More") }
                .fixedSize()
            if g.isActive { Button("Clear Filter") { nav.gridFilter.clear() }.buttonStyle(.link).fixedSize() }
            Spacer(minLength: 12)
            Picker("Order", selection: $nav.gridFilter.filter.order) { ForEach([QueueOrder.largest, .newest, .oldest]) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize().help("Order")
        }
    }

    private var peopleButton: some View {
        let chosen = nav.gridFilter.people.compactMap(people.person)
        return Button { choosesPeople = true } label: {
            if chosen.isEmpty { Label("People", systemImage: "person.2") }
            else {
                HStack(spacing: 6) {
                    HStack(spacing: -6) { ForEach(chosen.prefix(4)) { Portrait(person: $0, size: 18) } }
                    Text(chosen.count == 1 ? chosen[0].name ?? String(localized: "1 person chosen") : String(localized: "\(Format.number(chosen.count)) people chosen"))
                }
            }
        }
        .fixedSize().help("Only the photos of the people you choose")
        .popover(isPresented: $choosesPeople, arrowEdge: .bottom) { PeopleChooser() }
    }
}

/// Click faces to choose them; the grid follows at once.
private struct PeopleChooser: View {
    @Environment(People.self) private var people
    @Environment(Navigation.self) private var nav

    var body: some View {
        @Bindable var nav = nav
        let chosen = nav.gridFilter.people
        VStack(spacing: 12) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 10) {
                    ForEach(people.shown) { p in
                        let isChosen = chosen.contains(p.id)
                        Button { if isChosen { nav.gridFilter.people.removeAll { $0 == p.id } } else { nav.gridFilter.people.append(p.id) } } label: {
                            VStack(spacing: 3) {
                                Portrait(person: p, size: 56).padding(3)
                                    .overlay { Circle().strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 3) }
                                    .overlay(alignment: .bottomTrailing) { if isChosen { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor) } }
                                Text(p.name ?? " ").font(.caption).lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(p.name ?? String(localized: "Unnamed person")).accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }
                .padding(4)
            }
            .frame(height: 300)
            Picker("Photos with", selection: $nav.gridFilter.match) {
                Text("At Least One of Them").tag(PeopleMatch.anyOfThem)
                Text("All Together").tag(PeopleMatch.together)
                Text("Only Them").tag(PeopleMatch.onlyThem)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(chosen.isEmpty)
            HStack {
                Text("You can add names in People.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Deselect everyone") { nav.gridFilter.people = [] }.disabled(chosen.isEmpty)
            }
        }
        .padding(16).frame(width: 440)
    }
}
