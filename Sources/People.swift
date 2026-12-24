// Sort by person: the faces found, grouped by person, and the page to choose one or more people.
// Everything stays in the app's database, on this Mac. People can be named, merged when two groups are the same person, or hidden.
import Photos
import SwiftUI

/// What the rest of the app needs to know.
struct PeopleIndex {
    var photos: [String: Set<String>] = [:]     // person → photos
    var faceCounts: [String: Int] = [:]             // photo → faces on it (0: looked at, nobody)
    var names: [String: String] = [:]
}

struct Person: Identifiable, Equatable {
    let id: String
    var name: String?
    var isHidden = false
    var centers: [[Float]] = []
    var photos: Set<String> = []
    var cover: (photo: String, box: FaceBox)?
    /// Someone changed it by hand: it won't be drawn again.
    var isPinned: Bool { name != nil || isHidden || centers.count > 1 }
    static func == (a: Person, b: Person) -> Bool { a.id == b.id && a.name == b.name && a.isHidden == b.isHidden && a.photos == b.photos && a.cover?.photo == b.cover?.photo }
}

@MainActor
@Observable
final class People {
    nonisolated static let settingKey = "groupByPerson"
    /// A face smaller than this is a passerby in the background.
    nonisolated static let passerby = 0.03

    private(set) var list: [Person] = []     // the most frequent first
    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var isActive = true
    private(set) var isRead = false
    @ObservationIgnored private var faces: [SeenFace] = []
    @ObservationIgnored private var seenSignatures: [String: String] = [:]        // photo → signature
    @ObservationIgnored private var tried: Set<String> = []           // unreadable for now: not before the next launch
    @ObservationIgnored private var runningTask: Task<Void, Never>?

    var visible: Bool { FaceRecognition.isAvailable && isActive }
    var hasData: Bool { !faces.isEmpty || list.contains(where: \.isPinned) }
    /// The ones offered first: neither hidden, nor seen just once or twice.
    var shown: [Person] { list.filter { !$0.isHidden && ($0.photos.count >= 5 || $0.name != nil) } }
    func person(_ id: String) -> Person? { list.first { $0.id == id } }

    /// Call it when the library or the analysis has changed.
    func update(_ library: Library, _ analysis: Analysis, isActive a: Bool) async {
        isActive = a
        guard FaceRecognition.isAvailable, a else { runningTask?.cancel(); if !library.peopleIndex.photos.isEmpty { library.apply(PeopleIndex()) }; return }
        guard runningTask == nil, analysis.isReady, !analysis.isRunning else { return }
        let t = Task {
            if !isRead { await loadSaved(library) }
            await lookForFaces(library, analysis)
            publish(library, analysis)
        }
        runningTask = t
        await t.value
        runningTask = nil
    }

    private func loadSaved(_ library: Library) async {
        let database = library.database
        let (v, s, p) = await Task.detached(priority: .userInitiated) { () -> ([SeenFace], [String: String], [Person]) in
            var v: [SeenFace] = [], s: [String: String] = [:], p: [Person] = []
            let m = SQLValue.text(FaceRecognition.modelVersion)
            try? database.read("SELECT photo, signature FROM faces_seen WHERE model = ?", [m]) { s[$0.text(0) ?? ""] = $0.text(1) ?? "" }
            try? database.read("SELECT photo, x, y, w, h, quality, vector, person FROM face ORDER BY photo, rank") { x in
                guard let id = x.text(0), s[id] != nil, let d = x.blob(6), d.count == FaceRecognition.dimension * 4 else { return }
                v.append(SeenFace(photo: id, box: FaceBox(x: x.real(1), y: x.real(2), w: x.real(3), h: x.real(4), quality: x.real(5)), vector: Analysis.floats(d), person: x.text(7)))
            }
            try? database.read("SELECT id, name, hidden, centers FROM person") { x in
                let f = Analysis.floats(x.blob(3) ?? Data()), n = FaceRecognition.dimension
                p.append(Person(id: x.text(0) ?? "", name: x.text(1), isHidden: x.int(2) != 0, centers: stride(from: 0, to: f.count / n * n, by: n).map { Array(f[$0..<$0 + n]) }))
            }
            return (v, s, p)
        }.value
        faces = v; seenSignatures = s; list = p
        isRead = true
    }

