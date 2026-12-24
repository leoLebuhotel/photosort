// The home page: where things stand, then what to sort (photos or videos), in which order, and from where:
// everything, suggestions, similar photos, types, albums, years. The app opens here, never straight on a photo.
import Photos
import SwiftUI

struct HomePage: View {
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(CompressionJob.self) private var job
    @Environment(People.self) private var people
    @Environment(Navigation.self) private var nav
    @AppStorage("homeAlbumsOpen") private var albumsOpen = false
    @State private var search = ""

    var body: some View {
        let c = library.counts(nav.filter)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                header(c)
                if library.pending.count > 0 || job.status != .idle || !job.readyItems.isEmpty { ReviewBanner { nav.destination = .review } }
                filterCard
                sortAllCard(c["all"] ?? 0)
                shortcuts(c)
                if people.visible && !people.shown.isEmpty { peopleRow(c) }
                if library.types.contains(where: { !$0.ids.isEmpty }) { types(c) }
                if library.albums.contains(where: { !$0.ids.isEmpty }) { albums(c) }
                yearsSection(c)
                row(String(localized: "Already Kept"), "heart", c["kept"] ?? 0, hint: "Look again at what you kept", emptyMark: "0") { startSorting(.kept) }
                    .cardBackground()
                if library.authorization == .limited {
                    HStack {
                        Label("Photo Sort can only see some of your photos. Choose Full Access to sort everything.", systemImage: "info.circle").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open System Settings") { openPrivacySettings() }
                    }
                    .font(.callout)
                }
            }
            .padding(24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
        .navigationSubtitle("")
        .onAppear { if nav.openYears == nil { nav.openYears = Set(library.months.first.map { [$0.year] } ?? []) } }
    }

    private func startSorting(_ s: Source) { nav.destination = .sort(s) }

    // MARK: - Where things stand

