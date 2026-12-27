import SceneKit
import SwiftUI

/// What can be handed on from a room: a plan to print, pictures, a 3D model, the list of sizes, or the whole scan.
struct RoomShareSheet: View {
    @Bindable var session: RoomSession
    let units: Units
    @State private var busy: Kind?
    @State private var share: ShareItems?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case plan, picture, look, model, scan
        var id: String { rawValue }
        var icon: String {
            switch self { case .plan: "doc.richtext"; case .picture: "map"; case .look: "cube"; case .model: "arkit"; case .scan: "macbook.and.iphone" }
        }
        var title: String {
            switch self { case .plan: "Floor plan, to print"; case .picture: "Picture of the plan"; case .look: "Picture in 3D"; case .model: "3D model"; case .scan: "The whole scan" }
        }
        func detail(_ units: Units) -> String {
            switch self {
            case .plan: "PDF, drawn to scale, with every size in \(units == .m ? "metres" : "feet and inches")"
            case .picture: "PNG, for a message"
            case .look: "PNG, as it is first seen"
            case .model: "USDZ, opens in 3D on any iPhone or Mac"
            case .scan: "Every file, for the Mac viewer"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Kind.allCases) { kind in
                        Button { make(kind) } label: {
                            ActionRow(icon: kind.icon, title: kind.title, detail: kind.detail(units), trailing: nil)
                                .overlay(alignment: .trailing) { if busy == kind { ProgressView() } }
                                .padding(.vertical, 5)
                        }
                        .accessibilityIdentifier("share-" + kind.rawValue)
                        if kind != Kind.allCases.last { RowLine() }
                    }
                }
                .buttonStyle(RowButtonStyle())
                .disabled(busy != nil)
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(16)
                if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.bad).padding(.horizontal, 20) }
            }
            .background(Theme.page)
            .navigationTitle("Share “\(session.title)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") } }
        }
        .presentationDetents([.height(480), .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .watched("share")
    }

    private func make(_ kind: Kind) {
        Haptics.tap()
        problem = nil
        busy = kind
        let scan = session.scan, json = session.result?.roomJSON, title = session.title, scene = session.shownScene, sizes = session.shownSizes, summary = session.summary, units = units
        Task {
            // The wheel is on the screen before the work begins: drawing pages needs the main thread.
            try? await Task.sleep(for: .milliseconds(60))
            let file: URL?
            switch kind {
            case .plan: file = scene.flatMap { PlanPaper.pdf($0, sizes: sizes, summary: summary, title: title, date: scan.date, units: units) }
            case .picture: if let scene { file = await PlanPaper.picture(scene, title: title, units: units) } else { file = nil }
            case .look: file = await Task.detached(priority: .userInitiated) { RoomExport.look(scan, json, title: title) }.value
            case .model: file = await Task.detached(priority: .userInitiated) { RoomExport.model(scan, json, title: title) }.value
            case .scan: file = await Task.detached(priority: .userInitiated) { ScanStore.zip(of: scan) }.value
            }
            busy = nil
            if let file { share = ShareItems(urls: [file]) } else { Haptics.problem(); problem = "That could not be made." }
        }
    }
}

