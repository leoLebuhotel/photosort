// Sort by place: a map with the photos grouped as in Photos, groups that split when zooming in, and a list of places to sort next to it.
// Coordinates and place names come from Photos, on this Mac. Only the map background is loaded, from Apple Maps.
import MapKit
import Photos
import SwiftUI

struct Spot: Equatable {
    var latitude: Double
    var longitude: Double
    var name: PlaceName?        // nil until Photos has named it
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// What the rest of the app needs to know.
struct PlaceIndex {
    var spots: [String: Spot] = [:]             // photo → where
    var isReady = false
}

/// What can be sorted from the Places page.
enum PlaceChoice: Hashable {
    case country(String)
    case city(String, String)                   // country, city
    case unnamed                                // coordinates, but no name yet
    case nowhere                                // no coordinates
    case group(MapGroup)

    /// For the counts.
    var key: String {
        switch self {
        case let .country(c): "g" + c
        case let .city(c, v): "g\(c)|\(v)"
        case .unnamed: "g?"
        case .nowhere: "g-"
        case let .group(g): "g#\(g.key)"
        }
    }

    func accepts(_ s: Spot?) -> Bool {
        switch self {
        case let .country(c): s?.name?.country == c
        case let .city(c, v): s?.name?.country == c && s?.name?.city == v
        case .unnamed: s != nil && s?.name == nil
        case .nowhere: s == nil
        case .group: false                      // it has its own list
        }
    }
}

/// Photos next to each other on the map, at the zoom level it had when they were clicked.
struct MapGroup: Hashable {
    let key = UUID()
    let ids: Set<String>
    let title: String
    static func == (a: MapGroup, b: MapGroup) -> Bool { a.key == b.key }
    func hash(into h: inout Hasher) { h.combine(key) }
}

/// Groups the points that would overlap on screen. On its own, so that it can be tested.
enum MapGrouping {
    /// `cell`: the smallest distance between two groups, in the unit of the points. Returns the points of each group, in order.
    static func groups(_ p: [MKMapPoint], cell: Double) -> [[Int]] {
        struct Cell: Hashable { let x: Int, y: Int }
        var cells: [Cell: (ids: [Int], x: Double, y: Double)] = [:]
        for (i, a) in p.enumerated() {
            let k = Cell(x: Int((a.x / cell).rounded(.down)), y: Int((a.y / cell).rounded(.down)))
            cells[k, default: ([], 0, 0)].ids.append(i)
            cells[k]!.x += a.x; cells[k]!.y += a.y
        }
        // neighbors on either side of a grid line belong together: the largest group takes them
        var taken: Set<Cell> = [], r: [[Int]] = []
        func center(_ k: Cell) -> (Double, Double) { let c = cells[k]!, n = Double(c.ids.count); return (c.x / n, c.y / n) }
        for k in cells.keys.sorted(by: { (-cells[$0]!.ids.count, $0.x, $0.y) < (-cells[$1]!.ids.count, $1.x, $1.y) }) where taken.insert(k).inserted {
            var ids = cells[k]!.ids
            let (x, y) = center(k)
            for dx in -1...1 { for dy in -1...1 {
                let n = Cell(x: k.x + dx, y: k.y + dy)
                guard cells[n] != nil, !taken.contains(n) else { continue }
                let (u, v) = center(n)
                if hypot(u - x, v - y) < cell { ids += cells[n]!.ids; taken.insert(n) }
            } }
            r.append(ids.sorted())
        }
        return r
    }
}

@MainActor
@Observable
final class Places {
    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    @ObservationIgnored private var saved: [String: Spot]?
    @ObservationIgnored private var tried: Set<String> = []         // no name yet in Photos: not before the next launch
    @ObservationIgnored private var runningTask: Task<Void, Never>?

    /// Call it when the library has been read or has changed.
    func update(_ library: Library) async {
        guard runningTask == nil else { return }
        let t = Task { await read(library) }
        runningTask = t
        await t.value
        runningTask = nil
    }

