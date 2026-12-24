// The sidebar: what there is to do first, then the library, then the review.
import SwiftUI

struct Sidebar: View {
    @Environment(Library.self) private var library
    @Environment(Analysis.self) private var analysis
    @Environment(CompressionJob.self) private var job
    @Environment(People.self) private var people
    @Environment(Navigation.self) private var nav
    @AppStorage("sidebarYearsOpen") private var yearsOpen = false
    @AppStorage("sidebarTypesOpen") private var typesOpen = false
    @State private var albumsOpen = false          // the list can be very long: closed again each time the app opens
    @State private var openYears: Set<Int> = []

    var body: some View {
        @Bindable var nav = nav
        let c = library.counts, b = library.pending
        List(selection: $nav.destination) {
            row("Home", "house", nil, .home)
            Section("Sort") {
                row("To Sort", "photo.on.rectangle", c["all"], .sort(.all))
                row("Suggestions", "sparkles.rectangle.stack", analysis.suggestionCount(library), .suggestions)
                row("Similar Photos", "square.stack", analysis.openGroups(library, duplicates: false).count, .similar)
                if c["onThisDay"] != nil { row("On This Day", "calendar", c["onThisDay"], .sort(.onThisDay)) }
                row("Free Up Space", "internaldrive", nil, .freeSpace)
            }
            Section("Library") {
                if people.visible { row("People", "person.2", nil, .people) }
                row("Places", "map", nil, .places)
                DisclosureGroup(isExpanded: $yearsOpen) {
                    ForEach(yearList, id: \.0) { yr, months in
                        DisclosureGroup(isExpanded: Binding(get: { openYears.contains(yr) }, set: { if $0 { openYears.insert(yr) } else { openYears.remove(yr) } })) {
                            ForEach(months) { m in textRow(m.year == 0 ? String(localized: "No Date") : Format.monthName(m.month), c["m\(m.year)-\(m.month)"], .sort(.month(m.year, m.month))) }
                        } label: { textRow(yr == 0 ? String(localized: "No Date") : String(yr), c["y\(yr)"], .sort(.year(yr))) }
                    }
                } label: { Label("Years", systemImage: "calendar.day.timeline.left") }
                DisclosureGroup(isExpanded: $typesOpen) {
                    ForEach(library.types.filter { !$0.ids.isEmpty }) { t in
                        Label(t.title, systemImage: t.icon).badge(c["t\(t.id)"] ?? 0).tag(Destination.sort(.type(t.id)))
                    }
                } label: { Label("Media Types", systemImage: "square.grid.2x2") }
                DisclosureGroup(isExpanded: $albumsOpen) {
                    ForEach(library.albums.filter { !$0.ids.isEmpty }) { a in
                        Label(a.name, systemImage: "rectangle.stack").badge(c["al" + a.id] ?? 0).tag(Destination.sort(.album(a.id))).help(a.title)
                    }
                } label: { Label("Albums", systemImage: "rectangle.stack") }
                row("Already Kept", "checkmark.circle", nil, .sort(.kept))
            }
            Section("Finish") {
                row("Review", "tray.full", b.count, .review)
                row("History", "clock.arrow.circlepath", nil, .history)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(alignment: .leading, spacing: 10) { statusRow; librarySizeRow }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar) }
    }

    private var yearList: [(Int, [MonthGroup])] { Dictionary(grouping: library.months, by: \.year).sorted { $0.key > $1.key }.map { ($0.key, $0.value) } }

    private func row(_ t: LocalizedStringKey, _ icon: String, _ n: Int?, _ d: Destination) -> some View {
        Label(t, systemImage: icon).badge(n ?? 0).tag(d)
    }

    private func textRow(_ t: String, _ n: Int?, _ d: Destination) -> some View { Text(t).badge(n ?? 0).tag(d) }

    /// The size of the library and how much of it is sorted: also visible while sorting.
    @ViewBuilder private var librarySizeRow: some View {
        if let p = library.librarySize { progressRow("Library: \(Format.size(p.total))", Double(p.sorted) / Double(p.total), String(localized: "\(Format.size(p.sorted)) sorted")) }
    }

    /// What the Mac is doing right now, in one line.
    @ViewBuilder private var statusRow: some View {
        if job.status == .running {
            progressRow("Compressing \(job.position) of \(job.total)", job.progress, Format.timeLeft(job.remaining))
        } else if let m = library.measuring {
            progressRow("Measuring sizes", Double(m.done) / Double(max(1, m.total)), nil)
        } else if analysis.isRunning && analysis.total > 0 {
            progressRow("Analyzing photos", Double(analysis.done) / Double(analysis.total),
                       analysis.isPaused ? String(localized: "Paused to save energy") : Format.timeLeft(analysis.remaining))
        } else if people.isRunning && people.total > 0 {
            progressRow("Recognizing people", Double(people.done) / Double(people.total), nil)
        } else if analysis.isComparing {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Comparing photos…").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func progressRow(_ t: LocalizedStringKey, _ v: Double, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.caption)
            ProgressView(value: min(1, max(0, v))).controlSize(.small)
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Analysis {
    /// The groups where something is still undecided.
    func openGroups(_ b: Library, duplicates: Bool) -> [PhotoGroup] {
        _ = b.version
        return (duplicates ? findings.duplicates : findings.groups).filter { g in
            let l = g.ids.filter { b.asset($0) != nil && b.choice($0) != .delete }
            return l.count > 1 && l.contains { b.choice($0) == nil }
        }
    }

    func suggestions(_ r: Reason, _ b: Library) -> [String] { (findings.suggestions[r] ?? []).filter { b.choice($0) == nil && b.asset($0) != nil } }

    func suggestionCount(_ b: Library) -> Int {
        findings.suggestions.keys.reduce(0) { $0 + suggestions($1, b).count } + openGroups(b, duplicates: true).reduce(0) { $0 + $1.removable.count }
    }
}
