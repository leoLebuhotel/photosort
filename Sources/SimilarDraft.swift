// The photos similar to one being sorted, decided together: one by one in full, or all in a grid; each one kept, deleted or compressed.
// It's a draft: nothing is saved before "Next Photo", in the grid. Leaving the group changes nothing.
import Photos
import SwiftUI

struct SimilarDraft {
    let mainID: String              // the photo being sorted that led here, always first
    let ids: [String]
    let duplicates: Bool
    let best: String?
    private let previous: [String: Decision]
    private(set) var choices: [String: Decision]
    private(set) var stills: Set<String>             // Live Photos whose motion is removed, kept or compressed
    /// Among them, those whose motion only goes away because they are compressed: any other choice brings it back.
    private var byCompression: Set<String> = []
    /// The part that is kept of a video, kept or compressed.
    var trims: [String: Trim]
    /// The frame chosen as the new key photo of a Live Photo.
    var keyTimes: [String: Double]
    private struct Step { let choices: [String: Decision], stills: Set<String>, byCompression: Set<String>, trims: [String: Trim], keyTimes: [String: Double], openID: String? }
    private var undoStack: [Step] = []
    var openID: String? {                  // the photo open in full; nil: the grid
        didSet { if let openID { lastOpened = openID } else { gridSeen = true } }
    }
    private var lastOpened: String?
    private var gridSeen: Bool

    /// Coming back from the grid: the photo that was open.
    var resumeID: String { lastOpened ?? mainID }
    /// The group was just opened and nothing is chosen: leaving it loses nothing.
    var isPristine: Bool { !gridSeen && !canUndo }

    /// Everything is kept at first, except what already has a choice.
    init(mainID: String, ids: [String], grid: Bool = false, duplicates: Bool = false, best: String? = nil, previous: [String: Decision] = [:], stills: Set<String> = [], trims: [String: Trim] = [:], keyTimes: [String: Double] = [:]) {
        self.mainID = mainID
        self.ids = [mainID] + ids.filter { $0 != mainID }
        self.duplicates = duplicates
        self.best = best
        self.previous = previous
        choices = [:]
        self.stills = stills
        self.trims = trims
        self.keyTimes = keyTimes
        openID = grid ? nil : mainID
        gridSeen = grid
        for id in self.ids { store(id, previous[id] ?? Decision(choice: .keep)) }
    }

    func choice(_ id: String) -> Choice { choices[id]?.choice ?? .keep }
    var canUndo: Bool { !undoStack.isEmpty }

    private mutating func remember() { undoStack.append(Step(choices: choices, stills: stills, byCompression: byCompression, trims: trims, keyTimes: keyTimes, openID: openID)) }

    mutating func mark(_ id: String, _ c: Choice, setting: CompressionSetting? = nil) {
        remember()
        if c != .compress { restoreMotion(id) }
        store(id, Decision(choice: c, setting: setting))
    }

    /// A photo made still, with its picture untouched, is a photo kept without its motion; a video that is only trimmed, or a photo with another
    /// key photo, are kept too.
    private mutating func store(_ id: String, _ d: Decision) {
        choices[id] = d.setting == .still || d.setting?.isOnlyTrimmed == true || d.setting?.keyTime != nil ? Decision(choice: .keep) : d
        guard d.choice == .compress, let r = d.setting, r.keptFile == nil else { return }
        trims[id] = r.trim
        keyTimes[id] = r.keyTime
        if r.removesMotion != true { stills.remove(id); byCompression.remove(id) }
        else if stills.insert(id).inserted, !r.isUntouched { byCompression.insert(id) }
    }

    private mutating func restoreMotion(_ id: String) { if byCompression.remove(id) != nil { stills.remove(id) } }

    /// Removes the motion of a Live Photo, or puts it back, whatever the choice for the picture.
    mutating func toggleStill(_ id: String) {
        remember()
        byCompression.remove(id)
        if stills.remove(id) == nil { stills.insert(id) }
    }

    /// The full choice, motion included.
    func resolved(_ id: String) -> Decision {
        let d = choices[id] ?? Decision(choice: .keep)
        switch d.choice {
        case .delete: return d
        case .keep: return CompressionSetting.kept(still: stills.contains(id), trim: trims[id], keyTime: keyTimes[id]).map { Decision(choice: .compress, setting: $0) } ?? d
        case .compress: return stills.contains(id) ? Decision(choice: .compress, setting: (d.setting ?? CompressionSetting(quality: 60, maxSide: 0)).with(removesMotion: true)) : Decision(choice: .compress, setting: d.setting?.with(removesMotion: false).with(trim: trims[id]))
        }
    }