    private func read(_ library: Library) async {
        let database = library.database, assets = library.allIDs.compactMap { library.asset($0) }
        if saved == nil {
            saved = await Task.detached(priority: .userInitiated) {
                var r: [String: Spot] = [:]
                try? database.read("SELECT id, latitude, longitude, city, country FROM place") { x in
                    if let id = x.text(0), let c = x.text(4) { r[id] = Spot(latitude: x.real(1), longitude: x.real(2), name: PlaceName(city: x.text(3), country: c)) }
                }
                return r
            }.value
        }
        let known = saved ?? [:]
        // the map can be shown right away; names are added as they are read
        var spots: [String: Spot] = await Task.detached(priority: .userInitiated) {
            var r: [String: Spot] = [:]
            for a in assets {
                guard let c = a.location?.coordinate, CLLocationCoordinate2DIsValid(c), c.latitude != 0 || c.longitude != 0 else { continue }
                let s = known[a.localIdentifier]
                let same = s.map { abs($0.latitude - c.latitude) < 1e-5 && abs($0.longitude - c.longitude) < 1e-5 } ?? false      // moved in Photos since: read its name again
                r[a.localIdentifier] = Spot(latitude: c.latitude, longitude: c.longitude, name: same ? s?.name : nil)
            }
            return r
        }.value
        library.apply(PlaceIndex(spots: spots, isReady: true))
        let todo = assets.filter { a in spots[a.localIdentifier].map { $0.name == nil } ?? false && !tried.contains(a.localIdentifier) }
        guard !todo.isEmpty else { return }
        isRunning = todo.count > 200; done = 0; total = todo.count
        defer { isRunning = false }
        var milestone = 1000
        for k in stride(from: 0, to: todo.count, by: 200) where !Task.isCancelled {
            let batch = Array(todo[k..<min(k + 200, todo.count)])
            let names = await Task.detached(priority: .utility) { batch.map { a in autoreleasepool { PhotosMetadata.place(a) } } }.value
            var e: [(String, [SQLValue])] = []
            for (a, n) in zip(batch, names) {
                let id = a.localIdentifier
                guard let n, let s = spots[id] else { tried.insert(id); continue }
                spots[id]?.name = n
                saved?[id] = spots[id]
                e.append(("INSERT OR REPLACE INTO place VALUES(?, ?, ?, ?, ?)", [.text(id), .real(s.latitude), .real(s.longitude), SQLValue(n.city), .text(n.country)]))
            }
            library.record(e)
            done = k + batch.count
            if done >= milestone && done < todo.count { milestone *= 2; library.apply(PlaceIndex(spots: spots, isReady: true)) }
        }
        library.apply(PlaceIndex(spots: spots, isReady: true))
    }
}

// MARK: - The page

struct PlacesPage: View {
    @Environment(Library.self) private var library
    @Environment(Places.self) private var places
    @Environment(Navigation.self) private var nav
    @State private var points: [MapPhotos.Point] = []
    @State private var target: MapPhotos.Target?
    @State private var search = ""

    private struct City: Identifiable { let country: String, name: String, left: Int; var id: String { country + "|" + name } }
    private struct Country: Identifiable { let code: String, name: String, left: Int, cities: [City]; var id: String { code } }

    var body: some View {
        let c = library.counts(nav.filter), l = countries(c)
        Group {
            if !library.placeIndex.isReady {
                ContentUnavailableView { ProgressView() } description: { Text("Looking for the places in your photos…") }
            } else if library.placeIndex.spots.isEmpty {
                ContentUnavailableView("No Places Yet", systemImage: "map", description: Text("Photos taken with location turned on appear here."))
            } else {
                HStack(spacing: 0) {
                    MapPhotos(points: points, target: target, visible: Binding(get: { nav.mapVisible }, set: { nav.mapVisible = $0 }), asset: { library.asset($0) }, tooltip: { Self.title($0, library) + " · " + Format.n($0.count, .item) }) { ids in
                        sort(.group(MapGroup(ids: Set(ids), title: Self.title(ids, library))))
                    }
                    .frame(minWidth: 320, maxWidth: .infinity)
                    Divider()
                    list(l, c).frame(width: 290)
                }
            }
        }
        .navigationTitle("Places")
        .navigationSubtitle("")
        .task(id: "\(library.version)|\(Storage.json(nav.filter) ?? "")") {
            points = library.allIDs.compactMap { id in library.placeIndex.spots[id].flatMap { s in library.choice(id) == nil && library.matches(id, nav.filter) ? .init(id: id, at: MKMapPoint(s.coordinate)) : nil } }
        }
    }

