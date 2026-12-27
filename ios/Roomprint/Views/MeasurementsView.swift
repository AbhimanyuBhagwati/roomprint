import SwiftUI

/// Every size in the room with how it is known, and a place to check any of them by tape.
struct MeasurementsView: View {
    let scan: Scan
    var roomJSON: String?            // a design's room, when one is being looked at
    var title: String?
    /// Shows the thing itself in the room.
    let onFind: (String) -> Void

    enum Filter: String, CaseIterable, Identifiable {
        case all, backed, check, tape, rough
        var id: String { rawValue }
        var name: String {
            switch self {
            case .all: return "All"
            case .backed: return "Measured"
            case .check: return "To check"
            case .tape: return "By tape"
            case .rough: return "Estimates"
            }
        }
    }

    @Environment(ScanStore.self) private var store
    @AppStorage("units") private var units = Units.m
    @State private var sizes: Measurements?
    @State private var problem: String?
    @State private var checking: Measurements.Row?
    @State private var filter = Filter(rawValue: Launch.filter ?? "") ?? .all
    @State private var search = ""
    @State private var notice: String?
    @State private var tried = false     // the scripted check runs once
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.bad).padding(16)
                }
                if let sizes {
                    // The summary makes way while a size is being looked for.
                    WhenNotSearching {
                        Card(title: "How sure the sizes are") {
                            SureBar(accuracy: sizes.accuracy)
                            Text(sizes.accuracy.words(units)).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                            GapNote(id: scan.id)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 22)
                    }
                    Group {
                        let groups = shown(sizes)
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(group.title).padding(.leading, 4)
                                VStack(spacing: 0) {
                                    ForEach(group.rows) { row in
                                        Button { checking = row } label: { SizeRow(row: row, units: units, find: row.id != "ceiling") }
                                            .buttonStyle(RowButtonStyle())
                                            .accessibilityIdentifier("row-" + row.id)
                                            .overlay(alignment: .topTrailing) {
                                                if row.id != "ceiling" {
                                                    Button { Haptics.tap(); onFind(row.id) } label: {
                                                        Image(systemName: "scope").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.accent)
                                                            .frame(width: 48, height: 46).contentShape(Rectangle())
                                                    }
                                                    .buttonStyle(RowButtonStyle())
                                                    .accessibilityLabel("Show \(row.name) in the room")
                                                    .accessibilityIdentifier("find-" + row.id)
                                                }
                                            }
                                        if row.id != group.rows.last?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 16) }
                                    }
                                }
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                                if let note = group.note, filter == .all, search.isEmpty {
                                    Text(note).font(.footnote).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 22)
                        }
                        if groups.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "ruler").font(.title2).foregroundStyle(Theme.ink3)
                                Text(search.isEmpty ? "Nothing here yet" : "Nothing called “\(search)”").font(.headline).foregroundStyle(Theme.ink)
                                Text(emptyWords).font(.footnote).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40).padding(.horizontal, 32)
                        }
                    }
                } else if problem == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .background(Theme.page)
        // The filters stay in reach under the search field while the list runs beneath them.
        .safeAreaInset(edge: .top, spacing: 0) { if let sizes { chips(sizes) } }
        .navigationTitle(title.map { "Sizes: " + $0 } ?? "Sizes")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a size")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") }
            ToolbarItemGroup(placement: .topBarTrailing) {
                UnitsMenu().equatable()
                if let sizes { ShareLink(item: sizes.text) { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.ink) }.accessibilityLabel("Share the list") }
            }
        }
        .watched("sizes")
        // Read again whenever the scan's files have been worked out again, so the list never shows old figures.
        .task(id: store.scan(scan.id)?.built) {
            await load()
            if let id = Launch.check?.first, !tried { tried = true; checking = sizes?.row(id)?.row }
        }
        .sheet(item: $checking) { row in
            TapeSheet(scan: scan, row: row) {
                Task {
                    await load()
                    notice = "Saved."
                    await store.rewrite(scan)
                }
            }
            .presentationDetents([.medium, .large])
            .presentationCornerRadius(26)
        }
        .toast($notice)
        .animation(.easeOut(duration: 0.2), value: filter)
    }

    private var emptyWords: String {
        if !search.isEmpty { return "Try another word, or clear the search." }
        switch filter {
        case .tape: return "Tap any size and type in what your tape says."
        case .backed: return "Neither the LiDAR points nor the photos could settle a size in this scan."
        case .check: return "Nothing here needs a second look."
        default: return "This scan has no sizes."
        }
    }

    private func chips(_ sizes: Measurements) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { item in
                    // The same counts as the bar above: sizes, not things.
                    let n = sizes.accuracy.count(item.rawValue)
                    if item == .all || n > 0 || item == filter {
                        Button { Haptics.pick(); filter = item } label: {
                            HStack(spacing: 6) {
                                Text(item.name).font(.subheadline.weight(.medium))
                                if item != .all { Text("\(n)").font(.footnote.weight(.semibold)).monospacedDigit().opacity(0.7) }
                            }
                            .foregroundStyle(item == filter ? Theme.onAccent : Theme.ink)
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(item == filter ? Theme.accent : Theme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.hairline.opacity(item == filter ? 0 : 1), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("filter-" + item.rawValue)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10).padding(.bottom, 8)
        }
        .background(Theme.page)
        // A soft edge, so the list fades out under the filters instead of being cut.
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Theme.page, Theme.page.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12).offset(y: 12).allowsHitTesting(false)
        }
    }

    /// The groups after the filter and the search, without the ones left empty.
    private func shown(_ sizes: Measurements) -> [Measurements.Group] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        return sizes.groups.compactMap { group in
            var kept = group
            kept.rows = group.rows.filter { row in
                (filter == .all || row.has(filter.rawValue)) &&
                (words.isEmpty || row.name.lowercased().contains(words) || group.title.lowercased().contains(words) || (row.detail ?? "").lowercased().contains(words))
            }
            return kept.rows.isEmpty ? nil : kept
        }
    }

    private func load() async {
        let scan = scan, roomJSON = roomJSON
        switch await Task.detached(priority: .userInitiated, operation: { Result { try ScanStore.measurements(of: scan, roomJSON: roomJSON) } }).value {
        case .success(let found): sizes = found; problem = nil
        case .failure(let error): problem = error.localizedDescription
        }
    }
}

