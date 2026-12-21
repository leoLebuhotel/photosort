// Ajouter la photo à un album sans quitter le tri : les albums récents d'abord, une recherche, ou un nouvel album.
import Photos
import SwiftUI

struct ChoixAlbum: View {
    let asset: PHAsset
    let fait: (String) -> Void
    @Environment(Bibliotheque.self) private var biblio
    @Environment(\.dismiss) private var fermer
    @State private var recherche = ""
    @State private var choisi: String?
    @State private var enCours = false
    @State private var erreur: String?
    @FocusState private var champ: Bool

    private var nom: String { recherche.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var liste: [Album] { nom.isEmpty ? biblio.albumsModifiables : biblio.albumsModifiables.filter { $0.titre.localizedCaseInsensitiveContains(nom) } }
    private var creer: Bool { !nom.isEmpty && !biblio.albumsModifiables.contains { $0.nom.caseInsensitiveCompare(nom) == .orderedSame } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to Album").font(.headline)
            TextField("Search, or type a new name", text: $recherche)
                .textFieldStyle(.roundedBorder).focused($champ).onSubmit { valider() }
                .onKeyPress(.downArrow) { bouger(1); return .handled }
                .onKeyPress(.upArrow) { bouger(-1); return .handled }
            ScrollViewReader { d in
                List(selection: $choisi) {
                    ForEach(liste) { a in
                        HStack {
                            Label(a.titre, systemImage: "rectangle.stack")
                            Spacer()
                            if biblio.estDans(a.id, asset) { Text("Already in").font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(a.id)
                    }
                    if creer { Label("New album “\(nom)”", systemImage: "plus").tag("+") }
                }
                .listStyle(.bordered).frame(height: 260)
                .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { _ in valider() }
                .onChange(of: choisi) { if let choisi { d.scrollTo(choisi) } }
            }
            if let erreur { Label(erreur, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            HStack {
                Text("You still choose to keep or delete it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { fermer() }.keyboardShortcut(.cancelAction)
                Button("Add") { valider() }.keyboardShortcut(.defaultAction).disabled(choisi == nil || enCours)
            }
        }
        .padding(20).frame(width: 440)
        .onAppear { choisi = liste.first?.id; champ = true }
        .onChange(of: recherche) { choisi = liste.first?.id ?? (creer ? "+" : nil) }
    }

    private func bouger(_ n: Int) {
        let l = liste.map(\.id) + (creer ? ["+"] : [])
        guard !l.isEmpty else { return }
        choisi = l[min(l.count - 1, max(0, (choisi.flatMap { l.firstIndex(of: $0) } ?? 0) + n))]
    }

    private func valider() {
        guard !enCours, let c = choisi else { return }
        enCours = true
        erreur = nil
        Task {
            defer { enCours = false }
            do {
                if c == "+" { try await biblio.creerAlbum(nom, avec: asset); fait(String(localized: "Added to “\(nom)”")) }
                else { try await biblio.ajouter(asset, album: c); fait(String(localized: "Added to “\(biblio.albums.first { $0.id == c }?.nom ?? "")”")) }
                fermer()
            } catch { erreur = error.localizedDescription }
        }
    }
}