    private func sort(_ p: PlaceChoice) { nav.destination = .sort(.place(p)) }

    private func countries(_ c: [String: Int]) -> [Country] {
        var cities: [String: [City]] = [:]
        for (k, n) in c where k.hasPrefix("g") && k.contains("|") {
            let p = k.dropFirst().split(separator: "|", maxSplits: 1).map(String.init)
            if p.count == 2 { cities[p[0], default: []].append(City(country: p[0], name: p[1], left: n)) }
        }
        let codes = Set(c.keys.filter { $0.hasPrefix("g") && !$0.contains("|") && $0.count == 3 }.map { String($0.dropFirst()) })
        return codes.map { code in Country(code: code, name: PlaceName.countryName(code), left: c["g" + code] ?? 0, cities: (cities[code] ?? []).sorted { ($1.left, $0.name) < ($0.left, $1.name) }) }
            .sorted { ($1.left, $0.name) < ($0.left, $1.name) }
    }

    /// The places where most is left to sort, then every country with its cities.
    private func list(_ all: [Country], _ c: [String: Int]) -> some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? all : all.compactMap { k in
            if k.name.localizedCaseInsensitiveContains(q) { return k }
            let v = k.cities.filter { $0.name.localizedCaseInsensitiveContains(q) }
            return v.isEmpty ? nil : Country(code: k.code, name: k.name, left: k.left, cities: v)
        }
        let best = all.flatMap(\.cities).sorted { ($1.left, $0.name) < ($0.left, $1.name) }.prefix(5)
        return VStack(spacing: 0) {
            TextField("Search places", text: $search).textFieldStyle(.roundedBorder).padding(10)
            List {
                if q.isEmpty && !best.isEmpty {
                    Section("Most to Sort") { ForEach(best) { v in row(v.name, PlaceName.countryName(v.country), v.left, .city(v.country, v.name), cover: true) } }
                }
                Section("Countries") {
                    ForEach(shown) { k in
                        DisclosureGroup { ForEach(k.cities) { v in row(v.name, nil, v.left, .city(v.country, v.name)) } } label: { row(k.name, nil, k.left, .country(k.code)) }
                    }
                }
                if q.isEmpty, (c["g?"] ?? 0) + (c["g-"] ?? 0) > 0 {
                    Section("Others") {
                        if let n = c["g?"] { row(String(localized: "Place Without a Name"), nil, n, .unnamed) }
                        if let n = c["g-"] { row(String(localized: "No Location"), nil, n, .nowhere) }
                    }
                }
            }
            .listStyle(.inset)
            VStack(alignment: .leading, spacing: 6) {
                if nav.filter.isActive { HStack { Text("Some items are hidden by the filter."); Spacer(); Button("Clear Filter") { nav.filter = Filter(order: nav.filter.order) } } }
                if places.isRunning { ProgressView(value: Double(places.done), total: Double(max(1, places.total))) { Text("Reading place names") }.controlSize(.small) }
                Text("The map background comes from Apple Maps. Your photos and their places stay on this Mac.").foregroundStyle(.secondary)
            }
            .font(.caption).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
        }
    }

