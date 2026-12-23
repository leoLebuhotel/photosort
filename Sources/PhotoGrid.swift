// A grid of thumbnails as in Photos: click to select, ⌘ or ⇧ click for several, double-click or Space to see it bigger.
import Photos
import SwiftUI

struct PhotoGrid<Detail: View>: View {
    let items: [PHAsset]
    @Binding var selection: Set<String>
    /// True: a single click checks or unchecks (suggestions). False: the usual Mac selection.
    var checkable = false
    @Binding var previewed: PHAsset?
    @ViewBuilder var detail: (PHAsset) -> Detail
    @Environment(Library.self) private var library
    @State private var anchorID: String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 190), spacing: 10)], spacing: 12) {
            ForEach(items) { a in
                let id = a.localIdentifier, isSelected = selection.contains(id)
                Button { click(id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { PhotoView(asset: a, fills: true, allowsNetwork: false) }
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .bottomLeading) { badges(a) }
                            .overlay(alignment: .topTrailing) {
                                if checkable { Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette).foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.35)).font(.title3).shadow(radius: 2).padding(6) }
                            }
                            .overlay { if isSelected { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3) } }
                            .opacity(checkable && !isSelected ? 0.55 : 1)
                        detail(a).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded { previewed = a })
                .contextMenu { Button("Preview") { previewed = a } }
                .accessibilityLabel(Format.description(a))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityAction(named: "Preview") { previewed = a }
            }
        }
    }

    private func badges(_ a: PHAsset) -> some View {
        HStack(spacing: 4) {
            if library.isFavorite(a) { Image(systemName: "heart.fill") }
            if a.mediaType == .video { Text(Format.duration(a.duration)) }
        }
        .font(.caption2.weight(.semibold)).foregroundStyle(.white).shadow(color: .black, radius: 2).padding(6)
    }

    private func click(_ id: String) {
        let m = NSEvent.modifierFlags
        if m.contains(.shift), let anchorID, let i = items.firstIndex(where: { $0.id == anchorID }), let j = items.firstIndex(where: { $0.id == id }) {
            let range = Set(items[min(i, j)...max(i, j)].map(\.id))
            if checkable && !selection.contains(anchorID) { selection.subtract(range) } else { selection.formUnion(range) }
            return
        }
        anchorID = id
        if checkable || m.contains(.command) { if selection.contains(id) { selection.remove(id) } else { selection.insert(id) } }
        else { selection = selection == [id] ? [] : [id] }
    }
}

/// See it bigger, go from one photo to the next, with the photo that stays next to it when there is one.
struct PreviewSheet: View {
    let items: [PHAsset]
    @Binding var current: PHAsset?
    @Environment(Library.self) private var library
    @State private var sharedZoom = SharedZoom()
    @State private var playback = VideoPlayback()
    @FocusState private var focus: Bool

    var body: some View {
        if let a = current {
            let ref = library.decisions[a.localIdentifier]?.reference.flatMap { library.asset($0) }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if a.mediaType == .video { ZStack(alignment: .bottom) { VideoView(asset: a, playback: playback); VideoControls(playback: playback).padding(12) } }
                    else { column(a, ref == nil ? nil : "This one") }
                    if let ref { column(ref, "The one you keep") }
                }
                .padding(16)
                HStack {
                    Button { step(-1) } label: { Label("Previous", systemImage: "chevron.left") }.disabled(index == 0)
                    Button { step(1) } label: { Label("Next", systemImage: "chevron.right") }.disabled(index == items.count - 1)
                    Text("\(Format.date(a.creationDate)) \(Format.time(a.creationDate)) · \(Format.size(library.size(a)))").foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { current = nil }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
            .frame(minWidth: 860, idealWidth: 1100, minHeight: 600, idealHeight: 760)
            .focusable().focused($focus).focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            .onKeyPress(.space) { current = nil; return .handled }
            .onKeyPress(.escape) { current = nil; return .handled }
            .onAppear { focus = true }
        }
    }

    private var index: Int { items.firstIndex { $0.id == current?.id } ?? 0 }
    private func step(_ n: Int) { let k = index + n; if items.indices.contains(k) { current = items[k] } }

    private func column(_ a: PHAsset, _ t: LocalizedStringKey?) -> some View {
        VStack(spacing: 6) {
            ZoomablePhoto(asset: a, sharedZoom: sharedZoom).id(a.id)
            if let t { Text(t).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

extension View {
    func previewSheet(_ current: Binding<PHAsset?>, _ items: [PHAsset]) -> some View {
        sheet(isPresented: Binding(get: { current.wrappedValue != nil }, set: { if !$0 { current.wrappedValue = nil } })) { PreviewSheet(items: items, current: current) }
    }
}
