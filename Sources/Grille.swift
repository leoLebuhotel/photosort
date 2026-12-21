// Une grille de miniatures comme dans Photos : clic pour choisir, ⌘ ou ⇧ clic pour plusieurs, double-clic ou Espace pour voir en grand.
import Photos
import SwiftUI

struct Grille<Detail: View>: View {
    let elements: [PHAsset]
    @Binding var choisis: Set<String>
    /// Vrai : un simple clic coche ou décoche (suggestions). Faux : sélection habituelle du Mac.
    var cocher = false
    @Binding var apercu: PHAsset?
    @ViewBuilder var detail: (PHAsset) -> Detail
    @State private var ancre: String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 190), spacing: 10)], spacing: 12) {
            ForEach(elements) { a in
                let id = a.localIdentifier, choisi = choisis.contains(id)
                Button { clic(id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { VueImage(asset: a, remplir: true, reseau: false) }
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .bottomLeading) { marques(a) }
                            .overlay(alignment: .topTrailing) {
                                if cocher { Image(systemName: choisi ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette).foregroundStyle(.white, choisi ? Color.accentColor : .black.opacity(0.35)).font(.title3).shadow(radius: 2).padding(6) }
                            }
                            .overlay { if choisi { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3) } }
                            .opacity(cocher && !choisi ? 0.55 : 1)
                        detail(a).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded { apercu = a })
                .contextMenu { Button("Preview") { apercu = a } }
                .accessibilityLabel(Format.description(a))
                .accessibilityAddTraits(choisi ? .isSelected : [])
                .accessibilityAction(named: "Preview") { apercu = a }
            }
        }
    }

    private func marques(_ a: PHAsset) -> some View {
        HStack(spacing: 4) {
            if a.isFavorite { Image(systemName: "heart.fill") }
            if a.mediaType == .video { Text(Format.duree(a.duration)) }
        }
        .font(.caption2.weight(.semibold)).foregroundStyle(.white).shadow(color: .black, radius: 2).padding(6)
    }

    private func clic(_ id: String) {
        let m = NSEvent.modifierFlags
        if m.contains(.shift), let ancre, let i = elements.firstIndex(where: { $0.id == ancre }), let j = elements.firstIndex(where: { $0.id == id }) {
            let plage = Set(elements[min(i, j)...max(i, j)].map(\.id))
            if cocher && !choisis.contains(ancre) { choisis.subtract(plage) } else { choisis.formUnion(plage) }
            return
        }
        ancre = id
        if cocher || m.contains(.command) { if choisis.contains(id) { choisis.remove(id) } else { choisis.insert(id) } }
        else { choisis = choisis == [id] ? [] : [id] }
    }
}

/// Voir en grand, passer d'une photo à l'autre, avec la photo gardée à côté quand il y en a une.
struct Apercu: View {
    let elements: [PHAsset]
    @Binding var courant: PHAsset?
    @Environment(Bibliotheque.self) private var biblio
    @State private var partage = ZoomPartage()
    @State private var lecture = LecteurVideo()
    @FocusState private var focus: Bool

    var body: some View {
        if let a = courant {
            let ref = biblio.decisions[a.localIdentifier]?.reference.flatMap { biblio.asset($0) }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if a.mediaType == .video { ZStack(alignment: .bottom) { VueVideo(asset: a, lecture: lecture); CommandesVideo(lecture: lecture).padding(12) } }
                    else { colonne(a, ref == nil ? nil : "This one") }
                    if let ref { colonne(ref, "The one you keep") }
                }
                .padding(16)
                HStack {
                    Button { aller(-1) } label: { Label("Previous", systemImage: "chevron.left") }.disabled(indice == 0)
                    Button { aller(1) } label: { Label("Next", systemImage: "chevron.right") }.disabled(indice == elements.count - 1)
                    Text("\(Format.date(a.creationDate)) \(Format.heure(a.creationDate)) · \(Format.taille(biblio.taille(a)))").foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { courant = nil }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
            .frame(minWidth: 860, idealWidth: 1100, minHeight: 600, idealHeight: 760)
            .focusable().focused($focus).focusEffectDisabled()
            .onKeyPress(.leftArrow) { aller(-1); return .handled }
            .onKeyPress(.rightArrow) { aller(1); return .handled }
            .onKeyPress(.space) { courant = nil; return .handled }
            .onKeyPress(.escape) { courant = nil; return .handled }
            .onAppear { focus = true }
        }
    }

    private var indice: Int { elements.firstIndex { $0.id == courant?.id } ?? 0 }
    private func aller(_ n: Int) { let k = indice + n; if elements.indices.contains(k) { courant = elements[k] } }

    private func colonne(_ a: PHAsset, _ t: LocalizedStringKey?) -> some View {
        VStack(spacing: 6) {
            PhotoZoomable(asset: a, partage: partage).id(a.id)
            if let t { Text(t).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

extension View {
    func apercu(_ courant: Binding<PHAsset?>, _ elements: [PHAsset]) -> some View {
        sheet(isPresented: Binding(get: { courant.wrappedValue != nil }, set: { if !$0 { courant.wrappedValue = nil } })) { Apercu(elements: elements, courant: courant) }
    }
}