    private func row(_ title: String, _ detail: String?, _ n: Int, _ p: PlaceChoice, cover: Bool = false) -> some View {
        HStack(spacing: 8) {
            Button { sort(p) } label: {
                HStack(spacing: 8) {
                    if cover, let a = library.placeIndex.first(p, in: library) { PhotoView(asset: a, fills: true, allowsNetwork: false).frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).lineLimit(1)
                        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 4)
                    Text(Format.number(n)).foregroundStyle(.secondary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Sort these photos")
            if p != .nowhere {
                Button { show(p) } label: { Image(systemName: "map").foregroundStyle(.tint) }.buttonStyle(.plain).help("Show on the map").accessibilityLabel("Show on the map")
            }
        }
    }

    private func show(_ p: PlaceChoice) {
        let r = points.reduce(MKMapRect.null) { p.accepts(library.placeIndex.spots[$1.id]) ? $0.union(MKMapRect(origin: $1.at, size: .init(width: 0, height: 0))) : $0 }
        if !r.isNull { target = .init(area: r) }
    }

    /// The city if most of the group is there, otherwise the country, otherwise something neutral.
    static func title(_ ids: [String], _ library: Library) -> String {
        let names = ids.compactMap { library.placeIndex.spots[$0]?.name }
        let cities = Dictionary(grouping: names, by: { $0 }).mapValues(\.count), countries = Dictionary(grouping: names, by: \.country).mapValues(\.count)
        if let (n, k) = cities.max(by: { ($0.value, $1.key.title) < ($1.value, $0.key.title) }), k * 10 >= ids.count * 6 { return n.city ?? n.countryName }
        if let (n, k) = countries.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), k * 10 >= ids.count * 9 { return PlaceName.countryName(n) }
        return String(localized: "Group on the Map")
    }
}

extension PlaceIndex {
    /// The newest photo that is still to sort there.
    @MainActor func first(_ p: PlaceChoice, in library: Library) -> PHAsset? { library.allIDs.first { p.accepts(spots[$0]) && library.choice($0) == nil }.flatMap { library.asset($0) } }
}

// MARK: - The map

/// The photos on a map, grouped so that they never overlap. Zooming in splits the groups, a click opens one.
struct MapPhotos: NSViewRepresentable {
    struct Point { let id: String; let at: MKMapPoint }
    /// An area to show, asked from the list. Asking twice for the same one works too.
    struct Target: Equatable { let key = UUID(); let area: MKMapRect; static func == (a: Target, b: Target) -> Bool { a.key == b.key } }

    let points: [Point]
    let target: Target?
    /// What the map shows: still the same when coming back from sorting.
    @Binding var visible: MKMapRect?
    let asset: (String) -> PHAsset?
    let tooltip: ([String]) -> String
    let open: ([String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        m.showsZoomControls = true
        m.showsCompass = true
        m.isRotateEnabled = false
        m.isPitchEnabled = false
        m.register(GroupMarker.self, forAnnotationViewWithReuseIdentifier: GroupMarker.name)
        if let visible { m.visibleMapRect = visible; context.coordinator.placed = true }
        return m
    }

    func updateNSView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.ids != points.map(\.id) { c.ids = points.map(\.id); c.refresh(m, pointsChanged: true) }
        if let target, c.target != target { c.target = target; c.show(m, target.area) }
    }

    final class Group: NSObject, MKAnnotation {
        let ids: [String]
        let coordinate: CLLocationCoordinate2D
        init(_ ids: [String], _ c: CLLocationCoordinate2D) { self.ids = ids; coordinate = c }
        var key: String { "\(ids.first ?? "")|\(ids.last ?? "")|\(ids.count)" }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapPhotos
        var ids: [String] = []
        var target: Target?
        var placed = false
        private var cell = 0.0
        private var groups: [Group] = []

        init(_ p: MapPhotos) { parent = p }

        /// Frames an area, with some room around it, and never closer than a neighborhood.
        func show(_ m: MKMapView, _ r: MKMapRect) {
            let small = MKMapPointsPerMeterAtLatitude(MKMapPoint(x: r.midX, y: r.midY).coordinate.latitude) * 3000
            let area = r.insetBy(dx: min(0, (r.width - small) / 2), dy: min(0, (r.height - small) / 2))
            m.setVisibleMapRect(area, edgePadding: .init(top: 60, left: 60, bottom: 60, right: 60), animated: placed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }

        /// Everything if it fits; trips all over the world don't: then the part of the world with the most photos.
        nonisolated static func start(_ p: [MKMapPoint]) -> MKMapRect {
            func frame(_ l: [MKMapPoint]) -> MKMapRect { l.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: .init(width: 0, height: 0))) } }
            let all = frame(p), world = MKMapSize.world.width
            guard all.width > world / 4 || all.height > world / 4, let most = MapGrouping.groups(p, cell: world / 16).max(by: { $0.count < $1.count }) else { return all }
            return frame(most.map { p[$0] })
        }

