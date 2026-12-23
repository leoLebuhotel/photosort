// The review: everything that is waiting, by reason. It can all still be changed. Only then is Photos asked.
import Photos
import SwiftUI

struct ReviewPage: View {
    @Environment(Library.self) private var library
    @Environment(CompressionJob.self) private var job
    @State private var selectedTab = 0
    @State private var selection: Set<String> = []
    @State private var previewed: PHAsset?
    @State private var isConfirming = false
    @State private var confirmingReplace = false
    @State private var isWorking = false
    @State private var outcome: (title: String, detail: String, problems: [String])?
    @State private var errorText: String?

    var body: some View {
        let b = library.pending
        VStack(spacing: 0) {
            if let r = outcome { banner(r) }
            if selectedTab == 0 { deletionTab } else { compressionTab }
        }
        .navigationTitle("Review")
        .navigationSubtitle(b.count == 0 ? "" : String(localized: "\(Format.size(b.space)) will be freed"))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $selectedTab) {
                    Text("To Delete (\(Format.number(b.toDelete)))").tag(0)
                    Text("To Compress (\(Format.number(b.toCompress)))").tag(1)
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { library.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!library.canUndo).help("Undo the last choice (⌘Z)")
            }
        }
        .onAppear { if b.toDelete == 0 && b.toCompress > 0 { selectedTab = 1 } }
        .onChange(of: selectedTab) { selection = [] }
        .alert("Photo Sort", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) { Button("OK") { errorText = nil } } message: { Text(errorText ?? "") }
    }

    private func banner(_ r: (title: String, detail: String, problems: [String])) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(r.problems.isEmpty ? .green : .orange).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).font(.headline)
                Text(r.detail).font(.callout).foregroundStyle(.secondary)
                ForEach(r.problems.prefix(8), id: \.self) { Text($0).font(.callout) }
                if r.problems.count > 8 { Text("And \(Format.number(r.problems.count - 8)) more.").font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Dismiss") { outcome = nil }
        }
        .padding(14).background(.background.secondary, in: RoundedRectangle(cornerRadius: 12)).padding([.horizontal, .top], 20)
    }

    // MARK: - To delete

    @ViewBuilder private var deletionTab: some View {
        let l = library.toDelete
        if l.isEmpty {
            ContentUnavailableView("Nothing to Delete", systemImage: "trash.slash", description: Text("Photos you mark to delete wait here until you confirm."))
        } else {
            let groups = Dictionary(grouping: l) { library.decisions[$0.id]?.reason }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach([Reason?.none] + Reason.allCases.map(Optional.some), id: \.self) { r in
                        if let x = groups[r] {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(r?.title ?? String(localized: "Chosen one by one")).font(.title3.weight(.semibold))
                                    Text("\(Format.n(x.count, .item)) · \(Format.size(x.reduce(0) { $0 + library.size($1) }))").foregroundStyle(.secondary)
                                }
                                PhotoGrid(items: x, selection: $selection, previewed: $previewed) { a in Text(Format.size(library.size(a))) }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .previewSheet($previewed, l)
            HStack(spacing: 12) {
                if selection.isEmpty { Text("Select photos to change your mind. Double-click to see one bigger.").foregroundStyle(.secondary) }
                else {
                    Button("Keep \(Format.n(selection.count, .item))") { keepSelected() }
                    Button("Preview") { previewed = l.first { selection.contains($0.id) } }.keyboardShortcut(.space, modifiers: [])
                }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button(role: .destructive) { isConfirming = true } label: { Text("Delete \(Format.n(l.count, .item))…") }.buttonStyle(.borderedProminent).tint(.red).disabled(isWorking)
            }
            .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            .confirmationDialog("Delete \(Format.n(l.count, .item))?", isPresented: $isConfirming) {
                Button("Delete", role: .destructive) { delete(l) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They will also be removed from iCloud and your other devices, and for everyone if they are in a Shared Library. They stay in Recently Deleted for 30 days. \(Format.size(l.reduce(0) { $0 + library.size($1) })) will be freed once that album is emptied. Your Mac will ask you to confirm.")
            }
        }
    }

    private func keepSelected() {
        library.decide(Dictionary(uniqueKeysWithValues: selection.map { ($0, Decision?.some(Decision(choice: .keep))) }))
        selection = []
    }

    private func delete(_ l: [PHAsset]) {
        isWorking = true
        selection = []
        Task {
            defer { isWorking = false }
            do {
                guard let r = try await library.delete(l) else { return }
                outcome = (String(localized: "\(Format.n(r.count, .item)) moved to Recently Deleted"),
                            String(localized: "\(Format.size(r.bytes)) will be freed when Recently Deleted is emptied, within 30 days."),
                            r.heldBack == 0 ? [] : [String(localized: "\(Format.n(r.heldBack, .item)) held back: the copy you were keeping is no longer there. They are back in To Sort.")])
            } catch { errorText = error.localizedDescription }
        }
    }

    // MARK: - To compress

    @ViewBuilder private var compressionTab: some View {
        let l = library.toCompress
        if l.isEmpty && job.status == .idle {
            ContentUnavailableView("Nothing to Compress", systemImage: "arrow.down.right.and.arrow.up.left", description: Text("Press ↓ while sorting, or open Free Up Space."))
        } else {
            List {
                if !job.failures.isEmpty {
                    Section("Left untouched") { ForEach(Array(job.failures.enumerated()), id: \.offset) { _, e in Label("\(e.name): \(e.message)", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) } }
                }
                Section { ForEach(l) { CompressionRow(asset: $0) { a in previewed = a } } }
            }
            .listStyle(.inset)
            .previewSheet($previewed, l)
            HStack(spacing: 12) {
                if job.status == .running {
                    ProgressView(value: job.progress).frame(maxWidth: 260)
                    Text("\(job.position) of \(job.total) · \(Format.timeLeft(job.remaining))").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Stop") { job.stop() }.help("What is already done is kept")
                } else {
                    let todo = l.count - job.readyItems.count
                    Text(todo > 0 ? "Your Mac prepares the smaller versions first. You can keep sorting meanwhile." : "Everything is ready.").foregroundStyle(.secondary)
                    Spacer()
                    if job.status == .replacing { ProgressView().controlSize(.small) }
                    if todo > 0 { Button("Prepare \(Format.n(todo, .item))") { job.start(library) }.modifier(ProminentIf(isProminent: job.readyItems.isEmpty)) }
                    if !job.readyItems.isEmpty {
                        Button("Replace \(Format.n(job.readyItems.count, .item))… · \(Format.size(job.readyGain))") { confirmingReplace = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar).disabled(job.status == .replacing)
            .sheet(isPresented: $confirmingReplace) { ConfirmReplacement { startReplacement() } }
        }
    }

    private func startReplacement() {
        Task {
            do {
                guard let r = try await job.replace(library) else { return }
                outcome = (String(localized: "\(Format.n(r.count, .item)) replaced"), String(localized: "\(Format.size(r.saved)) will be freed when Recently Deleted is emptied, within 30 days."), r.problems)
            } catch { errorText = error.localizedDescription }
        }
    }
}

private struct ProminentIf: ViewModifier {
    let isProminent: Bool
    func body(content: Content) -> some View { if isProminent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) } }
}

/// What won't follow, said clearly before replacing.
private struct ConfirmReplacement: View {
    let action: () -> Void
    @Environment(Library.self) private var library
    @Environment(CompressionJob.self) private var job
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let rows = job.readyItems.compactMap { p in library.asset(p.id).map { (p, $0, Compressor.losses($0, p.setting, library.sizes($0), isFrozen: p.isFrozen == true, newSize: p.newSize)) } }.filter { !$0.2.isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            Text("Replace \(Format.n(job.readyItems.count, .item)) in Photos?").font(.title2.bold())
            Text("Each smaller version takes the place of its original, with the same date, location, albums and favorite. The originals stay in Recently Deleted for 30 days.").fixedSize(horizontal: false, vertical: true)
            if !rows.isEmpty {
                Text("What won't be kept").font(.headline)
                List(rows, id: \.0.id) { p, _, l in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).fontWeight(.medium)
                        ForEach(l, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                .listStyle(.bordered).frame(height: 240)
            }
            Text("If Photos had recognized people in them, it will have to recognize them again.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Replace") { dismiss(); action() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 540)
    }
}

/// An item to compress: setting, expected gain, status; it's still possible to change one's mind.
private struct CompressionRow: View {
    let asset: PHAsset
    let onPreview: (PHAsset) -> Void
    @Environment(Library.self) private var library
    @Environment(CompressionJob.self) private var job
    @State private var newPicture: CGImage?

    var body: some View {
        let f = library.sizes(asset), r = library.decisions[asset.id]?.setting ?? CompressionSetting(quality: 60, maxSide: 0), prepared = job.preparedItem(asset.id)
        let losses = Compressor.losses(asset, r, f, isFrozen: prepared?.isFrozen == true, newSize: prepared?.newSize)
        HStack(spacing: 12) {
            Button { onPreview(asset) } label: { picture(prepared).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 6)) }.buttonStyle(.plain).help("Preview")
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.date(asset.creationDate)).fontWeight(.medium)
                Text(describe(r)).font(.callout).foregroundStyle(.secondary)
                if !losses.isEmpty { Label(losses.joined(separator: " · "), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(2) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Format.size(f.total)) → \(prepared == nil ? "≈ " : "")\(Format.size(prepared?.after ?? Compressor.estimate(asset, r, f)))").monospacedDigit()
                if prepared != nil { Label("Ready", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
            }
            Menu {
                Button("Keep the Original") { library.decide(asset.id, Decision(choice: .keep)) }
                Button("Delete Instead") { library.decide(asset.id, Decision(choice: .delete)) }
                Button("Decide Later") { library.decide(asset.id, nil) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
        }
        .padding(.vertical, 4)
    }

    /// Another key photo: the new picture, once it is ready.
    @ViewBuilder private func picture(_ p: PreparedItem?) -> some View {
        PhotoView(asset: asset, fills: true, allowsNetwork: false)
            .overlay { if let newPicture { Color.clear.overlay { Image(decorative: newPicture, scale: 1).resizable().aspectRatio(contentMode: .fill) }.clipped() } }
            .task(id: p?.file) {
                newPicture = nil
                guard let p, p.setting.keyTime != nil else { return }
                newPicture = await Task.detached { Compressor.thumbnail(p.file, 160) }.value
            }
    }

    private func describe(_ r: CompressionSetting) -> String {
        if let t = r.trim {
            let a = Format.seconds(t.start, of: asset.duration), b = Format.seconds(t.end, of: asset.duration)
            return String(localized: "Trimmed: \(a) to \(b)") + " · " + (r.isUntouched ? String(localized: "same quality") : describe(r.with(trim: nil)))
        }
        if r.keyTime != nil { return r.removesMotion == true ? String(localized: "New key photo, turned into a still photo") : String(localized: "New key photo, motion kept") }
        if let g = r.keptFile { return g == .jpeg ? String(localized: "Keep the JPEG, untouched") : String(localized: "Keep the RAW, untouched") }
        if r.isUntouched { return r.removesMotion == true ? library.hidesMotion(asset) ? String(localized: "Remove the hidden motion, picture unchanged") : String(localized: "Turn into a still photo, picture unchanged") : String(localized: "Remove the hidden original, picture unchanged") }
        let q = String(localized: "Quality \(r.quality)")
        return r.maxSide > 0 ? q + " · " + (asset.mediaType == .video ? (r.maxSide >= 1920 ? "1080p" : "720p") : String(localized: "\(r.maxSide) px at most")) : q
    }
}

/// Everything that was done, with the space it saved.
struct HistoryPage: View {
    @Environment(Library.self) private var library
    @State private var l: [HistoryEntry] = []
    @State private var sortOrder = [KeyPathComparator(\HistoryEntry.date, order: .reverse)]

    var body: some View {
        Group {
            if l.isEmpty { ContentUnavailableView("No History Yet", systemImage: "clock", description: Text("What you delete or compress is listed here.")) }
            else {
                Table(l, sortOrder: $sortOrder) {
                    TableColumn("Date", value: \.date) { Text("\(Format.date($0.date)) \(Format.time($0.date))") }.width(min: 150, ideal: 190)
                    TableColumn("Name", value: \.name)
                    TableColumn("Action", value: \.action) { Text($0.action == "delete" ? "Deleted" : "Compressed") }.width(min: 80, ideal: 110)
                    TableColumn("Before", value: \.before) { Text(Format.size($0.before)).monospacedDigit() }.width(min: 70, ideal: 90)
                    TableColumn("After", value: \.after) { Text($0.after == 0 ? "–" : Format.size($0.after)).monospacedDigit() }.width(min: 70, ideal: 90)
                }
                .onChange(of: sortOrder) { l.sort(using: sortOrder) }
            }
        }
        .navigationTitle("History")
        .navigationSubtitle(l.isEmpty ? "" : String(localized: "\(Format.size(l.reduce(0) { $0 + $1.before - $1.after })) freed in total"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }.help("Deleted items stay in Recently Deleted for 30 days")
            }
        }
        .onAppear { l = library.history() }
    }
}
