// The sorting page: one photo at a time, in full. ← delete, → keep, ↓ compress, ↑ undo; RAW + JPEG: R or J to keep just one, → for both; Space or Z: zoom (video: pause); Live Photo: L or K.
// A choice counts right away, without waiting for the animation to end: it's possible to go as fast as one likes.
import Photos
import SwiftUI

/// When to take a break: never, after a number of items, after some time or once some space is freed.
enum Goal: String, CaseIterable, Identifiable {
    case noGoal, n25, n100, minutes10, gb5
    var id: String { rawValue }
    var title: String {
        switch self {
        case .noGoal: return String(localized: "No Goal")
        case .n25: return String(localized: "25 Items")
        case .n100: return String(localized: "100 Items")
        case .minutes10: return String(localized: "10 Minutes")
        case .gb5: return String(localized: "Free Up 5 GB")
        }
    }
}

struct SortPage: View {
    let source: Source
    /// Start from this one, if it is there.
    var first: String? = nil
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(Navigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("goal") private var goal: Goal = .noGoal

    @State private var queue: [String] = []
    @State private var position = 0
    @State private var isReady = false
    @State private var dragOffset: CGSize = .zero
    @State private var leaving: [LeavingItem] = []
    @State private var zoom = false
    @State private var zoomStart: CGPoint?
    @State private var compared: PHAsset?
    @State private var draft: SimilarDraft?                       // the photo and the similar ones, decided together
    @State private var hovered: String?                 // in the grid: the photo under the pointer, the one the keys act on
    @State private var decidedTogether: Set<String> = []   // photos decided along with their similar ones: undo comes back to them
    @State private var compression: PHAsset?
    @State private var album: PHAsset?
    @State private var hoversLive = false              // pointer on "LIVE": the motion plays, without sound
    @State private var livePress = LivePress()             // L, or the mouse button on the photo, held down: it plays, with sound
    @State private var stills: Set<String> = []         // Live Photos whose motion is removed, whatever the choice that follows
    @State private var trims: [String: Trim] = [:]      // the part that is kept of a video, whatever the choice that follows
    @State private var keyTimes: [String: Double] = [:] // Live Photos with another key photo: the frame that takes its place, in seconds
    @State private var choosingKey: String?             // the strip with the frames of this one is open
    @State private var keyPicture = KeyPicture()
    @State private var keyStrip = StripContent()
    @State private var message: String?
    @State private var playback = VideoPlayback()
    @State private var strip = StripContent()
    @State private var key = UUID()
    @State private var session = Session()
    @State private var pause = false
    @FocusState private var focus: Bool
    private let threshold: CGFloat = 110

    /// A photo on its way out, while the next one is already there.
    private struct LeavingItem: Identifiable { let id = UUID(); let asset: PHAsset; let direction: Choice; let picture: CGImage? }
    private struct Session { var start = Date(); var deleted = 0, kept = 0, compressed = 0; var space: Int64 = 0; var n: Int { deleted + kept + compressed } }

    private var subtitle: String {
        guard current != nil else { return "" }
        if let draft {
            let n = Format.number(draft.ids.count)
            guard let i = draft.openID.flatMap({ draft.ids.firstIndex(of: $0) }) else { return draft.duplicates ? String(localized: "This photo and its duplicates: \(n)") : String(localized: "This photo and the similar ones: \(n)") }
            return String(localized: "Similar photo \(Format.number(i + 1)) of \(n)")
        }
        let n = Format.n(remaining, .item)
        return suggestion == nil ? "\(n) · \(nav.filter.order.title)" : n
    }

    private var suggestion: Reason? { if case let .suggestion(r) = source { r } else { nil } }
    private var isPeopleSource: Bool { if case .people = source { true } else { false } }
    private var isPlaceSource: Bool { if case .place = source { true } else { false } }
    private func leavePage() { nav.destination = suggestion != nil ? .suggestions : isPeopleSource ? .people : isPlaceSource ? .places : .home }

    /// Suggestions keep their own order: the surest ones first. The filter and the sorting order don't apply to them.
    private func loadQueue() -> [String] { suggestion.map { analysis.suggestions($0, library) } ?? library.queue(source, nav.filter) }

    /// The photo being sorted, the one whose turn it is.
    private var mainAsset: PHAsset? { position < queue.count ? library.asset(queue[position]) : nil }
    /// The photo shown in full: the one being sorted, or the one opened from the grid.
    private var current: PHAsset? { draft?.openID.flatMap { library.asset($0) } ?? mainAsset }
    private var onGrid: Bool { draft != nil && draft?.openID == nil }
    /// The one the keys and the menus act on.
    private var target: PHAsset? { onGrid ? hovered.flatMap { library.asset($0) } : current }
    private var remaining: Int { max(0, queue.count - position) }

    var body: some View {
        Group {
            if let a = current {
                if pause { sessionSummary } else if let draft, draft.openID == nil { gridPage(draft) } else { scene(a) }
            } else if isReady { finishedPage }
        }
        .navigationTitle(library.title(source))
        .navigationSubtitle(subtitle)
        .toolbar { toolbarItems }
        .inspector(isPresented: Binding(get: { nav.showsInfo && current != nil && !onGrid }, set: { nav.showsInfo = $0 })) {
            if let a = current { InfoPanel(asset: a).inspectorColumnWidth(min: 220, ideal: 260, max: 340) }
        }
        .focusable()
        .focused($focus)
        .focusEffectDisabled()
        .onKeyPress(phases: .all, action: handleKey)
        .overlay(alignment: .top) {
            if let message { Text(message).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(.top, 52).transition(.opacity).allowsHitTesting(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in livePress.stop() }
        .onChange(of: livePress.isPlaying) { if livePress.isPlaying && (zoom || compared != nil) { closeOverlay() } }
        .sheet(item: $compression, onDismiss: { focus = true }) { a in
            CompressionPanel(asset: a, removesMotion: compressesStill(a), trim: trim(a)) { r in choose(.compress, setting: r, on: a) }
        }
        .sheet(item: $album, onDismiss: { focus = true }) { a in AlbumPicker(assets: [a]) { showMessage($0) } }
        .onAppear {
            nav.connect(key) { perform($0) }
            if !isReady { prepare() }
            DispatchQueue.main.async { focus = true }
        }
        .onDisappear { leaveDraft(); nav.disconnect(key); Images.stopPreloading(); playback.close(); keyPicture.close() }
        .onChange(of: nav.filter) { if suggestion == nil { prepare() } }
        .onChange(of: library.l.allIDs.count) { mergeNew() }
        .onChange(of: library.undone.n) { returnTo(library.undone.ids) }
        .onChange(of: position) { preload() }
        .onChange(of: mainAsset?.localIdentifier) { leaveDraft() }
        .task(id: message) {
            guard message != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { message = nil } }
        }
    }

    // MARK: - The photo

    private func scene(_ a: PHAsset) -> some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor).ignoresSafeArea()
            if let compared {
                CompareView(a: a, b: compared, title: compared.localIdentifier == draft?.mainID ? "Main Photo" : "The similar one", bottomInset: 176, choice: draft.map { l in { l.choice($0) } }) { self.compared = nil }
            } else if zoom && a.mediaType == .image {
                ZoomablePhoto(asset: a, start: zoomStart, picture: newPicture(a))
            } else {
                card(a)
            }
            ForEach(leaving) { p in
                LeavingPhoto(asset: p.asset, picture: p.picture, direction: p.direction) { leaving.removeAll { $0.id == p.id } }.padding(margins(p.asset)).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { controls(a).padding(.bottom, 16).padding(.horizontal, 16) }
        .overlay(alignment: .top) { if !zoom && compared == nil { DetailStrip(asset: a, picture: newPicture(a)).padding(.top, 10).padding(.horizontal, 16) } }
        .overlay(alignment: .topTrailing) {
            if (zoom || compared != nil) {
                Button { closeOverlay() } label: { Image(systemName: "xmark").padding(4) }.buttonStyle(.bordered).buttonBorderShape(.circle).padding(14).help("Close (Esc)").accessibilityLabel("Close")
            }
        }
        .clipped()
    }

    private let margins = EdgeInsets(top: 50, leading: 24, bottom: 96, trailing: 24)       // room for the details above, and the buttons below

    /// Room for the strip too, when there is one. With similar photos under it too, there are two rows above the buttons.
    private func margins(_ a: PHAsset) -> EdgeInsets {
        var m = margins
        if canTrim(a) || isChoosingKey(a) { m.bottom = draft != nil || !similarPhotos(a).isEmpty ? 206 : 134 }
        return m
    }

    private func card(_ a: PHAsset) -> some View {
        GeometryReader { g in
            let t = photoFrame(a, g.size)
            ZStack {
                if a.mediaType == .video { VideoView(asset: a, playback: playback, trim: trim(a)) }
                else {
                    let picture = newPicture(a)
                    PhotoView(asset: a).opacity(picture == nil ? 1 : 0)
                    if let picture { Image(decorative: picture, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
                    if isLive(a) { LiveMotion(asset: a, isPlaying: hoversLive || livePress.isPlaying, sound: livePress.isPlaying) }
                }
            }
            .frame(width: t.width, height: t.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .overlay { SwipeLabel(dragOffset: dragOffset, threshold: threshold) }
            .overlay(alignment: .topLeading) { badges(a).padding(10) }
            .offset(dragOffset)
            .rotationEffect(.degrees(reduceMotion ? 0 : Double(dragOffset.width / 60)), anchor: .bottom)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { p in zoomIn(CGPoint(x: p.x / max(1, t.width), y: p.y / max(1, t.height))) }
            .gesture(dragGesture)
            .holdToPlay(livePress, isLive: isLive(a))
            .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification > 1.15 { zoomIn($0.startAnchor.point) } })
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .padding(margins(a))
        .background { TwoFingerSwipe { x, finished in twoFingerDrag(x, finished) } }
        // the motion is only read when its frames are needed
        .task(id: isChoosingKey(a) || keyTime(a) != nil) {
            guard isChoosingKey(a) || keyTime(a) != nil else { return }
            await keyPicture.load(a)
            if keyPicture.assetID == a.localIdentifier { keyPicture.show(keyTime(a)) }
        }
        .onChange(of: keyTime(a)) { if keyPicture.assetID == a.localIdentifier { keyPicture.show(keyTime(a)) } }
        .id(a.localIdentifier)
    }

    private func isLive(_ a: PHAsset) -> Bool { a.mediaSubtypes.contains(.photoLive) }

    /// The exact place of the photo: no black bars around a portrait.
    private func photoFrame(_ a: PHAsset, _ s: CGSize) -> CGSize {
        let l = CGFloat(max(1, a.pixelWidth)), h = CGFloat(max(1, a.pixelHeight)), e = min(s.width / l, s.height / h)
        return CGSize(width: max(1, l * e), height: max(1, h * e))
    }

    private func badges(_ a: PHAsset) -> some View {
        HStack(spacing: 6) {
            if isLive(a) {
                Group { if isStill(a) { Label("Still Photo", systemImage: "livephoto.slash").foregroundStyle(.orange) } else { Label("LIVE", systemImage: "livephoto") } }
                    .onHover { hoversLive = $0 }.help("Hold the pointer here to play the Live Photo. Hold L, or the mouse button on the photo, to hear it too.")
                if keyTime(a) != nil { Label("New key photo", systemImage: "photo.badge.checkmark").foregroundStyle(.orange) }
            }
            if library.sizes(a).raw > 0 { Text("RAW") }
            if library.isFavorite(a) { Image(systemName: "heart.fill").accessibilityLabel("Favorite") }
        }
        .font(.caption.weight(.semibold))
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .opacity(isLive(a) || library.sizes(a).raw > 0 || library.isFavorite(a) ? 1 : 0)
    }

    // MARK: - The controls, laid over the photo

    private func controls(_ a: PHAsset) -> some View {
        VStack(spacing: 10) {
            if compared == nil && !zoom {
                if canTrim(a) { TrimBar(asset: a, playback: playback, content: strip, trim: trimBinding(a)) }
                else if isChoosingKey(a) { KeyBar(asset: a, picture: keyPicture, content: keyStrip, time: keyBinding(a)) { toggleKeyStrip(a) } }
                else if a.mediaType == .video { VideoControls(playback: playback) }
            }
            if let draft { draftStrip(draft) } else if !similarPhotos(a).isEmpty && !zoom { similarStrip(a) }
            if !isChoosingKey(a), compared == nil, let picture = newPicture(a) { SmallerPicture(asset: a, image: picture) }
            if isStill(a), !isChoosingKey(a), !zoom, compared == nil, let s = stillSizes(a) { stillSummary(a, s) }
            // narrow window: the date goes first, then the names of what is only for some photos
            ViewThatFits(in: .horizontal) { choiceButtons(a, date: true); choiceButtons(a, date: false); choiceButtons(a, date: false, isCompact: true) }
        }
    }

    private func choiceButtons(_ a: PHAsset, date: Bool, isCompact: Bool = false) -> some View {
            let currentChoice = draft?.choice(a.localIdentifier)       // in the group: the current choice of this photo
            return HStack(spacing: 8) {
                ChoiceButton("Delete", "trash", .red, "←", isActive: currentChoice == .delete) { choose(.delete) }
                ChoiceButton("Compress", "arrow.down.right.and.arrow.up.left", currentChoice == .compress ? .blue : .primary, "↓", isActive: currentChoice == .compress) { perform(.compress) }
                    .disabled(library.isProtected(a.localIdentifier) || keyTime(a) != nil)
                    .help(library.isProtected(a.localIdentifier) ? "Protected: never compressed" : keyTime(a) != nil ? "The new key photo is already small: keep it (→)" : "Compress (↓)")
                if splitObstacle(a) == nil {
                    ChoiceButton("RAW", "r.square", .primary, Action.raw.shortcutKey.uppercased()) { perform(.raw) }.help("Keep only the RAW, delete the JPEG")
                    ChoiceButton("JPEG", "photo", .primary, Action.jpeg.shortcutKey.uppercased()) { perform(.jpeg) }.help("Keep only the JPEG, delete the RAW")
                }
                if keyObstacle(a) == nil {
                    ChoiceButton("Key Photo", "photo.badge.checkmark", keyTime(a) != nil ? .orange : .primary, Action.keyPhoto.shortcutKey.uppercased(), isActive: keyTime(a) != nil || isChoosingKey(a), isCompact: isCompact) { perform(.keyPhoto) }
                        .help("Choose another frame of the Live Photo as its picture (K)")
                }
                if isLive(a) && library.sizes(a).raw == 0 {
                    let isStill = isStill(a)
                    ChoiceButton(isStill ? "Live Removed" : "Remove Live", isStill ? "livephoto.slash" : "livephoto", isStill ? .orange : .primary, Action.live.shortcutKey.uppercased(), isActive: isStill, isCompact: isCompact) { perform(.live) }
                        .disabled(library.isProtected(a.localIdentifier))
                        .help(isStill ? "The motion will be removed. Click to keep it (L)." : "Remove the motion, keep the picture (L). Hold L or the photo to watch it, with sound.")
                }
                ChoiceButton("Keep", "checkmark", .green, "→", isActive: currentChoice == .keep) { choose(.keep) }
                if date {
                    Divider().frame(height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.date(a.creationDate)).font(.callout.weight(.medium))
                        Text([Format.time(a.creationDate), Format.size(library.size(a))].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).fixedSize().padding(.horizontal, 6)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 2)
    }

    /// Can just the RAW or the JPEG be kept? nil if so, otherwise the reason.
    private func splitObstacle(_ a: PHAsset) -> String? {
        let f = library.sizes(a)
        if f.raw == 0 || f.jpeg == 0 { return String(localized: "Not a RAW + JPEG photo") }
        if library.isProtected(a.localIdentifier) { return String(localized: "Protected: never compressed") }
        return a.hasAdjustments ? String(localized: "Edited in Photos: keeping one file would lose the edit.") : nil
    }

    /// Will the motion of this Live Photo be removed?
    private func isStill(_ a: PHAsset) -> Bool { (draft?.stills ?? stills).contains(a.localIdentifier) }

    /// When compressing, the motion goes away unless the person put it back.
    private func compressesStill(_ a: PHAsset) -> Bool {
        if isStill(a) { return true }
        if let r = draft?.choices[a.localIdentifier]?.setting, r.keptFile == nil { return false }       // already compressed in the group, with its motion
        return library.sizes(a).live > 0
    }

    // MARK: - Trimming

    private func canTrim(_ a: PHAsset) -> Bool { Compressor.canTrim(a) && !library.isProtected(a.localIdentifier) }

    private func trim(_ a: PHAsset) -> Trim? { (draft?.trims ?? trims)[a.localIdentifier] }

    /// Nothing is saved before the choice that follows: keep, or compress.
    private func trimBinding(_ a: PHAsset) -> Binding<Trim?> {
        let id = a.localIdentifier
        return Binding(get: { (draft?.trims ?? trims)[id] }, set: { if draft != nil { draft?.trims[id] = $0 } else { trims[id] = $0 } })
    }

    // MARK: - Another key photo

    /// Can its key photo be changed here? nil if so, otherwise the reason.
    private func keyObstacle(_ a: PHAsset) -> String? {
        if !isLive(a) { return String(localized: "Not a Live Photo") }
        if library.isProtected(a.localIdentifier) { return String(localized: "Protected: never compressed") }
        if library.sizes(a).raw > 0 { return String(localized: "RAW photo: keep only the RAW or the JPEG instead") }
        if a.hasAdjustments { return String(localized: "Edited in Photos: change its key photo there") }
        return Compressor.canChooseKeyPhoto(a, library.sizes(a)) ? nil : String(localized: "Its motion isn't there")
    }

    private func keyTime(_ a: PHAsset) -> Double? { (draft?.keyTimes ?? keyTimes)[a.localIdentifier] }
    private func isChoosingKey(_ a: PHAsset) -> Bool { choosingKey == a.localIdentifier }
    /// The frame that takes the place of its picture, once it has been read.
    private func newPicture(_ a: PHAsset) -> CGImage? { keyTime(a) != nil && keyPicture.assetID == a.localIdentifier ? keyPicture.image : nil }

    /// Nothing is saved before the choice that follows.
    private func keyBinding(_ a: PHAsset) -> Binding<Double?> {
        let id = a.localIdentifier
        return Binding(get: { (draft?.keyTimes ?? keyTimes)[id] }, set: { if draft != nil { draft?.keyTimes[id] = $0 } else { keyTimes[id] = $0 } })
    }

    /// K: opens the strip with the frames of the motion, or closes it. The chosen frame stays chosen.
    private func toggleKeyStrip(_ a: PHAsset) {
        focus = true
        if let o = keyObstacle(a) { return showMessage(o) }
        closeOverlay()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { choosingKey = isChoosingKey(a) ? nil : a.localIdentifier }
    }

    /// Opens the settings of a compression, if there is something to compress.
    private func compress(_ a: PHAsset) {
        if library.isProtected(a.localIdentifier) { showMessage(String(localized: "Protected: never compressed")) }
        else if keyTime(a) != nil { showMessage(String(localized: "The new key photo is already small: keep it (→)")) }
        else { compression = a }
    }

    /// What removing the motion frees, and what is left.
    private func stillSizes(_ a: PHAsset) -> (freed: Int64, left: Int64)? {
        let f = library.sizes(a), left = Compressor.estimate(a, CompressionSetting.kept(still: true, trim: nil, keyTime: keyTime(a)) ?? .still, f)
        return f.live > 0 && left < f.total ? (f.total - left, left) : nil
    }

    /// Shown as soon as L is pressed, before choosing: is it worth compressing the picture too?
    private func stillSummary(_ a: PHAsset, _ s: (freed: Int64, left: Int64)) -> some View {
        let f = library.sizes(a), both = Compressor.estimate(a, CompressionSetting(quality: 70, maxSide: 0, removesMotion: true), f)
        return HStack(spacing: 8) {
            Image(systemName: "livephoto.slash").foregroundStyle(.orange).accessibilityHidden(true)
            Text("Without motion: \(Format.size(f.total)) → \(Format.size(s.left))").fontWeight(.medium)
            Text("−\(Format.size(s.freed))").fontWeight(.semibold).foregroundStyle(.green)
            if keyTime(a) == nil, both < s.left - s.left / 20 { Text("Compressed too (↓): ≈ \(Format.size(both))").foregroundStyle(.secondary) }
        }
        .font(.callout).monospacedDigit().lineLimit(1).fixedSize()
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    /// L: removes the motion, or puts it back. Nothing is saved before the choice that follows: keep, or compress.
    private func toggleMotion(_ a: PHAsset) {
        let id = a.localIdentifier
        guard isLive(a) else { return showMessage(String(localized: "Not a Live Photo")) }
        if library.isProtected(id) { return showMessage(String(localized: "Protected: never compressed")) }
        if library.sizes(a).raw > 0 { return showMessage(String(localized: "RAW photo: keep only the RAW or the JPEG instead")) }
        if draft != nil { draft?.toggleStill(id) } else if stills.remove(id) == nil { stills.insert(id) }
        guard isStill(a) else { return showMessage(String(localized: "The motion is kept")) }
        // in full, the summary above the buttons already says it
        if let s = stillSizes(a) { if onGrid { showMessage(String(localized: "The motion will be removed: \(Format.size(s.freed)) freed, \(Format.size(s.left)) left")) } }
        else { showMessage(String(localized: "The motion will be removed, the picture stays")) }
    }

    private func silenceMotion() { livePress.stop(); hoversLive = false; choosingKey = nil }

    private func similarPhotos(_ a: PHAsset) -> [PHAsset] {
        let id = a.localIdentifier
        let g = analysis.findings.duplicateIndex[id].map { analysis.findings.duplicates[$0].ids } ?? analysis.findings.groupIndex[id].map { analysis.findings.groups[$0].ids } ?? []
        return g.filter { $0 != id }.compactMap { library.asset($0) }
    }

    /// Under the photo: a single button, which opens them one by one. The arrows only act on the photo on screen.
    private func similarStrip(_ a: PHAsset) -> some View {
        let s = similarPhotos(a), othersDeleted = s.allSatisfy { library.choice($0) == .delete }, shown = s.prefix(8)
        return Button { openDraft() } label: {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(shown, id: \.localIdentifier) { thumbnail($0, library.choice($0), side: 44) }
                    if s.count > shown.count { Text(verbatim: "+\(s.count - shown.count)").font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(analysis.findings.duplicateIndex[a.localIdentifier] == nil ? "Similar photos: \(Format.number(s.count))" : "Duplicates: \(Format.number(s.count))").font(.callout.weight(.medium))
                    if othersDeleted { Label("The others are marked to delete", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    else { Text("Go through them one by one").font(.caption).foregroundStyle(.secondary) }
                }
                Image(systemName: "square.stack").foregroundStyle(.secondary)
                Text(Action.similar.shortcutKey.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Go through this photo and all the similar ones, one by one. \(Action.grid.shortcutKey.uppercased()) shows them in a grid.")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    /// A photo of the group is open: the others stay one click away, with their choice.
    private func draftStrip(_ l: SimilarDraft) -> some View {
        HStack(spacing: 10) {
            Button { perform(.grid) } label: {
                HStack(spacing: 6) {
                    Label("Grid", systemImage: "square.grid.2x2")
                    Text(Action.grid.shortcutKey.uppercased()).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
            .help("See them all at once, in a grid")
            ViewThatFits(in: .horizontal) {
                thumbnails(l)
                ScrollViewReader { r in
                    ScrollView(.horizontal, showsIndicators: false) { thumbnails(l) }
                        .onAppear { r.scrollTo(l.openID, anchor: .center) }
                        .onChange(of: l.openID) { withAnimation(reduceMotion ? nil : .default) { r.scrollTo(l.openID, anchor: .center) } }
                }
                .frame(height: 54)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func thumbnails(_ l: SimilarDraft) -> some View {
        HStack(spacing: 5) {
            ForEach(items(l)) { x in
                let here = x.localIdentifier == l.openID
                Button { open(x) } label: {
                    thumbnail(x, l.choice(x.localIdentifier), side: 48)
                        .overlay { if here { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).id(x.localIdentifier)
                .accessibilityLabel(Format.description(x)).accessibilityAddTraits(here ? .isSelected : [])
            }
        }
        .padding(.vertical, 3)
    }

    private func thumbnail(_ x: PHAsset, _ c: Choice?, side: CGFloat) -> some View {
        PhotoView(asset: x, fills: true, allowsNetwork: false).frame(width: side, height: side)
            .opacity(c == .delete ? 0.45 : 1)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) { ChoiceDot(choice: c) }
    }

    // MARK: - Similar photos, together

    private func items(_ l: SimilarDraft) -> [PHAsset] { l.ids.compactMap { library.asset($0) } }

    private func gridPage(_ l: SimilarDraft) -> some View {
        DraftGrid(draft: l, items: items(l), hovered: $hovered, open: { open($0) }, press: livePress) { a, c in
            focus = true
            if c == .compress { compress(a) } else { choose(c, on: a) }
        } toggleStill: { toggleMotion($0); focus = true } markAll: { c in draft?.markAll(c); focus = true } oneByOne: { perform(.grid) } leave: { leaveDraft() } confirm: { confirmDraft() }
    }

    /// The similar photos, one by one as when sorting; or all at once, in a grid.
    private func openDraft(grid: Bool = false) {
        focus = true
        guard let a = mainAsset, draft == nil else { return }
        let s = similarPhotos(a), id = a.localIdentifier
        guard !s.isEmpty else { return showMessage(String(localized: "No similar photo")) }
        let double = analysis.findings.duplicateIndex[id]
        let g = double.map { analysis.findings.duplicates[$0] } ?? analysis.findings.groupIndex[id].map { analysis.findings.groups[$0] }
        closeOverlay()
        hovered = nil
        Images.preload([a] + s, pixels: grid ? 1024 : 2048)
        draft = SimilarDraft(mainID: id, ids: s.map(\.localIdentifier), grid: grid, duplicates: double != nil, best: g?.best, previous: library.decisions, stills: stills, trims: trims, keyTimes: keyTimes)
        nav.undoDraft = { undo() }
    }

    private func open(_ a: PHAsset) {
        focus = true
        draft?.openID = a.localIdentifier
        hovered = nil
        silenceMotion(); zoomStart = nil; dragOffset = .zero
        if compared != nil { compared = counterpart(a) }
    }

    private func backToGrid() { closeOverlay(); silenceMotion(); dragOffset = .zero; draft?.openID = nil }

    /// G: from one way of seeing the group to the other, at the same photo. The choices don't change.
    private func toggleGrid() {
        guard let draft else { return openDraft(grid: true) }
        if onGrid { if let a = library.asset(draft.resumeID) ?? mainAsset { open(a) } } else { backToGrid() }
    }

    /// Without saving anything: the next choices only apply to the photo being sorted.
    private func leaveDraft() {
        guard draft != nil else { return }
        closeOverlay()
        silenceMotion(); dragOffset = .zero
        hovered = nil
        draft = nil
        nav.undoDraft = nil
    }

    private func confirmDraft() {
        guard let l = draft, let a = mainAsset else { return }
        let m = l.decisions(present: Set(items(l).map(\.localIdentifier)), reason: suggestion)
        leaveDraft()
        decidedTogether.insert(a.localIdentifier)
        library.decide(m.mapValues { Optional($0) })       // all at once: a single undo brings them all back
        for (id, d) in m { if let x = library.asset(id) { tally(x, d) } }
        // already kept, and seen again together: they don't come up one by one
        if wanted != nil { let ids = Set(l.ids); queue = queue.enumerated().filter { $0.offset <= position || !ids.contains($0.element) }.map(\.element) }
        advance()
        if goalReached { pause = true }
    }

    /// Which one to compare with: the main photo, or the next one of the group if the main one is on screen.
    private func counterpart(_ a: PHAsset) -> PHAsset? {
        guard let draft, a.localIdentifier != draft.mainID else { return similarPhotos(a).first }
        return library.asset(draft.mainID)
    }

    /// Inside the group, undo only reverts its own choices.
    private func undo() {
        guard draft != nil else { return library.undo() }
        closeOverlay()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { draft?.undo() }
    }

    @ToolbarContentBuilder private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let draft { Button { goBack() } label: { Label("Back", systemImage: "chevron.left") }.help(onGrid || draft.isPristine ? "Back to the main photo (Esc)" : "Back to the grid (Esc)") }
            else if isPeopleSource { Button { leavePage() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to People (Esc)") }
            else if isPlaceSource { Button { leavePage() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to Places (Esc)") }
            else if suggestion == nil { Button { leavePage() } label: { Label("Home", systemImage: "chevron.left") }.help("Back to Home (Esc)") }
            else { Button { leavePage() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to Suggestions (Esc)") }
        }
        ToolbarItem(placement: .primaryAction) {
            let b = library.pending
            Button { nav.destination = .review } label: {
                HStack(spacing: 5) {
                    // only items to compress: no trash icon
                    if b.toDelete == 0 && b.toCompress > 0 { Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundStyle(.blue) }
                    else { Image(systemName: "trash").foregroundStyle(b.toDelete > 0 ? .red : .secondary) }
                    Text(Format.size(b.space)).fontWeight(.semibold)
                    Text("(\(Format.number(b.count)))").foregroundStyle(.secondary)
                }
                .monospacedDigit().fixedSize().padding(.horizontal, 4)
            }
            .help(pendingHelp(b)).accessibilityLabel(pendingHelp(b))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!(draft?.canUndo ?? library.canUndo)).help("Undo the last choice (↑ or ⌘Z)")
            if suggestion == nil { FilterButton(years: Set(library.months.map(\.year)).sorted(by: >), goal: $goal) }
            let fav = current.map { library.isFavorite($0) } ?? false
            Button { perform(.favorite) } label: { Label(fav ? "Remove from Favorites" : "Favorite", systemImage: fav ? "heart.fill" : "heart") }
                .help("Favorite in Photos (F)").disabled(current == nil || onGrid)
            Button { perform(.album) } label: { Label("Add to Album", systemImage: "rectangle.stack.badge.plus") }.help("Add to an album (A)").disabled(current == nil || onGrid)
            Button { perform(.zoom) } label: { Label("Zoom", systemImage: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") }.help("Zoom (Z or Space)").disabled(current?.mediaType != .image || onGrid)
            Button { nav.showsInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }.help("Show or hide details (I)").disabled(onGrid)
        }
    }

    /// What is behind the total at the top: the share of deletions, and that of compression.
    private func pendingHelp(_ b: PendingTotals) -> String {
        String(localized: "\(Format.size(b.space)) will be freed: \(Format.size(b.deletedBytes)) by deleting (\(Format.number(b.toDelete))), about \(Format.size(b.gain)) by compressing (\(Format.number(b.toCompress))). Click to review.")
    }

    // MARK: - End and break

    private var isFiltered: Bool { suggestion == nil && nav.filter.applied(to: source).isActive }

    private var finishedPage: some View {
        ContentUnavailableView {
            Label(isFiltered ? "Nothing Matches" : "All Sorted", systemImage: isFiltered ? "line.3.horizontal.decrease.circle" : "checkmark.circle")
        } description: {
            Text(isFiltered ? "Nothing left here with the current filter." : "Everything here has a decision.")
        } actions: {
            if isFiltered { Button("Clear Filter") { nav.filter = Filter(order: nav.filter.order) } }
            if suggestion != nil { Button("Other Suggestions") { leavePage() } }
            if library.pending.count > 0 { Button("Review \(Format.n(library.pending.count, .item))") { nav.destination = .review }.buttonStyle(.borderedProminent) }
        }
    }

    private var sessionSummary: some View {
        ContentUnavailableView {
            Label("Goal Reached", systemImage: "flag.checkered")
        } description: {
            Text("\(Format.number(session.deleted)) to delete, \(Format.number(session.compressed)) to compress, \(Format.number(session.kept)) kept. \(Format.size(session.space)) will be freed once you confirm.")
        } actions: {
            Button("Keep Going") { pause = false; session = Session(); focus = true }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button("Review") { nav.destination = .review }
        }
    }

    // MARK: - Gestures

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            // the button was held to watch the Live Photo: the photo stays where it is, and nothing is chosen
            .onChanged { if !livePress.isPlaying { dragOffset = CGSize(width: $0.translation.width, height: max(-10, $0.translation.height * 0.6)) } }
            .onEnded { v in
                guard dragOffset != .zero else { return }
                let x = v.predictedEndTranslation.width
                if v.translation.height > threshold && abs(v.translation.width) < threshold { springBack(); perform(.compress) }
                else if v.translation.width > threshold || x > 420 { choose(.keep) }
                else if v.translation.width < -threshold || x < -420 { choose(.delete) }
                else { springBack() }
            }
    }

    private func twoFingerDrag(_ x: CGFloat, _ finished: Bool) {
        guard !zoom, compared == nil, compression == nil else { return }
        dragOffset = CGSize(width: x, height: 0)
        guard finished else { return }
        if x > threshold { choose(.keep) } else if x < -threshold { choose(.delete) } else { springBack() }
    }

    private func springBack() { withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.3)) { dragOffset = .zero } }

    private func zoomIn(_ p: CGPoint?) {
        guard current?.mediaType == .image else { return }
        zoomStart = p
        zoom = true
    }

    private func closeOverlay() { zoom = false; compared = nil; focus = true }

    private func handleKey(_ k: KeyPress) -> KeyPress.Result {
        if k.isMotionKey { livePress.handle(k.phase) { perform(.live) }; return .handled }
        guard k.phase == .down, k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        switch k.key {
        case .leftArrow: choose(.delete)
        case .rightArrow: choose(.keep)
        case .downArrow: perform(.compress)
        case .upArrow: undo()
        case .space: if onGrid { if let a = target ?? mainAsset { open(a) } } else { perform(current?.mediaType == .video ? .playPause : .zoom) }
        case .return: if onGrid { confirmDraft() } else if choosingKey != nil { closeKeyStrip() } else { return .ignored }
        case .escape: goBack()
        default:
            if onGrid, let draft, let n = Int(k.characters), n >= 1 {
                let l = items(draft)
                if n <= l.count { let id = l[n - 1].localIdentifier; self.draft?.mark(id, draft.choice(id) == .delete ? .keep : .delete) }
                return .handled
            }
            let t = k.characters.lowercased()
            guard !t.isEmpty, let a = Action.customizable.first(where: { $0.shortcutKey == t }) else { return .ignored }
            perform(a)
        }
        return .handled
    }

    private func closeKeyStrip() { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { choosingKey = nil } }

    /// One step back: the zoom, the strip, then the grid, then the photo being sorted, then the home page.
    private func goBack() { if zoom || compared != nil { closeOverlay() } else if choosingKey != nil { closeKeyStrip() } else if draft != nil { backFromDraft() } else { leavePage() } }

    /// Choices were made: the grid shows them, to confirm or to drop. Otherwise, leave right away.
    private func backFromDraft() { if onGrid || draft?.isPristine == true { leaveDraft() } else { backToGrid() } }

    private func perform(_ a: Action) {
        guard !pause else { return }
        if a == .similar { return draft == nil ? openDraft() : backFromDraft() }
        if a == .grid { return toggleGrid() }
        guard let c = target else { return }
        if onGrid && [.zoom, .compare, .info, .playPause, .sound, .keyPhoto].contains(a) {     // from the grid: open it in full first
            open(c)
            if a == .info { nav.showsInfo = true; return }
            if a != .compare && a != .keyPhoto { return }
        }
        switch a {
        case .delete: choose(.delete)
        case .keep: choose(.keep)
        case .compress: compress(c)
        case .raw, .jpeg: if let obstacle = splitObstacle(c) { showMessage(obstacle) } else { choose(.compress, setting: .only(a == .raw ? .raw : .jpeg)) }
        case .favorite: toggleFavorite(c)
        case .album: album = c
        case .zoom: if zoom { closeOverlay() } else { zoomIn(nil) }
        case .compare: if compared != nil { closeOverlay() } else { zoom = false; compared = counterpart(c); if compared == nil { showMessage(String(localized: "No similar photo")) } }
        case .similar, .grid: break
        case .info: nav.showsInfo.toggle()
        case .live: toggleMotion(c)
        case .keyPhoto: toggleKeyStrip(c)
        case .playPause: playback.togglePlay()
        case .sound: playback.isMuted.toggle()
        }
    }

    private func toggleFavorite(_ a: PHAsset) {
        let becomesFavorite = !library.isFavorite(a)
        Task {
            do {
                try await library.toggleFavorite(a)
                showMessage(becomesFavorite ? String(localized: "Added to Favorites") : String(localized: "Removed from Favorites"))
            } catch { showMessage(error.localizedDescription) }
        }
    }

    private func showMessage(_ m: String) { withAnimation { message = m } }

    // MARK: - Choices

    private func choose(_ c: Choice, setting: CompressionSetting? = nil, on: PHAsset? = nil) {
        guard let a = on ?? target, !pause else { return }
        let id = a.localIdentifier
        if onGrid { draft?.mark(id, c, setting: setting); return }
        if !reduceMotion { leaving.append(LeavingItem(asset: a, direction: c, picture: newPicture(a))) }
        dragOffset = .zero
        zoom = false; compared = nil; silenceMotion()
        if draft != nil {
            draft?.mark(id, c, setting: setting)
            draft?.advance()
            return
        }
        // it has similar photos that are kept: it wasn't bad, so the model must not learn from it
        let reason: Reason? = c != .delete ? nil : similarPhotos(a).contains { library.choice($0) != .delete } ? .similar : suggestion
        // without motion: if kept, the picture stays untouched; if compressed, the panel already took it into account
        // trimmed, then kept: only what was cut goes away; with another key photo, only the picture changes
        let kept = c == .keep ? CompressionSetting.kept(still: stills.contains(id), trim: trims[id], keyTime: keyTimes[id]) : nil
        // the motion put back in the panel; removed there, it only goes with the compression: undo, then Keep, keeps it
        if c == .compress, let r = setting, r.keptFile == nil, r.removesMotion != true { stills.remove(id); trims[id] = r.trim }
        let d = Decision(choice: kept != nil ? .compress : c, setting: kept ?? setting, reason: reason)
        library.decide(id, d)
        tally(a, d)
        advance()
        if goalReached { pause = true }
    }

    private func tally(_ a: PHAsset, _ d: Decision) {
        session.space += library.gain(a, d)
        switch d.choice {
        case .delete: session.deleted += 1
        case .keep: session.kept += 1
        case .compress: session.compressed += 1
        }
    }

    private var goalReached: Bool {
        switch goal {
        case .noGoal: return false
        case .n25: return session.n >= 25
        case .n100: return session.n >= 100
        case .minutes10: return Date().timeIntervalSince(session.start) >= 600
        case .gb5: return session.space >= 5_000_000_000
        }
    }

    private var wanted: Choice? { source == .kept ? .keep : nil }

    /// The next one that still needs a choice (another page may have decided in the meantime).
    private func advance(from: Int? = nil) {
        var p = from ?? position + 1
        while p < queue.count, library.asset(queue[p]) == nil || library.choice(queue[p]) != wanted { p += 1 }
        position = p
    }

    private func prepare() {
        leaveDraft()
        queue = loadQueue()
        position = first.flatMap { queue.firstIndex(of: $0) } ?? 0
        isReady = true
        zoom = false; compared = nil; dragOffset = .zero
        preload()
    }

    /// New photos have arrived, or some are gone: the photo on screen doesn't move.
    private func mergeNew() {
        let here = position < queue.count ? queue[position] : nil, previous = Set(queue)
        let fresh = loadQueue().filter { !previous.contains($0) }
        queue = queue.filter { library.asset($0) != nil } + fresh
        if let here, let p = queue.firstIndex(of: here) { position = p } else { advance(from: min(position, queue.count)) }
    }

    private func returnTo(_ ids: [String]) {
        leaveDraft()
        if let p = ids.first(where: { decidedTogether.contains($0) }).flatMap({ queue.firstIndex(of: $0) }), library.choice(queue[p]) == wanted {
            decidedTogether.remove(queue[p])
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { position = p }
            pause = false
        } else if let p = ids.compactMap({ queue.firstIndex(of: $0) }).min(), library.choice(queue[p]) == wanted {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { position = p }
            pause = false
        } else { advance(from: position) }
        zoom = false; compared = nil
    }

    /// The next 6, with 2 videos at most: sorting can go fast without waiting.
    private func preload() {
        let l = queue.dropFirst(position + 1).prefix(6).compactMap { library.asset($0) }
        Images.preload(l, pixels: 2048)
        playback.prepare(Array(l.filter { $0.mediaType == .video }.prefix(2)))
    }
}

extension PHAsset: @retroactive Identifiable { public var id: String { localIdentifier } }

extension UnitPoint { var point: CGPoint { CGPoint(x: x, y: y) } }

// MARK: - Parts

private struct ChoiceButton: View {
    let title: LocalizedStringKey, icon: String, color: Color, shortcutKey: String, action: () -> Void
    var isActive = false       // it is already the choice of this photo
    var isCompact = false      // without its name
    init(_ t: LocalizedStringKey, _ i: String, _ c: Color, _ k: String, isActive: Bool = false, isCompact: Bool = false, _ a: @escaping () -> Void) { title = t; icon = i; color = c; shortcutKey = k; self.isActive = isActive; self.isCompact = isCompact; action = a }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(color).fontWeight(.semibold)
                if !isCompact { Text(title) }
                Text(shortcutKey).font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
        }
        .buttonStyle(.bordered).controlSize(.large)
        .overlay { if isActive { RoundedRectangle(cornerRadius: 8).strokeBorder(color, lineWidth: 2).allowsHitTesting(false) } }
        .accessibilityLabel(title).accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// What is being chosen by dragging.
private struct SwipeLabel: View {
    let dragOffset: CGSize
    let threshold: CGFloat

    var body: some View {
        let (t, i, c, f): (LocalizedStringKey, String, Color, CGFloat) =
            dragOffset.height > abs(dragOffset.width) ? ("Compress", "arrow.down.right.and.arrow.up.left", .blue, dragOffset.height)
            : dragOffset.width > 0 ? ("Keep", "checkmark", .green, dragOffset.width) : ("Delete", "trash", .red, -dragOffset.width)
        Label(t, systemImage: i)
            .font(.title2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(c, in: Capsule())
            .opacity(min(1, max(0, f - 12) / threshold))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The photo already decided finishes leaving, without blocking the next one.
private struct LeavingPhoto: View {
    let asset: PHAsset
    let picture: CGImage?          // another key photo
    let direction: Choice
    let finished: () -> Void
    @State private var hasLeft = false

    var body: some View {
        Group { if let picture { Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity, maxHeight: .infinity) } else { PhotoView(asset: asset, allowsNetwork: false) } }
            .offset(x: hasLeft ? (direction == .keep ? 700 : direction == .delete ? -700 : 0) : 0, y: hasLeft && direction == .compress ? 500 : 0)
            .opacity(hasLeft ? 0 : 1)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeIn(duration: 0.2)) { hasLeft = true } completion: { finished() } }
    }
}

/// Small dot on a thumbnail: kept, to delete, or to compress.
struct ChoiceDot: View {
    let choice: Choice?
    var size: CGFloat = 15
    var body: some View {
        if let choice {
            let (i, c, t): (String, Color, LocalizedStringKey) = switch choice {
            case .keep: ("checkmark.circle.fill", .green, "Kept")
            case .delete: ("trash.circle.fill", .red, "To delete")
            case .compress: ("arrow.down.right.and.arrow.up.left.circle.fill", .blue, "To compress")
            }
            Image(systemName: i).font(.system(size: size)).symbolRenderingMode(.palette).foregroundStyle(.white, c).padding(2).accessibilityLabel(t)
        }
    }
}

/// Two photos side by side; zooming one zooms the other.
struct CompareView: View {
    let a: PHAsset, b: PHAsset
    var title: LocalizedStringKey = "The similar one"
    var bottomInset: CGFloat = 110                  // room for the controls, below the photos
    var choice: ((String) -> Choice?)?         // the choice under way in the group, not saved yet
    let close: () -> Void
    @Environment(Library.self) private var library
    @State private var sharedZoom = SharedZoom()

    var body: some View {
        HStack(spacing: 12) {
            side(a, "This one")
            side(b, title)
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: bottomInset, trailing: 16))
    }

    private func side(_ x: PHAsset, _ t: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            ZoomablePhoto(asset: x, sharedZoom: sharedZoom)
            HStack(spacing: 6) {
                Text(t).fontWeight(.medium)
                Text("\(Format.date(x.creationDate)) \(Format.time(x.creationDate)) · \(x.pixelWidth) × \(x.pixelHeight) · \(Format.size(library.size(x)))").foregroundStyle(.secondary)
                ChoiceDot(choice: choice?(x.localIdentifier) ?? library.choice(x))
            }
            .font(.caption).lineLimit(1)
        }
    }
}

/// Two-finger swipe on the trackpad, like turning a page.
private struct TwoFingerSwipe: NSViewRepresentable {
    let action: (CGFloat, Bool) -> Void

    final class SwipeView: NSView {
        var action: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?
        private var x: CGFloat = 0, isTracking = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window === self.window, e.momentumPhase.isEmpty, self.bounds.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
                if e.phase == .began { self.x = 0; self.isTracking = false }
                if e.phase == .changed {
                    if !self.isTracking && abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.5 { self.isTracking = true }
                    if self.isTracking { self.x += e.scrollingDeltaX; self.action?(self.x, false); return nil }
                }
                if (e.phase == .ended || e.phase == .cancelled) && self.isTracking { self.isTracking = false; self.action?(e.phase == .ended ? self.x : 0, true); return nil }
                return e
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> SwipeView { let v = SwipeView(); v.action = action; return v }
    func updateNSView(_ v: SwipeView, context: Context) { v.action = action }
}

/// Filter, order and goal of the session.
struct FilterButton: View {
    let years: [Int]
    @Binding var goal: Goal
    @Environment(Navigation.self) private var nav
    @State private var isOpen = false

    var body: some View {
        @Bindable var nav = nav
        Button { isOpen.toggle() } label: { Label("Filter", systemImage: nav.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
            .help("Filter, order and goal")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                Form {
                    Picker("Show", selection: $nav.filter.media) { ForEach(Media.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                    Picker("Order", selection: $nav.filter.order) { ForEach(QueueOrder.allCases) { Text($0.title).tag($0) } }
                    Picker("Year", selection: $nav.filter.year) {
                        Text("Any").tag(Int?.none)
                        ForEach(years.filter { $0 > 0 }, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                    }
                    Picker("Size", selection: $nav.filter.minSize) {
                        Text("Any").tag(Int64(0))
                        ForEach([5, 20, 100, 500].map { Int64($0) * 1_000_000 }, id: \.self) { Text("Over \(Format.size($0))").tag($0) }
                    }
                    if FaceRecognition.isAvailable {
                        Picker("Faces", selection: $nav.filter.faces) {
                            Text("Any").tag(FaceCount?.none)
                            ForEach(FaceCount.allCases) { Text($0.title).tag(FaceCount?.some($0)) }
                        }
                    }
                    Toggle("Not in an album", isOn: $nav.filter.notInAlbum)
                    Toggle("Hide favorites", isOn: $nav.filter.hidesFavorites)
                    Divider()
                    Picker("Goal", selection: $goal) { ForEach(Goal.allCases) { Text($0.title).tag($0) } }
                    if nav.filter.isActive { Button("Clear Filter") { nav.filter = Filter(order: nav.filter.order) } }
                }
                .padding(18).frame(width: 320)
            }
    }
}
