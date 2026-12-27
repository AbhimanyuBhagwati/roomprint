import SwiftUI

/// What is known about a scan: how sure its sizes are, what the marks beside them mean, and what was recorded.
struct AboutSheet: View {
    let session: RoomSession
    let units: Units
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let accuracy = session.shownSizes?.accuracy {
                        Card(title: "How sure the sizes are") {
                            SureBar(accuracy: accuracy)
                            Text(accuracy.words(units)).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Card(title: "What the marks mean") {
                        VStack(alignment: .leading, spacing: 12) {
                            meaning("± 1 cm", Theme.good, Theme.goodSoft, "Measured from the LiDAR sensor's own points or in the photos, this closely.")
                            meaning("tape", Theme.onAccent, Theme.accent, "You checked it with a tape.")
                            meaning("check", Theme.warn, Theme.warnSoft, "The scanner, the LiDAR points and the photos do not all agree. Worth a tape.")
                            meaning("≈", Theme.ink2, Theme.surface2, "The scanner's estimate. Good for planning, not for ordering a cabinet.")
                        }
                    }
                    if let notes = session.result?.notes { Card(title: "This design") { Text(notes).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) } }
                    recorded
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle("About this scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") } }
        }
        .watched("about")
    }

    private func meaning(_ mark: String, _ fore: Color, _ back: Color, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(mark).font(.caption.weight(.semibold)).foregroundStyle(fore).padding(.horizontal, 8).padding(.vertical, 3).background(back, in: Capsule()).frame(width: 66, alignment: .leading)
            Text(words).font(.footnote).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
    private var recorded: some View {
        Card(title: "What was recorded") {
            let photos = session.room?.photos ?? [], depth = photos.filter { $0.depth?.file != nil }.count, fm = FileManager.default, s = session.summary
            VStack(spacing: 10) {
                if let date = session.scan.date { line("Scanned", date.formatted(date: .abbreviated, time: .shortened)) }
                line("Walls", s.map { "\($0.walls)" })
                line("Doors and openings", s.map { "\($0.doors + $0.openings)" })
                line("Windows", s.map { "\($0.windows)" })
                line("Things", s.map { "\($0.objects)" })
                line("Photos, each with where it was taken", "\(photos.count)")
                line("Depth maps from the LiDAR sensor", depth > 0 ? "\(depth)" : "none")
                line("Surface mesh", fm.fileExists(atPath: session.scan.folder.appendingPathComponent("mesh.ply").path) ? "yes" : "none")
            }
        }
    }
    private func line(_ title: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline).foregroundStyle(Theme.ink2)
            Spacer(minLength: 12)
            Text(value ?? "–").font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One bar for all the sizes, split by how each is known, with the count of each under it.
struct SureBar: View {
    let accuracy: Measurements.Accuracy

    private var parts: [(count: Int, name: String, color: Color)] {
        [(accuracy.checked, "by tape", Theme.accent), (accuracy.backed, "measured", Theme.good),
         (accuracy.differs, "to check", Theme.warn), (accuracy.rough, accuracy.rough == 1 ? "estimate" : "estimates", Theme.ink3.opacity(0.45))].filter { $0.count > 0 }
    }
    var body: some View {
        let total = max(1, parts.reduce(0) { $0 + $1.count })
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { part in
                        // A part that is there at all is wide enough to be seen.
                        Capsule().fill(part.color).frame(width: max(8, (geo.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(part.count) / CGFloat(total)))
                    }
                }
                .frame(width: geo.size.width, alignment: .leading)
                .clipped()
            }
            .frame(height: 8)
            .clipShape(Capsule())
            // Side by side, or one under the other where the letters are too large for that.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 6) { legend }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("surebar")
    }
    private var legend: some View {
        ForEach(parts, id: \.name) { part in
            HStack(spacing: 5) {
                Circle().fill(part.color).frame(width: 7, height: 7)
                Text("\(part.count)").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.ink)
                Text(part.name).font(.footnote).foregroundStyle(Theme.ink2)
            }
            .fixedSize()
        }
    }
}
