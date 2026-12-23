// Similar photos and duplicates, one group at a time. The recommended photo is on the left, large, always visible.
// Only those that really look like it are suggested for deletion; the others stay.
// ↓ or Return: confirm; →: keep all; ←: delete all; 1…9: change one photo; Space: compare in full size.
import Photos
import SwiftUI

struct GroupsPage: View {
    let duplicates: Bool
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(Navigation.self) private var nav
    @State private var list: [PhotoGroup] = []
    @State private var position = 0
    @State private var kept: Set<String> = []
    @State private var compared: PHAsset?
    @State private var hovered: String?
    @State private var decided: [Int: [String]] = [:]
    @AppStorage("showFaces") private var showsFaces = true
    @FocusState private var focus: Bool

    private var group: PhotoGroup? { position < list.count ? list[position] : nil }
    private func items(_ g: PhotoGroup) -> [PHAsset] { ([g.best] + g.ids.filter { $0 != g.best }).compactMap { library.asset($0) } }

    var body: some View {
        Group {
            if let g = group { scene(g) } else if analysis.isComparing || (analysis.isRunning && list.isEmpty) {
                ContentUnavailableView { ProgressView() } description: { Text("Looking for photos that look alike…") }
            } else {
                ContentUnavailableView {
                    Label(duplicates ? "No Duplicates Left" : "No Similar Photos Left", systemImage: "checkmark.circle")
                } description: { Text("New photos are checked automatically.") } actions: {
                    if library.pending.count > 0 { Button("Review \(Format.n(library.pending.count, .item))") { nav.destination = .review }.buttonStyle(.borderedProminent) }
                }
            }
        }
        .navigationTitle(duplicates ? Text("Duplicates") : Text("Similar Photos"))
        .navigationSubtitle(group == nil ? "" : String(localized: "Group \(Format.number(position + 1)) of \(Format.number(list.count))"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { library.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!library.canUndo).help("Undo the last choice (↑ or ⌘Z)")
                Toggle(isOn: $showsFaces) { Label("Faces", systemImage: "face.smiling") }.help("Show faces close up")
            }
        }
        .focusable().focused($focus).focusEffectDisabled()
        .onKeyPress(phases: .down, action: handleKey)
        .onAppear { prepare(); DispatchQueue.main.async { focus = true } }
        .onChange(of: analysis.isComparing) { if !analysis.isComparing { mergeNew() } }
        .onChange(of: library.undone.n) { returnTo() }
    }