    private func header(_ c: [String: Int]) -> some View {
        let total = c["total"] ?? 0, remaining = c["all"] ?? 0, freed = library.freedSpace
        let noun: Noun = switch nav.filter.media { case .all: .item; case .photos: .photo; case .videos: .video }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Photo Sort").font(.largeTitle.bold())
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    if let t = library.librarySize { Text("Library: \(Format.size(t.total))").font(.callout.weight(.medium)).help("Edits, hidden originals and Live Photo videos included. Hidden and recently deleted items aren't counted.") }
                    if freed > 0 { Label("\(Format.size(freed)) freed in total", systemImage: "sparkles").font(.callout.weight(.medium)).foregroundStyle(.green) }
                }
            }
            Text(total == 0 ? "Nothing Matches" : remaining == 0 ? "Everything is sorted 🎉" : "\(Format.n(remaining, noun)) to sort").font(.title3.weight(.medium))
            ProgressView(value: Double(total - remaining), total: Double(max(total, 1)))
            HStack {
                Text("\(Format.number(total - remaining)) of \(Format.number(total)) sorted")
                Spacer()
                if library.librarySize != nil { Text("\(Format.size(Int64(c["sortedBytes"] ?? 0))) of \(Format.size(Int64(c["bytes"] ?? 0))) sorted") }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: - What, and in which order

    private var filterCard: some View {
        @Bindable var nav = nav
        var otherFilters = nav.filter
        otherFilters.media = .all
        otherFilters.faces = nil
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text("Show").foregroundStyle(.secondary)
                Picker("Show", selection: $nav.filter.media) { ForEach(Media.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            }
            GridRow {
                Text("Order").foregroundStyle(.secondary)
                Picker("Order", selection: $nav.filter.order) { ForEach(QueueOrder.allCases) { Text($0.short).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            }
            if people.visible && !library.peopleIndex.faceCounts.isEmpty {
                GridRow {
                    Text("Faces").foregroundStyle(.secondary)
                    Picker("Faces", selection: $nav.filter.faces) {
                        Text("Any").tag(FaceCount?.none)
                        ForEach(FaceCount.allCases) { v in Text(v.short).accessibilityLabel(v.title).tag(FaceCount?.some(v)) }
                    }
                    .pickerStyle(.segmented).labelsHidden().help("How many people are in the photo")
                }
            }
            if otherFilters.isActive {       // set while sorting: say so, or the numbers look wrong
                GridRow {
                    Text("Filter").foregroundStyle(.secondary)
                    HStack {
                        Text("Some items are hidden by the filter.").font(.callout)
                        Spacer()
                        Button("Clear Filter") { nav.filter = Filter(media: nav.filter.media, order: nav.filter.order, faces: nav.filter.faces) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .cardBackground()
    }

    private func sortAllCard(_ n: Int) -> some View {
        Button { startSorting(.all) } label: {
            HStack(spacing: 16) {
                Image(systemName: nav.filter.order.icon).font(.system(size: 30, weight: .semibold)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(nav.filter.media == .all ? "Sort everything" : nav.filter.media == .photos ? "Sort all photos" : "Sort all videos").font(.title3.bold())
                    Text(n == 0 ? String(localized: "Nothing left to sort") : String(localized: "\(Format.number(n)) left") + " · " + nav.filter.order.title).font(.subheadline).opacity(0.9)
                }
                Spacer()
                Image(systemName: "play.fill").font(.title2).accessibilityHidden(true)
            }
            .padding(20)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(n == 0)
        .opacity(n == 0 ? 0.6 : 1)
    }

    // MARK: - What the app has prepared

    private func shortcuts(_ c: [String: Int]) -> some View {
        let suggestionTotal = analysis.suggestionCount(library), similarTotal = analysis.openGroups(library, duplicates: false).count, isSearching = analysis.isRunning || !analysis.isReady
        let emptyText = isSearching ? String(localized: "Searching…") : String(localized: "Nothing to Suggest")
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
            shortcutCard("Suggestions", "sparkles.rectangle.stack", .orange, suggestionTotal == 0 ? emptyText : Format.n(suggestionTotal, .item)) { nav.destination = .suggestions }
            shortcutCard("Similar Photos", "square.stack", .teal, similarTotal == 0 ? (isSearching ? emptyText : String(localized: "No Similar Photos Left")) : Format.n(similarTotal, .group)) { nav.destination = .similar }
            if let n = c["onThisDay"] { shortcutCard("On This Day", "calendar", .pink, Format.n(n, .item)) { startSorting(.onThisDay) } }
            shortcutCard("Free Up Space", "internaldrive", .blue, String(localized: "Without deleting anything")) { nav.destination = .freeSpace }
        }
    }

    private func shortcutCard(_ t: LocalizedStringKey, _ icon: String, _ color: Color, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(14)
            .cardBackground()
        }
        .buttonStyle(.plain)
    }

    // MARK: - From where

    /// The people seen most: one click sorts their photos. To choose several of them: the full page.
    private func peopleRow(_ c: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("People").font(.headline)
                Spacer()
                Button("Choose Several, See All") { nav.destination = .people }.buttonStyle(.link)
            }
            HStack(spacing: 6) {
                ForEach(people.shown.prefix(7)) { p in
                    let n = c["p" + p.id] ?? 0
                    Button { startSorting(.people([p.id], .together)) } label: {
                        VStack(spacing: 4) {
                            Portrait(person: p, size: 64)
                            Text(p.name ?? " ").font(.caption.weight(.medium)).lineLimit(1)
                            Text(n == 0 ? "Nothing left" : "\(Format.number(n)) left").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(n == 0)
                    .opacity(n == 0 ? 0.5 : 1)
                    .help("Sort the photos of this person")
                }
            }
            .padding(12)
            .cardBackground()
        }
    }

    private func types(_ c: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Media Types").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                ForEach(library.types.filter { !$0.ids.isEmpty }) { t in
                    // Live Photos open as a grid, with a filter of its own: the one of this page doesn't close it
                    let n = c["t\(t.id)"] ?? 0, isGrid = Source.type(t.id) == .livePhotos
                    Button { startSorting(.type(t.id)) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: t.icon).font(.title3).foregroundStyle(.tint).frame(width: 26).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).font(.subheadline.bold()).lineLimit(1)
                                Text(isGrid ? "\(Format.n(t.ids.count, .photo))" : n == 0 ? "Nothing left" : "\(Format.number(n)) left").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .cardBackground()
                    }
                    .buttonStyle(.plain)
                    .disabled(n == 0 && !isGrid)
                    .opacity(n == 0 && !isGrid ? 0.5 : 1)
                }
            }
        }
    }

    private func albums(_ c: [String: Int]) -> some View {
        let all = library.albums.filter { !$0.ids.isEmpty }
        let list = all.filter { search.isEmpty || all.count <= 12 || $0.title.localizedCaseInsensitiveContains(search) }
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { albumsOpen.toggle() } } label: {
                HStack {
                    Text("Albums").font(.headline)
                    Text(Format.number(all.count)).foregroundStyle(.secondary)
                    Spacer()
                    Chevron(isOpen: albumsOpen)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if albumsOpen {
                if all.count > 12 { TextField("Search albums", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 14).padding(.bottom, 8) }
                LazyVStack(spacing: 0) {
                    ForEach(list) { a in
                        Divider().padding(.leading, 14)
                        row(a.title, "rectangle.stack", c["al" + a.id] ?? 0, thumbnailID: a.ids.first) { startSorting(.album(a.id)) }
                    }
                }
            }
        }
        .cardBackground()
    }

    private func yearsSection(_ c: [String: Int]) -> some View {
        let years = Dictionary(grouping: library.months, by: \.year).sorted { $0.key > $1.key }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Years").font(.headline)
            ForEach(years, id: \.key) { yr, months in
                let n = c["y\(yr)"] ?? 0, isOpen = nav.openYears?.contains(yr) ?? false
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Button { startSorting(.year(yr)) } label: {
                            HStack {
                                Text(yr == 0 ? String(localized: "No Date") : String(yr)).font(.title3.bold())
                                Spacer()
                                if n == 0 { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Nothing left") }
                                else { Text("\(Format.number(n)) left").foregroundStyle(.secondary).monospacedDigit() }
                            }
                            .padding(.vertical, 14).padding(.leading, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(n == 0)
                        .help("Sort the whole year")
                        Button { withAnimation(.snappy) { toggleYear(yr) } } label: { Chevron(isOpen: isOpen).frame(width: 44, height: 44).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .help(isOpen ? "Hide months" : "Show months")
                            .accessibilityLabel(isOpen ? "Hide months" : "Show months")
                    }
                    if isOpen {
                        ForEach(months) { m in
                            Divider().padding(.leading, 14)
                            row(m.year == 0 ? String(localized: "No Date") : Format.monthName(m.month), "calendar", c["m\(m.year)-\(m.month)"] ?? 0, thumbnailID: m.ids.first) { startSorting(.month(m.year, m.month)) }
                        }
                    }
                }
                .cardBackground()
            }
        }
    }

    private func toggleYear(_ yr: Int) {
        var s = nav.openYears ?? []
        if s.remove(yr) == nil { s.insert(yr) }
        nav.openYears = s
    }

    private func row(_ title: String, _ icon: String, _ n: Int, thumbnailID: String? = nil, hint: LocalizedStringKey? = nil, emptyMark: String = "✓", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let id = thumbnailID, let a = library.asset(id) {
                    PhotoView(asset: a, fills: true, allowsNetwork: false).frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                } else {
                    Image(systemName: icon).foregroundStyle(.tint).frame(width: 36, height: 36).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).lineLimit(1)
                    if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(n == 0 ? emptyMark : Format.number(n)).font(.callout.monospacedDigit()).foregroundStyle(n == 0 && emptyMark == "✓" ? .green : .secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(n == 0)
    }
}

private struct Chevron: View {
    let isOpen: Bool
    var body: some View { Image(systemName: "chevron.right").rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(.tertiary) }
}

private extension View {
    func cardBackground() -> some View {
        background(.background.secondary, in: RoundedRectangle(cornerRadius: 16)).contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// What is waiting in Review, or the compression under way.
private struct ReviewBanner: View {
    @Environment(Library.self) private var library
    @Environment(CompressionJob.self) private var job
    let action: () -> Void

    var body: some View {
        let b = library.pending
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: job.status == .running ? "gearshape.2.fill" : "checklist").font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if job.status == .running {
                        Text("Compressing \(job.position) of \(job.total)").font(.headline)
                        HStack(spacing: 8) {
                            ProgressView(value: min(1, max(0, job.progress))).tint(.white).frame(maxWidth: 200)
                            Text(Format.timeLeft(job.remaining)).font(.caption)
                        }
                    } else {
                        Text(title(b)).font(.headline)
                        Text(b.space > 0 ? "\(Format.size(b.space)) will be freed once you confirm" : "Check and confirm").font(.subheadline).opacity(0.9)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .padding(16)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [.red, .orange], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func title(_ b: PendingTotals) -> String {
        var p: [String] = []
        if b.toDelete > 0 { p.append(String(localized: "\(Format.number(b.toDelete)) to delete")) }
        if b.toCompress > 0 { p.append(String(localized: "\(Format.number(b.toCompress)) to compress")) }
        return p.isEmpty ? String(localized: "Review") : p.joined(separator: " · ")
    }
}