/// Says so when a part of the measuring did not come to its end, and tries it again. By itself, because it changes with every percent.
private struct GapNote: View {
    let id: String
    @Environment(ScanStore.self) private var store
    var body: some View {
        if let work = store.working[id] { line; WorkLine(work: work) } else if let scan = store.scan(id), let gap = scan.gap {
            line
            Label(gap == .lidar ? "The LiDAR check of this room did not come to its end, so these are the scanner's own sizes." : "The photos of this room could not be measured to the end, so doors, windows and appliances are less exact.", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            Button("Measure again") { Haptics.tap(); store.again(scan) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(RowButtonStyle()).touchable()
                .accessibilityIdentifier("measure-again")
        }
    }
    private var line: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
}

/// Shows what it holds except while the search field is in use.
private struct WhenNotSearching<Content: View>: View {
    @Environment(\.isSearching) private var searching
    @ViewBuilder var content: Content
    var body: some View { if !searching { content } }
}

/// One thing in the list: its name, where it is, and each size with its mark.
private struct SizeRow: View {
    let row: Measurements.Row
    let units: Units
    /// There is a button in its corner.
    let find: Bool
    @Environment(\.planTurned) private var turned

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let detail = row.area.map(units.area) ?? PlanFrame.words(row.detail ?? "", turned: turned)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.name).font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                    if row.unsure == true {
                        Image(systemName: "questionmark.circle").font(.footnote).foregroundStyle(Theme.warn).accessibilityLabel("The scanner was unsure about this one")
                    }
                    Spacer(minLength: 6)
                    if !detail.isEmpty, detail.count <= 14 { Text(detail).font(.footnote).monospacedDigit().foregroundStyle(Theme.ink3).lineLimit(1) }
                }
                .padding(.trailing, find ? 30 : 0)
                // A longer line about it goes under the name, whole.
                if detail.count > 14 { Text(detail).font(.footnote).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true) }
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(row.dims) { dim in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dim.key.uppercased()).font(.caption2.weight(.semibold)).tracking(0.4).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.7)
                        Text((dim.rough ? "≈ " : "") + dim.value(units))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(dim.rough ? Theme.ink2 : Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        SureBadge(dim: dim, units: units)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(dim.key) \(dim.value(units)), \(dim.words(units))")
                }
                // Rows with fewer sizes keep the same columns as the ones with three.
                ForEach(0..<max(0, 3 - row.dims.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

}

/// By itself, so it stays open and takes the tap when the list under it changes meanwhile.
private struct UnitsMenu: View, Equatable {
    @AppStorage("units") private var units = Units.m
    nonisolated static func == (a: Self, b: Self) -> Bool { true }
    var body: some View {
        Menu {
            Picker("Units", selection: $units) { ForEach(Units.allCases) { Text($0.name).tag($0) } }
        } label: { Text(units.short).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.ink) }
        .accessibilityLabel("Units")
    }
}