    private func scene(_ g: PhotoGroup) -> some View {
        let l = items(g)
        return VStack(spacing: 0) {
            if let compared, let firstItem = l.first {
                CompareView(a: firstItem, b: compared) { self.compared = nil }.padding(.bottom, -90)
            } else {
                GeometryReader { geo in
                    HStack(alignment: .top, spacing: 14) {
                        if let a = l.first { tile(a, 1, g, isLarge: true).frame(width: geo.size.width * (l.count == 2 ? 0.5 : 0.46)) }
                        ScrollView {
                            let c = l.count <= 3 ? 1 : l.count <= 7 ? 2 : 3
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: c), spacing: 12) {
                                ForEach(Array(l.dropFirst().enumerated()), id: \.element.localIdentifier) { i, a in
                                    tile(a, i + 2, g, isLarge: false).frame(height: c == 1 ? (geo.size.height - 12 * CGFloat(l.count - 2)) / CGFloat(max(1, l.count - 1)) - 2 : max(170, (geo.size.width * 0.5 / CGFloat(c)) * 0.86))
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            bottomBar(g, l)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func tile(_ a: PHAsset, _ n: Int, _ g: PhotoGroup, isLarge: Bool) -> some View {
        let id = a.localIdentifier, isKept = kept.contains(id)
        return Button { toggleKept(id) } label: {
            VStack(spacing: 6) {
                PhotoView(asset: a)
                    .opacity(isKept ? 1 : 0.45)
                    .overlay(alignment: .bottomTrailing) { if showsFaces && a.mediaType == .image, let v = analysis.faces(id).max(by: { $0.h < $1.h }), v.h > 0.03 { FaceCloseUp(asset: a, face: v).frame(width: isLarge ? 110 : 56, height: isLarge ? 110 : 56).padding(6) } }
                HStack(spacing: 6) {
                    Image(systemName: isKept ? "checkmark.circle.fill" : "trash.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, isKept ? .green : .red).font(.title3)
                    Text(isKept ? "Keep" : "Delete").fontWeight(.medium)
                    if id == g.best { Text("Best").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(.tint.opacity(0.18), in: Capsule()) }
                    if library.isFavorite(a) { Image(systemName: "heart.fill").foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if isLarge || n < 10 { Text(verbatim: isLarge ? "\(Format.time(a.creationDate)) · \(a.pixelWidth) × \(a.pixelHeight) · \(Format.size(library.size(a)))" : "\(n)").foregroundStyle(.secondary).lineLimit(1) }
                }
                .font(.callout)
            }
            .padding(8)
            .background(isKept ? AnyShapeStyle(.background) : AnyShapeStyle(.red.opacity(0.08)), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isKept ? Color.green.opacity(0.7) : .red.opacity(0.35), lineWidth: isKept ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { hovered = id } }
        .accessibilityLabel(Format.description(a) + (id == g.best ? ", " + String(localized: "Best") : ""))
        .accessibilityValue(isKept ? "Keep" : "Delete")
        .accessibilityHint("Switches between keep and delete")
    }

    private func bottomBar(_ g: PhotoGroup, _ l: [PHAsset]) -> some View {
        let deleted = l.filter { !kept.contains($0.localIdentifier) }, o = deleted.reduce(Int64(0)) { $0 + library.size($1) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.date(l.first?.creationDate)).font(.callout.weight(.medium))
                if kept.isEmpty { Label("Nothing is kept", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                else { Text(deleted.isEmpty ? String(localized: "Everything is kept") : String(localized: "Keep \(Format.number(l.count - deleted.count)), delete \(Format.number(deleted.count)) · \(Format.size(o))")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Compare") { compare() }.help("Compare in full size (Space)").disabled(l.count < 2)
            Button("Keep All") { decideAll(keep: true) }.help("Keep the whole group (→)")
            Button("Confirm") { confirm() }.buttonStyle(.borderedProminent).help("Confirm this group (↓ or Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Actions

    private func handleKey(_ k: KeyPress) -> KeyPress.Result {
        guard k.modifiers.isDisjoint(with: [.command, .option, .control]), let g = group else { return .ignored }
        switch k.key {
        case .downArrow, .return: confirm()
        case .rightArrow: decideAll(keep: true)
        case .leftArrow: decideAll(keep: false)
        case .upArrow: library.undo()
        case .space: compare()
        case .escape: if compared == nil { return .ignored }; compared = nil
        default:
            guard let n = Int(k.characters), n >= 1 else { return .ignored }
            let l = items(g)
            if n <= l.count { toggleKept(l[n - 1].localIdentifier) }
        }
        return .handled
    }

    private func compare() {
        guard compared == nil, let g = group else { compared = nil; return }
        let l = items(g).dropFirst()
        compared = l.first { $0.localIdentifier == hovered } ?? l.first
    }

    private func toggleKept(_ id: String) { if kept.contains(id) { kept.remove(id) } else { kept.insert(id) } }

    private func decideAll(keep g: Bool) {
        guard let x = group else { return }
        kept = g ? Set(x.ids) : []
        confirm()
    }

    private func confirm() {
        guard let g = group else { return }
        let l = items(g).map(\.localIdentifier)
        // the copy that stays is checked in Photos right before the others are deleted
        let ref = kept.contains(g.best) ? g.best : l.first { kept.contains($0) }
        var m: [String: Decision?] = [:]
        for id in l {
            if kept.contains(id) { if library.choice(id) != .compress { m[id] = Decision(choice: .keep) } }
            else { m[id] = Decision(choice: .delete, reason: duplicates ? .duplicate : .similar, reference: ref) }
        }
        decided[position] = l
        library.decide(m)
        compared = nil
        position += 1
        suggest()
    }

    private func prepare() {
        list = analysis.openGroups(library, duplicates: duplicates).sorted { gain($0) > gain($1) }
        position = 0
        decided = [:]
        suggest()
    }

    /// An analysis has just finished: the groups already done and the one on screen don't move.
    private func mergeNew() {
        if list.isEmpty { return prepare() }
        let seen = Set(list.prefix(position + 1).flatMap(\.ids))
        list = Array(list.prefix(position + 1)) + analysis.openGroups(library, duplicates: duplicates).filter { seen.isDisjoint(with: $0.ids) }.sorted { gain($0) > gain($1) }
    }

    private func gain(_ g: PhotoGroup) -> Int64 { g.removable.reduce(0) { $0 + (library.asset($1).map { library.size($0) } ?? 0) } }

    private func suggest() {
        guard let g = group else { kept = []; return }
        kept = Set(g.ids.filter { !g.removable.contains($0) || library.choice($0) == .keep || library.choice($0) == .compress })
        Images.preload(list.dropFirst(position + 1).prefix(1).flatMap { items($0) }, pixels: 1024)
    }

    private func returnTo() {
        let ids = Set(library.undone.ids)
        guard let p = decided.filter({ !ids.isDisjoint(with: $0.value) }).keys.max() else { return }
        decided[p] = nil
        position = p
        compared = nil
        suggest()
    }
}

/// The largest face, close up: closed eyes and blur show right away.
struct FaceCloseUp: View {
    let asset: PHAsset
    let face: FaceBox
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill) } else { Color.clear }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { if image != nil { RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.8), lineWidth: 1.5) } }
        .shadow(color: .black.opacity(image == nil ? 0 : 0.3), radius: 4)
        .accessibilityHidden(true)
        .task(id: asset.localIdentifier) {
            let a = asset, v = face
            image = nil
            let im = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let i = Images.local(a, maxSide: 2048) else { return nil }
                let L = Double(i.width), H = Double(i.height), c = max(v.w * L, v.h * H) * 1.5
                return i.cropping(to: CGRect(x: v.x * L - c / 2, y: (1 - v.y) * H - c / 2, width: c, height: c).intersection(CGRect(x: 0, y: 0, width: L, height: H)))
            }.value
            if !Task.isCancelled { image = im }
        }
    }
}