    /// Keeping everything leaves what was to be compressed as it was.
    mutating func markAll(_ c: Choice) {
        remember()
        for id in ids where choice(id) != c && !(c == .keep && choice(id) == .compress) { if c != .compress { restoreMotion(id) }; choices[id] = Decision(choice: c) }
    }

    mutating func undo() { if let a = undoStack.popLast() { (choices, stills, byCompression, trims, keyTimes, openID) = (a.choices, a.stills, a.byCompression, a.trims, a.keyTimes, a.openID) } }

    /// The next photo; after the last one, the grid.
    mutating func advance() {
        openID = openID.flatMap { ids.firstIndex(of: $0) }.flatMap { ids.indices.contains($0 + 1) ? ids[$0 + 1] : nil }
        if openID == nil { lastOpened = nil }
    }

    /// What will be saved. A deleted photo remembers the one that stays: Photo Sort checks that it is still there right before deleting.
    func decisions(present: Set<String>, reason: Reason? = nil) -> [String: Decision] {
        let l = ids.filter { present.contains($0) }, keptIDs = l.filter { choice($0) == .keep }
        let survivor = keptIDs.first { $0 == best } ?? keptIDs.first ?? l.first { choice($0) == .compress }
        var m: [String: Decision] = [:]
        for id in l {
            var d = resolved(id)
            if d.choice == .delete {
                // none of them stays: it is deleted for its own sake
                d.reason = survivor == nil ? (id == mainID ? reason : nil) : duplicates ? .duplicate : .similar
                d.reference = survivor
            } else if id != mainID, let x = previous[id], x.choice == d.choice, x.setting == d.setting { continue }
            m[id] = d
        }
        return m
    }
}

/// The grid: every photo at once. Its choice is under each one; a click on the picture opens it in full.
struct DraftGrid: View {
    let draft: SimilarDraft
    let items: [PHAsset]
    @Binding var hovered: String?
    let open: (PHAsset) -> Void
    let press: LivePress                     // L or the mouse button held down: the Live Photo under the pointer plays
    let mark: (PHAsset, Choice) -> Void
    let toggleStill: (PHAsset) -> Void
    let markAll: (Choice) -> Void
    let oneByOne: () -> Void
    let leave: () -> Void
    let confirm: () -> Void
    @Environment(Library.self) private var library