/// Files made for handing on, each in a folder that is emptied by the system.
enum RoomExport {
    static func place(_ title: String, _ ending: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined().trimmingCharacters(in: .whitespaces)
        let url = folder.appendingPathComponent((safe.isEmpty ? "Room" : safe) + ending)
        try? FileManager.default.removeItem(at: url)
        return url
    }
    /// The room as it is first seen, on the app's paper.
    static func look(_ scan: Scan, _ json: String?, title: String) -> URL? {
        let size = CGSize(width: 1200, height: 1200)
        guard let room = try? RoomModel.of(scan, json), let picture = Studio.picture(of: room, size: size, scale: 2) else { return nil }
        // As much of it as the room fills, with some air round it.
        let part = filled(picture).insetBy(dx: -70, dy: -70)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let whole = UIGraphicsImageRenderer(size: part.size, format: format).image { context in
            UIColor(hex: 0xF6F5F1).setFill()
            context.fill(CGRect(origin: .zero, size: part.size))
            picture.draw(in: CGRect(origin: CGPoint(x: -part.minX, y: -part.minY), size: size))
        }
        let url = place(title + " in 3D", ".png")
        return (try? whole.pngData()?.write(to: url)) == nil ? nil : url
    }
    /// The box round all of a picture that is not see-through.
    private static func filled(_ picture: UIImage) -> CGRect {
        let all = CGRect(origin: .zero, size: picture.size), n = 300
        var alpha = [UInt8](repeating: 0, count: n * n)
        let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let image = picture.cgImage, let small = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            small.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        let there = alpha.indices.filter { alpha[$0] > 12 }
        guard drawn, let top = there.first.map({ $0 / n }), let bottom = there.last.map({ $0 / n }), let left = there.map({ $0 % n }).min(), let right = there.map({ $0 % n }).max() else { return all }
        let across = all.width / CGFloat(n), down = all.height / CGFloat(n)
        return CGRect(x: CGFloat(left) * across, y: CGFloat(top) * down, width: CGFloat(right - left + 1) * across, height: CGFloat(bottom - top + 1) * down)
    }
    /// The room with its furniture as it stands in the app, in real size.
    static func model(_ scan: Scan, _ json: String?, title: String) -> URL? {
        guard let room = try? RoomModel.of(scan, json, files: true) else { return nil }
        room.withoutShadows()
        let scene = SCNScene(), url = place(title, ".usdz")
        // Its middle is where it will be put down.
        room.node.simdPosition = SIMD3(-room.shape.middle.x, 0, -room.shape.middle.z)
        // This kind of file allows no shape inside another shape, so a window stands beside its wall, not in it.
        for wall in room.node.childNodes where wall.geometry != nil {
            for part in wall.childNodes {
                part.simdTransform = room.node.simdConvertTransform(part.simdTransform, from: wall)
                room.node.addChildNode(part)
            }
        }
        scene.rootNode.addChildNode(room.node)
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

// MARK: On paper

/// The plan for printing. It is drawn at a round scale, 1:50 for most rooms, so a ruler laid on
/// the paper measures the room; the sizes follow in a table.
@MainActor
enum PlanPaper {
    /// Paper as it is used where the phone is set up: Letter or A4, in points.
    static var page: CGSize { Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842) }
    static let margin: CGFloat = 40

    static func pdf(_ scene: PlanScene, sizes: Measurements?, summary: RoomSummary?, title: String, date: Date?, units: Units) -> URL? {
        let url = RoomExport.place(title + " floor plan", ".pdf"), size = page
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: title + " floor plan", kCGPDFContextCreator: "Roomprint"] as CFDictionary) else { return nil }
        let (tables, line) = sizes.map { tables($0, height: size.height - 2 * margin - 60) } ?? ([], 0), pages = 1 + tables.count, lie = lie(scene.bounds, units: units)
        func draw(_ view: some View) {
            context.beginPDFPage(nil)
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
            renderer.proposedSize = ProposedViewSize(size)
            // Paper has no whole points to round to: otherwise every other fine line between the sizes is rounded away.
            renderer.scale = 8
            renderer.render { _, paint in paint(context) }
            context.endPDFPage()
        }
        draw(PlanPage(scene: scene, lie: lie, summary: summary, ceiling: sizes?.row("ceiling")?.row.dims.first, title: title, date: date, units: units, pages: pages))
        for (n, rows) in tables.enumerated() { draw(SizesPage(rows: rows, line: line, title: title, units: units, turned: lie.turned, number: n + 2, pages: pages, first: n == 0)) }
        context.closePDF()
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @MainActor static func picture(_ scene: PlanScene, title: String, units: Units) async -> URL? {
        let wide = scene.bounds.width >= scene.bounds.height, size = CGSize(width: wide ? 1000 : 800, height: wide ? 800 : 1000)
        let inset = EdgeInsets(top: 60, leading: 60, bottom: 60, trailing: 60), lettering = 1.35
        let names = scene.names(pointsPerMetre: PlanFrame(bounds: scene.bounds, size: size, inset: inset, zoom: 1, pan: .zero).scale, lettering: lettering, turned: false)
        let renderer = ImageRenderer(content: ZStack {
            Color(hex: 0xF6F5F1)
            PlanSurface(scene: scene, selected: nil, layers: PlanLayers(), units: units, detailed: true, inset: inset, dark: false, lettering: lettering, zoom: 1, panX: 0, panY: 0, names: names, drawn: 1)
        }.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        renderer.scale = 2
        renderer.isOpaque = true
        // Drawing it needs the main thread, writing it down does not.
        guard let image = renderer.uiImage else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let url = RoomExport.place(title + " plan", ".png")
            return (try? image.pngData()?.write(to: url)) == nil ? nil : url
        }.value
    }