    /// The photos where the analysis saw someone, and that haven't been looked at closely yet.
    private func lookForFaces(_ library: Library, _ analysis: Analysis) async {
        let l = library.allIDs.compactMap { id -> PHAsset? in
            guard !tried.contains(id), let a = library.asset(id), a.mediaType == .image else { return nil }
            let s = library.sizesByID[id]?.signature ?? ""
            if let seen = seenSignatures[id], seen == s || s.isEmpty { return nil }        // edited since: do it again
            if let d = a as? DemoAsset { return d.cast.isEmpty ? nil : a }
            return analysis.faces(id).contains { $0.h >= 0.02 } ? a : nil
        }
        guard !l.isEmpty else { return }
        isRunning = true; done = 0; total = l.count
        defer { isRunning = false }
        var newFaces = 0, milestone = 400
        for k in stride(from: 0, to: l.count, by: 24) where !Task.isCancelled {
            while Analysis.shouldWait && !Task.isCancelled { try? await Task.sleep(for: .seconds(20)) }
            let batch = Array(l[k..<min(k + 24, l.count)])
            let res = await withTaskGroup(of: [(String, [SeenFace]?)].self) { g in
                for o in 0..<3 {
                    let part = stride(from: o, to: batch.count, by: 3).map { batch[$0] }
                    g.addTask(priority: .utility) {
                        part.map { a in
                            autoreleasepool {
                                if let d = a as? DemoAsset { return (d.localIdentifier, d.faces()) }
                                return (a.localIdentifier, Images.local(a, maxSide: ImageAnalyzer.maxSide).flatMap { FaceRecognition.faces($0, photo: a.localIdentifier) })
                            }
                        }
                    }
                }
                return await g.reduce(into: []) { $0 += $1 }
            }
            var e: [(String, [SQLValue])] = []
            for (id, v) in res {
                guard let v else { tried.insert(id); continue }
                let s = library.sizesByID[id]?.signature ?? ""
                if seenSignatures[id] != nil { faces.removeAll { $0.photo == id } }
                seenSignatures[id] = s; faces += v; newFaces += v.count
                e.append(("DELETE FROM face WHERE photo = ?", [.text(id)]))
                for (r, x) in v.enumerated() {
                    e.append(("INSERT INTO face VALUES(?, ?, ?, ?, ?, ?, ?, ?, NULL)", [.text(id), .int(Int64(r)), .real(x.box.x), .real(x.box.y), .real(x.box.w), .real(x.box.h), .real(x.box.quality), .blob(Analysis.data(x.vector))]))
                }
                e.append(("INSERT OR REPLACE INTO faces_seen VALUES(?, ?, ?)", [.text(id), .text(s), .text(FaceRecognition.modelVersion)]))
            }
            library.record(e)
            done = k + batch.count
            // the first people show up without waiting for the end
            if done >= milestone && done < l.count && newFaces > 0 { milestone *= 2; await cluster(library, rebuild: true); publish(library, analysis) }
        }
        guard newFaces > 0, !Task.isCancelled else { return }
        await cluster(library, rebuild: Double(newFaces) > 0.2 * Double(faces.count))
    }

    /// Groups the faces by person. Many new ones: everything is drawn again; just a few: they join what exists.
    private func cluster(_ library: Library, rebuild: Bool) async {
        let v = faces, known = list.map { FaceAnchor(id: $0.id, centers: $0.centers) }, pinned = list.filter(\.isPinned).map { FaceAnchor(id: $0.id, centers: $0.centers) }
        let (r, p) = await Task.detached(priority: .utility) { rebuild ? FaceRecognition.rebuild(v, pinned: pinned) : FaceRecognition.extend(v, known: known) }.value
        guard faces.count == r.count else { return }
        let before = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        faces = r
        list = p.map { Person(id: $0.id, name: before[$0.id]?.name, isHidden: before[$0.id]?.isHidden ?? false, centers: $0.centers) }
        saveAll(library)
    }