    private let spacing: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Choose Keep or Delete under each photo. Click a photo to see it in full.").font(.callout).foregroundStyle(.secondary)
                Button(action: oneByOne) {
                    HStack(spacing: 6) {
                        Label("One by One", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                        Text(Action.grid.shortcutKey.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .help("See them one by one, in full")
            }
            .padding(.top, 12).padding(.horizontal, 20)
            GeometryReader { g in
                let zone = CGSize(width: g.size.width - 40, height: g.size.height - 28), (c, h) = bestLayout(zone)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: c), spacing: spacing) {
                        ForEach(Array(items.enumerated()), id: \.element.localIdentifier) { i, a in tile(a, i + 1).frame(height: h) }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            bottomBar
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    /// Photos as large as possible, all visible; if there are too many, the grid scrolls.
    private func bestLayout(_ s: CGSize) -> (Int, CGFloat) {
        let n = max(1, items.count), aspect = items.first.map { CGFloat(max(1, $0.pixelWidth)) / CGFloat(max(1, $0.pixelHeight)) } ?? 1
        var bestFit: (c: Int, h: CGFloat, size: CGFloat) = (1, 0, 0)
        for c in 1...n {
            let l = (s.width - spacing * CGFloat(c - 1)) / CGFloat(c), rowCount = (n + c - 1) / c
            let h = (s.height - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount)
            if l < 285 && c > 1 { break }
            let t = min((l - 16) / aspect, h - 60)
            if t > bestFit.size { bestFit = (c, h, t) }
        }
        if bestFit.size >= 150 { return (bestFit.c, bestFit.h) }
        return (max(1, Int((s.width + spacing) / (285 + spacing))), 270)
    }

    private func tile(_ a: PHAsset, _ n: Int) -> some View {
        let id = a.localIdentifier, e = draft.choice(id), live = a.mediaSubtypes.contains(.photoLive), isStill = draft.stills.contains(id), color: Color = e == .keep ? .green : e == .delete ? .red : .blue
        return VStack(spacing: 8) {
            Button { if !live || !press.hasPlayed { open(a) } } label: {
                PhotoView(asset: a)
                    .opacity(e == .delete ? 0.4 : 1)
                    .overlay { if press.isPlaying && hovered == id && live { LiveMotion(asset: a, isPlaying: true, sound: true) } }
                    .overlay(alignment: .topLeading) { badges(a, n).padding(4) }
                    .overlay(alignment: .topTrailing) {
                        if hovered == id { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.bold)).padding(7).background(.regularMaterial, in: Circle()).padding(4) }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .holdToPlay(press, isLive: live)
            .help("See this photo in full, with every sorting command (Space)")
            .accessibilityLabel(Format.description(a))
            HStack(spacing: 6) {
                StateButton("Delete", "trash", .red, e == .delete) { mark(a, .delete) }
                StateButton("Keep", "checkmark", .green, e == .keep) { mark(a, .keep) }
                StateButton(nil, "arrow.down.right.and.arrow.up.left", .blue, e == .compress) { mark(a, .compress) }
                    .disabled(library.isProtected(id))
                    .help(library.isProtected(id) ? "Protected: never compressed" : "Compress (↓)").accessibilityLabel("Compress")
                if live && library.sizes(a).raw == 0 {
                    StateButton(nil, isStill ? "livephoto.slash" : "livephoto", .orange, isStill) { toggleStill(a) }
                        .disabled(library.isProtected(id))
                        .help(isStill ? "The motion will be removed. Click to keep it (L)." : "Remove the motion, keep the picture (L). Hold L or the photo to watch it, with sound.")
                        .accessibilityLabel("Remove Live Photo Motion")
                }
            }
        }
        .padding(8)
        .background(e == .delete ? AnyShapeStyle(.red.opacity(0.08)) : AnyShapeStyle(.background), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.75), lineWidth: 2).allowsHitTesting(false))
        .onHover { if $0 { hovered = id } else if hovered == id { hovered = nil } }
    }

    private func badges(_ a: PHAsset, _ n: Int) -> some View {
        let id = a.localIdentifier
        return HStack(spacing: 5) {
            if n < 10 { Text(verbatim: "\(n)").foregroundStyle(.secondary) }
            if id == draft.mainID { Text("Main Photo") }
            if id == draft.best { Text("Best") }
            if library.sizes(a).raw > 0 { Text("RAW") }
            if draft.keyTimes[id] != nil { Image(systemName: "photo.badge.checkmark").help("New key photo").accessibilityLabel("New key photo") }
            if a.mediaType == .video { Text(Format.duration(a.duration)) }
            if library.isFavorite(a) { Image(systemName: "heart.fill").accessibilityLabel("Favorite") }
        }
        .font(.caption.weight(.semibold)).lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
    }

    private var bottomBar: some View {
        let deleted = items.filter { draft.choice($0.localIdentifier) == .delete }, o = items.reduce(Int64(0)) { $0 + library.gain($1, draft.resolved($1.localIdentifier)) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if deleted.count == items.count { Label("Nothing is kept", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                else { Text(deleted.isEmpty ? String(localized: "Everything is kept") : String(localized: "Keep \(Format.number(items.count - deleted.count)), delete \(Format.number(deleted.count)) · \(Format.size(o))")) }
                Text("Nothing is decided until you click Next Photo.").font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Main Photo Only") { leave() }.help("Leave the similar photos as they are and decide only on the main photo (Esc)")
            Divider().frame(height: 22)
            Button("Delete All") { markAll(.delete) }
            Button("Keep All") { markAll(.keep) }
            Button("Next Photo") { confirm() }.buttonStyle(.borderedProminent).help("Save these choices and go to the next photo (Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }
}

/// A choice under a photo: filled with its color when it is the photo's current one.
private struct StateButton: View {
    let title: LocalizedStringKey?, icon: String, color: Color, isActive: Bool, action: () -> Void
    init(_ t: LocalizedStringKey?, _ i: String, _ c: Color, _ a: Bool, _ f: @escaping () -> Void) { title = t; icon = i; color = c; isActive = a; action = f }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).fontWeight(.semibold).foregroundStyle(isActive ? .white : color)
                if let title { Text(title).fontWeight(isActive ? .semibold : .regular) }
            }
            .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal: title == nil, vertical: true)
            .frame(maxWidth: title == nil ? nil : .infinity)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .foregroundStyle(isActive ? .white : .primary)
            .background(isActive ? AnyShapeStyle(color) : AnyShapeStyle(.quaternary.opacity(0.6)), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