    /// The part of a page that is the plan's, and in it the room round the walls for the dimension lines and their figures.
    static var drawing: CGSize { CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin - 118) }
    static let lines: CGFloat = 40
    struct Lie { var turned: Bool; var points: CGFloat; var scale: String }
    /// How the plan lies on the page: on its side when it can be drawn larger that way.
    static func lie(_ bounds: CGRect, units: Units) -> Lie {
        let room = CGSize(width: drawing.width - 2 * lines, height: drawing.height - 2 * lines)
        let up = scale(bounds, in: room, units: units), side = scale(CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width), in: room, units: units)
        return side.points > up.points * 1.01 ? Lie(turned: true, points: side.points, scale: side.name) : Lie(turned: false, points: up.points, scale: up.name)
    }

    /// The largest round scale at which a plan fits: what one metre is on paper, and what it is called.
    static func scale(_ bounds: CGRect, in room: CGSize, units: Units) -> (points: CGFloat, name: String) {
        let fits = min(room.width / max(0.5, bounds.width), room.height / max(0.5, bounds.height))
        if units == .ft {
            // Scales as they are drawn in feet: so much of an inch for one foot.
            for (inch, name) in [(1.0, "1″ = 1′"), (0.75, "¾″ = 1′"), (0.5, "½″ = 1′"), (0.375, "⅜″ = 1′"), (0.25, "¼″ = 1′"), (0.1875, "3⁄16″ = 1′"), (0.125, "⅛″ = 1′"), (0.0625, "1⁄16″ = 1′")] {
                let points = CGFloat(inch * 72 / 0.3048)
                if points <= fits { return (points, name) }
            }
        } else {
            for part in [10.0, 20, 25, 50, 75, 100, 125, 150, 200, 250] {
                let points = CGFloat(72 / 0.0254 / part)
                if points <= fits { return (points, "1:\(Int(part))") }
            }
        }
        return (fits, "not to scale")
    }

    /// One line of the table: a heading, or a thing with its sizes.
    enum Row { case group(String), size(Measurements.Row) }
    /// The sizes on as few pages as will hold them: rather than a last page with three lines on it, all lines are set a little closer.
    static func tables(_ sizes: Measurements, height: CGFloat) -> (pages: [[Row]], line: CGFloat) {
        let usual = split(sizes, height: height, line: SizesPage.line)
        for line in stride(from: SizesPage.line - 1, through: 18, by: -1) {
            let closer = split(sizes, height: height, line: line)
            if closer.count < usual.count { return (closer, line) }
        }
        return (usual, SizesPage.line)
    }
    private static func split(_ sizes: Measurements, height: CGFloat, line: CGFloat) -> [[Row]] {
        var pages: [[Row]] = [[]], used: CGFloat = 0
        for group in sizes.groups where !group.rows.isEmpty {
            // A heading is never left alone at the foot of a page.
            if used + SizesPage.heading + line * 2 > height, used > 0 { pages.append([]); used = 0 }
            pages[pages.count - 1].append(.group(group.title)); used += SizesPage.heading
            for row in group.rows {
                if used + line > height { pages.append([.group(group.title)]); used = SizesPage.heading }
                pages[pages.count - 1].append(.size(row)); used += line
            }
        }
        return pages.filter { !$0.isEmpty }
    }
}

private struct PlanPage: View {
    let scene: PlanScene
    let lie: PlanPaper.Lie
    let summary: RoomSummary?
    let ceiling: Measurements.Dim?
    let title: String
    let date: Date?
    let units: Units
    let pages: Int

    var body: some View {
        let drawing = PlanPaper.drawing, lines = PlanPaper.lines, inset = EdgeInsets(top: lines, leading: lines, bottom: lines, trailing: lines), lettering = 0.82
        let fit = PlanFrame(bounds: scene.bounds, size: drawing, inset: inset, zoom: 1, pan: .zero, turned: lie.turned).scale
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 22, weight: .semibold))
                Spacer()
                Text(date.map { $0.formatted(date: .long, time: .omitted) } ?? "").font(.system(size: 10)).foregroundStyle(Color(hex: 0x5A646C))
            }
            .frame(height: 30)
            Text(facts).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color(hex: 0x5A646C)).lineLimit(1).minimumScaleFactor(0.7).frame(height: 18, alignment: .top)
            PlanSurface(scene: scene, selected: nil, layers: PlanLayers(), units: units, detailed: true, inset: inset, dark: false, turned: lie.turned,
                        lettering: lettering, zoom: lie.points / fit, panX: 0, panY: 0, names: scene.names(pointsPerMetre: lie.points, lettering: lettering, turned: lie.turned),
                        drawn: 1, print: true)
                .frame(width: drawing.width, height: drawing.height)
            HStack(alignment: .bottom, spacing: 16) {
                ScaleBar(pointsPerMetre: lie.points, units: units)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scale \(lie.scale)").font(.system(size: 10, weight: .semibold))
                    Text(lie.scale == "not to scale" ? "Too large for this paper at a round scale." : "When printed at 100 %, without “fit to page”.").font(.system(size: 8)).foregroundStyle(Color(hex: 0x5A646C))
                }
                Spacer()
                PageFoot(number: 1, pages: pages)
            }
            .frame(height: 40, alignment: .bottom)
        }
        .foregroundStyle(Color(hex: 0x14181B))
        .padding(PlanPaper.margin)
        .background(Color.white)
    }
    private var facts: String {
        var parts = summary.map { ["Floor " + units.area($0.floorArea)] } ?? []
        if let ceiling { parts.append("ceiling " + (ceiling.rough ? "≈ " : "") + ceiling.value(units)) }
        parts.append(scene.things.count == 1 ? "1 thing" : "\(scene.things.count) things")
        parts.append("≈ the scanner's estimate")
        if scene.dims.contains(where: { $0.of == nil && $0.sure == "differs" }) { parts.append("orange: check by hand") }
        return parts.joined(separator: " · ")
    }
}