    private var personRows: [(String, [SQLValue])] {
        [("DELETE FROM person", [])] + list.map { p in ("INSERT INTO person VALUES(?, ?, ?, ?)", [.text(p.id), SQLValue(p.name), .int(p.isHidden ? 1 : 0), .blob(Analysis.data(p.centers.flatMap { $0 }))]) }
    }

    private func saveAll(_ library: Library) {
        var e = personRows + [("UPDATE face SET person = NULL", [])]
        var rank: [String: Int] = [:]
        for v in faces {
            let r = rank[v.photo, default: 0]
            rank[v.photo] = r + 1
            if let q = v.person { e.append(("UPDATE face SET person = ? WHERE photo = ? AND rank = ?", [.text(q), .text(v.photo), .int(Int64(r))])) }
        }
        library.record(e)
    }

    /// Prepares the display, and tells the rest of the app who is where.
    private func publish(_ library: Library, _ analysis: Analysis? = nil) {
        guard isRead, isActive else { return }
        var g = PeopleIndex(), photos: [String: Set<String>] = [:], bestFit: [String: (Double, String, FaceBox)] = [:]
        if let analysis { for id in library.allIDs { if let m = analysis.measures[id], seenSignatures[id] == nil { g.faceCounts[id] = m.faces.filter { $0.h >= Self.passerby }.count } } } else { g.faceCounts = library.peopleIndex.faceCounts }
        for id in seenSignatures.keys { g.faceCounts[id] = 0 }
        for v in faces where library.asset(v.photo) != nil {
            if v.box.h >= Self.passerby || v.person != nil { g.faceCounts[v.photo, default: 0] += 1 }
            guard let q = v.person else { continue }
            photos[q, default: []].insert(v.photo)
            let score = v.box.quality * min(1, v.box.h / 0.15)
            if score > bestFit[q]?.0 ?? -1 { bestFit[q] = (score, v.photo, v.box) }
        }
        for i in list.indices {
            let id = list[i].id
            list[i].photos = photos[id] ?? []
            list[i].cover = bestFit[id].map { ($0.1, $0.2) }
            if let n = list[i].name { g.names[id] = n }
        }
        list.sort { ($0.photos.count, $0.id) > ($1.photos.count, $1.id) }
        g.photos = photos
        library.apply(g)
    }

    // MARK: - Corrections by hand

    func rename(_ id: String, _ name: String, _ library: Library) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        list[i].name = n.isEmpty ? nil : n
        library.record(personRows); publish(library)
    }

    func hide(_ ids: [String], _ hidden: Bool, _ library: Library) {
        for i in list.indices where ids.contains(list[i].id) { list[i].isHidden = hidden }
        library.record(personRows); publish(library)
    }

    /// It's the same person: the first one takes the faces and faceprints of the others. Returns the one that stays.
    @discardableResult
    func merge(_ ids: [String], _ library: Library) -> String? {
        let l = ids.compactMap(person)
        guard l.count > 1, let lead = l.first(where: { $0.name != nil }) ?? l.max(by: { $0.photos.count < $1.photos.count }), let i = list.firstIndex(where: { $0.id == lead.id }) else { return nil }
        let others = Set(l.map(\.id)).subtracting([lead.id])
        list[i].centers += l.filter { others.contains($0.id) }.flatMap(\.centers)
        for k in faces.indices { if let q = faces[k].person, others.contains(q) { faces[k].person = lead.id } }
        list.removeAll { others.contains($0.id) }
        library.record(personRows + others.map { ("UPDATE face SET person = ? WHERE person = ?", [.text(lead.id), .text($0)]) })
        publish(library)
        return lead.id
    }

    /// Forgets every face and every name, backups included.
    func erase(_ library: Library) {
        runningTask?.cancel()
        faces = []; seenSignatures = [:]; list = []; tried = []
        library.apply(PeopleIndex())
        let statements = ["DELETE FROM face", "DELETE FROM faces_seen", "DELETE FROM person", "VACUUM"], database = library.database
        Task.detached(priority: .utility) {
            for s in statements { try? database.run(s) }
            for u in Storage.backupList() { if let b = try? Database(u) { for s in statements { try? b.run(s) } } }
        }
    }
}