        func refresh(_ m: MKMapView, pointsChanged: Bool = false) {
            guard m.bounds.width > 1 else { return }
            if !placed && !parent.points.isEmpty {
                show(m, Self.start(parent.points.map(\.at)))
                placed = true
            }
            // in steps of two: moving the map around doesn't change the groups, only zooming does
            let step = pow(2, (log2(60 * m.visibleMapRect.width / m.bounds.width)).rounded(.up))
            if pointsChanged || step != cell {
                cell = step
                let p = parent.points
                groups = MapGrouping.groups(p.map(\.at), cell: step).map { g in
                    let x = g.reduce(0) { $0 + p[$1].at.x } / Double(g.count), y = g.reduce(0) { $0 + p[$1].at.y } / Double(g.count)
                    // on a photo rather than in between: the middle of a coast is in the sea
                    let c = g.min { hypot(p[$0].at.x - x, p[$0].at.y - y) < hypot(p[$1].at.x - x, p[$1].at.y - y) }!
                    return Group(g.map { p[$0].id }, p[c].at.coordinate)
                }
            }
            let area = m.visibleMapRect.insetBy(dx: -m.visibleMapRect.width * 0.2, dy: -m.visibleMapRect.height * 0.2)
            let wanted = Dictionary(groups.filter { area.contains(MKMapPoint($0.coordinate)) }.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            let there = m.annotations.compactMap { $0 as? Group }, keys = Set(there.map(\.key))
            m.removeAnnotations(there.filter { wanted[$0.key] == nil })
            m.addAnnotations(wanted.filter { !keys.contains($0.key) }.map(\.value))
        }

        func mapView(_ m: MKMapView, regionDidChangeAnimated: Bool) {
            refresh(m)
            let r = m.visibleMapRect
            if placed { DispatchQueue.main.async { self.parent.visible = r } }
        }

        func mapView(_ m: MKMapView, viewFor a: any MKAnnotation) -> MKAnnotationView? {
            guard let g = a as? Group else { return nil }
            let v = m.dequeueReusableAnnotationView(withIdentifier: GroupMarker.name, for: g) as? GroupMarker
            v?.show(g.ids.count, g.ids.first.flatMap(parent.asset), parent.tooltip(g.ids))
            return v
        }

        func mapView(_ m: MKMapView, didSelect v: MKAnnotationView) {
            guard let g = v.annotation as? Group else { return }
            m.deselectAnnotation(g, animated: false)
            parent.open(g.ids)
        }
    }
}

/// A photo of the group, with how many there are.
final class GroupMarker: MKAnnotationView {
    static let name = "group"
    private let picture = CALayer(), badge = NSTextField(labelWithString: "")
    private var loading: Task<Void, Never>?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = NSRect(x: 0, y: 0, width: 60, height: 60)
        wantsLayer = true
        displayPriority = .required
        collisionMode = .none
        let border = CALayer()
        border.frame = NSRect(x: 4, y: 4, width: 50, height: 50)
        border.backgroundColor = .white; border.cornerRadius = 9
        border.shadowOpacity = 0.35; border.shadowRadius = 3; border.shadowOffset = CGSize(width: 0, height: -1)
        picture.frame = NSRect(x: 2, y: 2, width: 46, height: 46)
        picture.cornerRadius = 7; picture.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        border.addSublayer(picture)
        layer?.addSublayer(border)
        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white; badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.layer?.cornerRadius = 8
        addSubview(badge)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ n: Int, _ a: PHAsset?, _ tip: String) {
        badge.stringValue = Format.number(n)
        badge.isHidden = n < 2
        let w = max(18, badge.intrinsicContentSize.width + 6)
        badge.frame = NSRect(x: 60 - w, y: 44, width: w, height: 16)
        toolTip = tip
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(tip)
        picture.contents = nil
        loading?.cancel()
        guard let a else { return }
        loading = Task { [weak self] in
            let im = await Task.detached(priority: .userInitiated) { Images.local(a, maxSide: 160) }.value
            if !Task.isCancelled { self?.picture.contents = im }
        }
    }
}
