// Les suggestions : une carte par raison, puis des pages déjà cochées. On décoche ce que l'on veut garder, on valide.
import Photos
import SwiftUI

struct ToutesSuggestions: View {
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Navigation.self) private var nav

    var body: some View {
        let doublons = analyse.groupesAVoir(biblio, doublons: true), semblables = analyse.groupesAVoir(biblio, doublons: false)
        let raisons = Raison.allCases.filter { !analyse.suggestions($0, biblio).isEmpty }
        ScrollView {
            if doublons.isEmpty && semblables.isEmpty && raisons.isEmpty {
                ContentUnavailableView {
                    if analyse.pret && !analyse.enCours { Label("Nothing to Suggest", systemImage: "checkmark.circle") } else { ProgressView() }
                } description: {
                    Text(analyse.pret && !analyse.enCours ? "New photos are checked automatically." : "Photo Sort is looking through your photos. You can sort meanwhile.")
                }
                .padding(.top, 120)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 18)], spacing: 18) {
                    if !doublons.isEmpty { carte(.doublon, Format.n(doublons.count, .groupe), doublons.flatMap(\.ids), .suggestion(.doublon)) }
                    if !semblables.isEmpty { carte(.semblable, Format.n(semblables.count, .groupe), semblables.map(\.meilleure), .semblables) }
                    ForEach(raisons) { r in
                        let l = analyse.suggestions(r, biblio)
                        carte(r, Format.n(l.count, r == .ecran || r == .courte ? .video : .element), l, .suggestion(r))
                    }
                }
                .padding(24)
                Text("Suggestions are made on this Mac. Favorites are never suggested, and nothing is deleted until you confirm in Review.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 24)
                if !analyse.apprend && analyse.pret {
                    Text("Keep sorting: after about 60 photos kept and 60 deleted, Photo Sort learns what you usually let go.").font(.footnote).foregroundStyle(.secondary).padding(.bottom, 24)
                }
            }
        }
        .navigationTitle("Suggestions")
        .navigationSubtitle("")
    }

    private func carte(_ r: Raison, _ nombre: String, _ ids: [String], _ d: Destination) -> some View {
        let l = ids.prefix(4).compactMap { biblio.asset($0) }, o = ids.reduce(Int64(0)) { $0 + (biblio.asset($1).map { biblio.taille($0) } ?? 0) }
        return Button { nav.destination = d } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) { ForEach(l) { VueImage(asset: $0, remplir: true, reseau: false).accessibilityHidden(true) } }.frame(height: 130).clipped()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label(r.titre, systemImage: r.icone).font(.headline)
                        Spacer()
                        Text(nombre).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(r.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if r != .semblable && r != .doublon { Text(Format.taille(o)).font(.caption).foregroundStyle(.secondary) }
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

/// Une catégorie de suggestions : en grille, à cocher, ou une à une comme dans le tri (gauche, droite).
struct PageSuggestion: View {
    let raison: Raison
    @AppStorage("suggestionsUneAUne") private var uneAUne = false

    var body: some View {
        Group { if uneAUne { Tri(source: .suggestion(raison)) } else { GrilleSuggestion(raison: raison) } }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $uneAUne) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(false)
                        Label("One by One", systemImage: "rectangle.portrait.on.rectangle.portrait.angled").tag(true)
                    }
                    .pickerStyle(.segmented).labelStyle(.titleAndIcon).fixedSize()
                    .help("Check several at once, or decide one by one: ← delete, → keep")
                }
            }
    }
}

private struct GrilleSuggestion: View {
    let raison: Raison
    @Environment(Bibliotheque.self) private var biblio
    @Environment(Analyse.self) private var analyse
    @Environment(Navigation.self) private var nav
    @State private var page: [PHAsset] = []
    @State private var coches: Set<String> = []
    @State private var apercu: PHAsset?
    private static let taille = 40

    var body: some View {
        let reste = analyse.suggestions(raison, biblio).count
        VStack(spacing: 0) {
            if page.isEmpty {
                ContentUnavailableView { Label("All Done", systemImage: "checkmark.circle") } description: { Text(raison.titre) } actions: {
                    Button("Other Suggestions") { nav.destination = .suggestions }.buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    Text("Checked photos will be marked to delete, the others kept. Click a photo to change it, double-click to see it bigger.")
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 14)
                    Grille(elements: page, choisis: $coches, cocher: true, apercu: $apercu) { a in Text("\(Format.date(a.creationDate)) · \(Format.taille(biblio.taille(a)))") }.padding(20)
                }
                HStack(spacing: 12) {
                    Button(coches.count == page.count ? "Uncheck All" : "Check All") { coches = coches.count == page.count ? [] : Set(page.map(\.id)) }
                    Spacer()
                    let o = page.filter { coches.contains($0.id) }.reduce(Int64(0)) { $0 + biblio.taille($1) }
                    Text("Delete \(Format.nombre(coches.count)), keep \(Format.nombre(page.count - coches.count)) · \(Format.taille(o))").foregroundStyle(.secondary)
                    Button(reste > page.count ? "Confirm and Continue" : "Confirm") { valider() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
        .navigationTitle(raison.titre)
        .navigationSubtitle(page.isEmpty ? "" : String(localized: "\(Format.nombre(reste)) left"))
        .toolbar { ToolbarItem(placement: .navigation) { Button { nav.destination = .suggestions } label: { Label("Back", systemImage: "chevron.left") } } }
        .apercu($apercu, page)
        .onAppear { if page.isEmpty { suite() } }
        .onChange(of: biblio.retour.n) { suite() }
    }

    private func valider() {
        var m: [String: Decision?] = [:]
        for a in page { m[a.id] = coches.contains(a.id) ? Decision(choix: .jeter, raison: raison) : Decision(choix: .garder) }
        biblio.decider(m)
        suite()
    }

    private func suite() {
        page = analyse.suggestions(raison, biblio).prefix(Self.taille).compactMap { biblio.asset($0) }
        coches = Set(page.map(\.id).filter { analyse.cocher($0, raison) })
    }
}