// MARK: - Views

/// Someone's face, in a circle.
struct Portrait: View {
    let person: Person
    let size: CGFloat
    @Environment(Library.self) private var library
    @State private var image: CGImage?
    private static let cache = NSCache<NSString, CGImage>()

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
            else { Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(.tertiary) }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityLabel(person.name ?? String(localized: "Unnamed person"))
        .task(id: person.cover?.photo) {
            guard let c = person.cover, let a = library.asset(c.photo) else { return }
            let key = "\(c.photo)|\(c.box.x)" as NSString
            if let i = Self.cache.object(forKey: key) { image = i; return }
            let v = c.box
            let im = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let i = Images.local(a, maxSide: v.h > 0.12 ? 1024 : 2048) else { return nil }
                let L = Double(i.width), H = Double(i.height), k = min(max(v.w * L, v.h * H) * 1.7, L, H)
                let x = min(max(0, v.x * L - k / 2), L - k), y = min(max(0, (1 - v.y) * H - k / 2), H - k)
                return i.cropping(to: CGRect(x: x, y: y, width: k, height: k))
            }.value
            if let im { Self.cache.setObject(im, forKey: key) }
            if !Task.isCancelled { image = im }
        }
    }
}

/// Choose one or more people, then sort their photos.
struct PeoplePage: View {
    @Environment(Library.self) private var library
    @Environment(People.self) private var people
    @Environment(Navigation.self) private var nav
    @State private var isMerging = false
    @State private var showsRare = false
    @State private var showsHidden = false
    @State private var renamed: Person?
    @State private var name = ""

    /// Kept in the navigation: they are still there when coming back from sorting.
    private var chosen: [String] { nav.chosenPeople }