/// The table: each size with how it is known.
private struct SizesPage: View {
    static let line: CGFloat = 21, heading: CGFloat = 34
    let rows: [PlanPaper.Row]
    let line: CGFloat
    let title: String
    let units: Units
    let turned: Bool
    let number: Int
    let pages: Int
    let first: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(first ? "Every size" : "Every size, continued").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(key).font(.system(size: 8)).multilineTextAlignment(.trailing).foregroundStyle(Color(hex: 0x5A646C))
            }
            .frame(height: 30, alignment: .top)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .group(let name): Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color(hex: 0x0F766E)).frame(height: Self.heading - 6, alignment: .bottom).padding(.bottom, 6)
                case .size(let row): self.row(row)
                }
            }
            Spacer(minLength: 0)
            HStack { Text(title).font(.system(size: 8)).foregroundStyle(Color(hex: 0x5A646C)); Spacer(); PageFoot(number: number, pages: pages) }
        }
        .foregroundStyle(Color(hex: 0x14181B))
        .padding(PlanPaper.margin)
        .background(Color.white)
    }
    /// What the signs beside the sizes mean, as far as they are on this page.
    private var key: String {
        let sizes = rows.flatMap { row -> [Measurements.Dim] in if case .size(let size) = row { size.dims } else { [] } }
        var said: [String] = []
        if sizes.contains(where: { $0.sure == "lidar" || $0.sure == "agrees" }) { said.append("±: measured, and how closely.") }
        if sizes.contains(where: \.rough) { said.append("≈: the scanner's estimate.") }
        if sizes.contains(where: { $0.sure == "differs" }) { said.append("\ncheck: the depth points say something else, so measure it by hand.") }
        return said.joined(separator: " ").replacingOccurrences(of: " \n", with: "\n")
    }
    private func row(_ row: Measurements.Row) -> some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let mark = PlanScene.mark(row.id) { Text(mark).font(.system(size: 8, weight: .semibold)).foregroundStyle(Color(hex: 0x5A646C)).frame(width: 16, alignment: .leading) }
                Text(row.name).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                if row.id.hasPrefix("wall-"), let side = row.detail { Text(PlanFrame.words(side, turned: turned).replacingOccurrences(of: " of the plan", with: "").lowercased()).font(.system(size: 8)).foregroundStyle(Color(hex: 0x66707A)).lineLimit(1) }
            }
            .frame(width: 142, alignment: .leading)
            ForEach(row.dims) { dim in
                HStack(spacing: 4) {
                    Text(dim.key).font(.system(size: 8)).foregroundStyle(Color(hex: 0x66707A))
                    Text((dim.rough ? "≈ " : "") + dim.value(units)).font(.system(size: 10, weight: dim.rough ? .regular : .semibold)).monospacedDigit()
                    if let how = how(dim) { Text(how).font(.system(size: 8)).monospacedDigit().foregroundStyle(Color(hex: dim.sure == "differs" ? 0xB45309 : 0x15803D)) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(0..<max(0, 3 - row.dims.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
        .frame(height: line - 0.5)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0xE4E1D8)).frame(height: 0.5) }
    }
    private func how(_ dim: Measurements.Dim) -> String? {
        switch dim.sure {
        case "tape": return "by tape"
        case "lidar", "agrees": return dim.plusMinus(units)
        case "differs": return "check"
        default: return nil
        }
    }
}

private struct PageFoot: View {
    let number: Int
    let pages: Int
    var body: some View { Text("Roomprint · page \(number) of \(pages)").font(.system(size: 8)).monospacedDigit().foregroundStyle(Color(hex: 0x5A646C)) }
}
