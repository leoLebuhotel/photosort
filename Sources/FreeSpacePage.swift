// Frees space without deleting anything: the motion of Live Photos, hidden originals, big videos, RAW files.
import Photos
import SwiftUI

enum SpaceKind: String, CaseIterable, Identifiable {
    case live, hiddenOriginal, videos, raw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: return String(localized: "Live Photos")
        case .hiddenOriginal: return String(localized: "Edited Items")
        case .videos: return String(localized: "Videos")
        case .raw: return String(localized: "RAW + JPEG")
        }
    }
    var detail: String {
        switch self {
        case .live: return String(localized: "Turn Live Photos into still photos: choose which ones. Only the motion and sound go. The picture stays untouched, and edits and portrait blur can still be changed.")
        case .hiddenOriginal: return String(localized: "Photos keeps a hidden original of everything you edited. Remove it and keep the version you see; the edit can no longer be undone.")
        case .videos: return String(localized: "Make large videos smaller. Choose a setting, then the videos.")
        case .raw: return String(localized: "Photos taken in two files. Keep just one of them, untouched.")
        }
    }
}

struct FreeSpacePage: View {
    @Environment(Library.self) private var library
    @Environment(Navigation.self) private var nav
    @AppStorage("compress1080p") private var includes1080p = false
    @State private var kind: SpaceKind = .live
    @State private var selection: Set<String> = []
    @State private var previewed: PHAsset?
    @State private var preset = 1
    @State private var keptFile: KeptFile = .jpeg

    var body: some View {
        let all = eligible, hidden = kind == .live ? library.leftBehind(all) : [], first = Set(hidden.map(\.id)), l = hidden + all.filter { !first.contains($0.id) }
        let total = l.reduce(Int64(0)) { $0 + gain($1) }
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Picker("Kind", selection: $kind) { ForEach(SpaceKind.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
                Text(kind.detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
                if kind == .videos { Picker("Setting", selection: $preset) { ForEach(Compressor.videoPresets.indices, id: \.self) { Text(Compressor.videoTitle(Compressor.videoPresets[$0])).tag($0) } }.pickerStyle(.segmented).fixedSize() }
                if kind == .raw { Picker("Keep", selection: $keptFile) { Text("JPEG").tag(KeptFile.jpeg); Text("RAW").tag(KeptFile.raw) }.pickerStyle(.segmented).fixedSize() }
            }
            .padding(.vertical, 16)
            if !hidden.isEmpty { leftBehindCard(hidden) }
            if l.isEmpty {
                ContentUnavailableView("Nothing Here", systemImage: "checkmark.circle", description: Text(kind == .videos && !includes1080p ? "Videos at 1080p or below keep their full quality. You can change this in Settings." : "Nothing to free up in this category."))
            } else {
                ScrollView {
                    PhotoGrid(items: l, selection: $selection, previewed: $previewed) { a in
                        if kind == .live && library.hidesMotion(a) { Text("Hidden motion · \(Format.size(gain(a)))") } else { Text("Frees \(Format.size(gain(a)))") }
                    }.padding(20)
                }
                HStack(spacing: 12) {
                    Button(selection.count == l.count ? "Deselect All" : "Select All") { toggleAll(l) }.keyboardShortcut("a").help("Select or deselect everything (⌘A or Ctrl-A)")
                        .background { Button("Select All") { toggleAll(l) }.keyboardShortcut("a", modifiers: .control).hidden().accessibilityHidden(true) }
                    Text("\(Format.n(l.count, .item)), up to \(Format.size(total))").foregroundStyle(.secondary)
                    Spacer()
                    let c = l.filter { selection.contains($0.id) }
                    Button(c.isEmpty ? String(localized: "Add to Review") : String(localized: "Add \(Format.number(c.count)) to Review · \(Format.size(c.reduce(0) { $0 + gain($1) }))")) { addToReview(c) }
                        .buttonStyle(.borderedProminent).disabled(c.isEmpty).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
        .navigationTitle("Free Up Space")
        .navigationSubtitle("")
        .previewSheet($previewed, l)
        .onChange(of: kind) { selection = [] }
    }

    /// Photos made still by an earlier version, whose motion Photos kept: one click selects them. The other hidden motions are only shown.
    private func leftBehindCard(_ l: [PHAsset]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "livephoto.slash").font(.title2).foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Already made still, but the motion is still hidden inside: \(Format.n(l.count, .photo)) · \(Format.size(l.reduce(0) { $0 + gain($1) }))").fontWeight(.medium)
                Text("An earlier version of Photo Sort didn't really remove it. The picture won't change.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Select Them") { selection = Set(l.map(\.id)) }
        }
        .padding(14).background(.background.secondary, in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 20)
    }

    /// The biggest gains first; never what is protected, or already marked to compress or delete.
    private var eligible: [PHAsset] {
        library.sizesByID.compactMap { id, f -> (PHAsset, Int64)? in
            let isEligible: Bool = switch kind {
            case .live: f.live > 0 && f.raw == 0
            case .hiddenOriginal: f.hiddenOriginal > 200_000
            case .videos: true
            case .raw: f.raw > 0 && f.jpeg > 0
            }
            guard isEligible, let a = library.asset(id), !library.isProtected(id), library.choice(id) == nil || library.choice(id) == .keep else { return nil }
            if kind == .videos && a.mediaType != .video { return nil }
            if kind == .raw && a.hasAdjustments { return nil }
            if kind == .live && f.hiddenOriginal > 0 && !a.hasAdjustments { return nil }
            if kind == .hiddenOriginal && a.mediaSubtypes.contains(.photoDepthEffect) { return nil }     // the blur of a portrait would be frozen
            let g = gain(a)
            return g > max(100_000, f.total / 20) ? (a, g) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }.map(\.0)
    }

    private func setting(_ a: PHAsset) -> CompressionSetting? {
        switch kind {
        case .live: return .still
        case .hiddenOriginal: return .withoutOriginal
        case .videos:                                   // 1080p or below: only if the app's settings allow it, and without changing the size
            let r = Compressor.videoPresets[preset]
            return max(a.pixelWidth, a.pixelHeight) > 1920 ? r : includes1080p ? CompressionSetting(quality: r.quality, maxSide: 0) : nil
        case .raw: return CompressionSetting(quality: 100, maxSide: 0, keptFile: keptFile)
        }
    }

    private func gain(_ a: PHAsset) -> Int64 {
        guard let r = setting(a) else { return 0 }
        let f = library.sizes(a)
        return max(0, f.total - Compressor.estimate(a, r, f))
    }

    private func toggleAll(_ l: [PHAsset]) { selection = selection.count == l.count ? [] : Set(l.map(\.id)) }

    private func addToReview(_ l: [PHAsset]) {
        library.decide(Dictionary(uniqueKeysWithValues: l.compactMap { a in setting(a).map { (a.id, Decision?.some(Decision(choice: .compress, setting: $0))) } }))
        selection = []
    }
}