    var body: some View {
        let l = people.list.filter { showsHidden ? $0.isHidden : !$0.isHidden && (showsRare || $0.photos.count >= 5 || $0.name != nil) && !$0.photos.isEmpty }
        let c = library.counts(nav.filter), rareCount = people.list.filter { !$0.isHidden && $0.photos.count < 5 && $0.name == nil && !$0.photos.isEmpty }.count, hiddenCount = people.list.filter(\.isHidden).count
        VStack(spacing: 0) {
            if l.isEmpty && !showsHidden {
                if people.isRunning || !people.isRead {
                    ContentUnavailableView { ProgressView() } description: { Text("Looking for the people in your photos…") }
                } else {
                    ContentUnavailableView("No People Yet", systemImage: "person.2", description: Text("People appear here once your photos have been analyzed."))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Click one or more people, then choose what to sort.").font(.callout).foregroundStyle(.secondary)
                        if nav.filter.forPeople.isActive {
                            HStack { Text("Some items are hidden by the filter."); Button("Clear Filter") { nav.filter = Filter(order: nav.filter.order) } }.font(.callout)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 8)], spacing: 14) { ForEach(l) { personCard($0, c["p" + $0.id] ?? 0) } }
                        HStack(spacing: 16) {
                            if rareCount > 0 && !showsHidden { Button(showsRare ? "Hide People Seen Only a Few Times" : "Show \(Format.number(rareCount)) More, Seen Only a Few Times") { showsRare.toggle() } }
                            if hiddenCount > 0 || showsHidden { Button(showsHidden ? "Back to Everyone" : "Show Hidden (\(Format.number(hiddenCount)))") { showsHidden.toggle(); nav.chosenPeople = [] } }
                        }
                        .buttonStyle(.link)
                    }
                    .padding(20)
                }
            }
            if !chosen.isEmpty { bottomBar }
        }
        .navigationTitle("People")
        .navigationSubtitle("")
        .onChange(of: people.list.map(\.id)) { let i = Set(people.list.map(\.id)); nav.chosenPeople.removeAll { !i.contains($0) } }
        .confirmationDialog("Are these \(Format.number(chosen.count)) groups one person?", isPresented: $isMerging) {
            Button("Put Them Together") { if let id = people.merge(chosen, library) { nav.chosenPeople = [id] } }
        } message: { Text("Their photos will be under one face. This can't be undone.") }
        .alert("Name", isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } })) {
            TextField("Name", text: $name)
            Button("Save") { if let p = renamed { people.rename(p.id, name, library) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func personCard(_ p: Person, _ remaining: Int) -> some View {
        let isChosen = chosen.contains(p.id)
        return VStack(spacing: 5) {
            Button { if isChosen { nav.chosenPeople.removeAll { $0 == p.id } } else { nav.chosenPeople.append(p.id) } } label: {
                Portrait(person: p, size: 92)
                    .padding(4)
                    .overlay { Circle().strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 4) }
                    .overlay(alignment: .bottomTrailing) {
                        if isChosen { Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor) }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            Button { rename(p) } label: { Text(p.name ?? String(localized: "Add Name")).font(.callout.weight(p.name == nil ? .regular : .medium)).foregroundStyle(p.name == nil ? Color.accentColor : .primary).lineLimit(1) }
                .buttonStyle(.plain).help("Give this person a name, on this Mac only")
            Text(remaining == 0 ? "Nothing left" : "\(Format.number(remaining)) left").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contextMenu {
            Button("Name…") { rename(p) }
            Button(p.isHidden ? "Show Again" : "Hide") { people.hide([p.id], !p.isHidden, library); nav.chosenPeople.removeAll { $0 == p.id } }
        }
    }

    private func rename(_ p: Person) { name = p.name ?? ""; renamed = p }

    /// What can be sorted with the chosen people, each time with the number of photos.
    private var bottomBar: some View {
        let l = chosen.compactMap(people.person), several = l.count > 1
        return HStack(spacing: 10) {
            HStack(spacing: -12) { ForEach(l.prefix(5)) { Portrait(person: $0, size: 34).overlay(Circle().strokeBorder(.background, lineWidth: 2)) } }
            Text(l.allSatisfy { $0.name != nil } ? l.compactMap(\.name).formatted(.list(type: .and).locale(Format.locale)) : several ? String(localized: "\(Format.number(l.count)) people chosen") : String(localized: "1 person chosen")).fontWeight(.medium).lineLimit(1)
            Button { nav.chosenPeople = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Deselect everyone").accessibilityLabel("Deselect everyone")
            if several { Button("Same Person…") { isMerging = true }.help("These are photos of one person: put them together") }
            Spacer(minLength: 8)
            if several {
                sortButton("At Least One of Them", .anyOfThem, "Photos with any of these people")
                sortButton("Only Them", .onlyThem, "Photos with these people and nobody else")
                sortButton("All Together", .together, "Photos with all of these people, and maybe others", prominent: true)
            } else {
                sortButton("Alone", .onlyThem, "Photos with this person and nobody else")
                sortButton("All Their Photos", .together, "Photos with this person, alone or with others", prominent: true)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    @ViewBuilder private func sortButton(_ t: LocalizedStringKey, _ r: PeopleMatch, _ hint: LocalizedStringKey, prominent: Bool = false) -> some View {
        let s = Source.people(chosen, r), n = library.remaining(s, nav.filter)
        let b = Button { nav.destination = .sort(s) } label: { HStack(spacing: 6) { Text(t); Text(Format.number(n)).opacity(0.7).monospacedDigit() } }.disabled(n == 0).help(hint)
        if prominent { b.buttonStyle(.borderedProminent) } else { b }
    }
}
