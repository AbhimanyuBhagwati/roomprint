import SwiftUI

/// One thing, wall, door, window or room: each of its sizes, how each is known, the
/// photos that show it, and the way in to check it with a tape.
struct ItemSheet: View {
    let scan: Scan
    let row: Measurements.Row
    let group: String
    let photos: [PhotoPage]
    let units: Units
    let onTape: () async -> Void
    /// Told how tall the sheet wants to be: the name, the sizes and the button, with the
    /// top of the photos showing under them as something to pull up.
    var onHeight: (CGFloat) -> Void = { _ in }
    /// Leads to the place in the 3D room that a photo was taken from.
    let stand: (PhotoPage.Spot) -> Void
    let onClose: () -> Void

    @State private var taping = false
    @State private var photo: URL?
    @Namespace private var small
    @Environment(\.planTurned) private var turned

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    VStack(spacing: 0) {
                        ForEach(row.dims) { dim in
                            DimLine(dim: dim, units: units)
                            if dim.id != row.dims.last?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                        }
                    }
                    if row.unsure == true {
                        Label("The scanner was unsure about this one.", systemImage: "questionmark.circle").font(.footnote).foregroundStyle(Theme.warn)
                    }
                    if row.fixed != true {
                        Button { taping = true } label: { Label(row.dims.contains { $0.sure == "tape" } ? "Change the tape sizes" : "Check with a tape", systemImage: "ruler") }
                            .buttonStyle(SecondaryButtonStyle())
                            .accessibilityIdentifier("tape")
                    }
                }
                .background(GeometryReader { box in Color.clear.preference(key: TallKey.self, value: box.size.height) })
                if !photos.isEmpty { strip }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .onPreferenceChange(TallKey.self) { tall in
            // 22 above; below, either the bottom margin or the heading of the photos and the top of the first row of them.
            if tall > 0 { onHeight((tall + 22 + (photos.isEmpty ? 20 : 78)).rounded()) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheet(isPresented: $taping) {
            TapeSheet(scan: scan, row: row) { Task { await onTape() } }
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(26)
        }
        .photoViewer($photo, among: photos, from: small, stand: stand)
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: Self.icon(for: row.id))
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityIdentifier("item-name")
                Text(place).font(.subheadline).foregroundStyle(Theme.ink2).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button { onClose() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink2)
                    .frame(width: 30, height: 30).background(Theme.surface2, in: Circle())
            }
            .accessibilityLabel("Close")
            .accessibilityIdentifier("close-item")
        }
    }

    /// Where it is, or what it is: "Living room", "Bedroom to hallway", "Top side of the plan".
    private var place: String {
        if let area = row.area { return units.area(area) + (row.uneven == true ? " · not a plain rectangle, so these are its longest and widest" : "") }
        if let detail = row.detail, !detail.isEmpty { return PlanFrame.words(detail, turned: turned) }
        if row.added == true { return "Added in this design" }
        if let colon = group.range(of: ": ") { let name = group[colon.upperBound...]; return name.prefix(1).uppercased() + name.dropFirst() }
        return group
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(photos.count == 1 ? "1 photo shows it" : "\(photos.count) photos show it")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { n, page in
                        Button { photo = page.url } label: {
                            FileImage(url: page.url, maxPixel: 360).frame(width: 84, height: 112).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .photoSource(page, in: small, corner: 10)
                        }
                        .buttonStyle(CardButtonStyle())
                        .accessibilityLabel("Photo \(n + 1) of \(photos.count)" + (page.looking.map { ", looking " + $0 } ?? ""))
                    }
                }
            }
            .frame(height: 112)
        }
        .padding(.top, 4)
    }

    static func icon(for id: String) -> String {
        if id == "ceiling" { return "arrow.up.to.line" }
        switch id.split(separator: "-").dropLast().joined(separator: "-") {
        case "space": return "square.dashed"
        case "wall": return "rectangle.split.3x1"
        case "door": return "door.left.hand.closed"
        case "window": return "window.vertical.closed"
        case "opening": return "door.left.hand.open"
        case "sofa", "armchair": return "sofa"
        case "bed": return "bed.double"
        case "table": return "table.furniture"
        case "chair": return "chair"
        case "storage": return "cabinet"
        case "tv": return "tv"
        case "fridge": return "refrigerator"
        case "stove": return "stove"
        case "oven": return "oven"
        case "dishwasher": return "dishwasher"
        case "washer": return "washer"
        case "sink": return "sink"
        case "toilet": return "toilet"
        case "bathtub": return "bathtub"
        case "fireplace": return "fireplace"
        case "stairs": return "stairs"
        default: return "cube"
        }
    }
}

private struct TallKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One size: its name, how it is known in a few words, and the figure with its mark.
private struct DimLine: View {
    let dim: Measurements.Dim
    let units: Units
    @Environment(\.dynamicTypeSize) private var text
    var body: some View {
        Group {
            if text.isAccessibilitySize {
                // Very large letters: the figure keeps its line, and the words go under it.
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) { name; Spacer(minLength: 6); figure }
                        VStack(alignment: .leading, spacing: 2) { name; figure }
                    }
                    SureBadge(dim: dim, units: units)
                    words
                }
                .padding(.vertical, 12)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) { name; words }
                    Spacer(minLength: 6)
                    SureBadge(dim: dim, units: units)
                    figure
                }
                .frame(minHeight: 57)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dim-" + dim.key)
    }
    private var name: some View { Text(dim.key.capitalized).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink) }
    private var words: some View { Text(note).font(.caption).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
    private var figure: some View {
        Text((dim.rough ? "≈ " : "") + dim.value(units))
            .font(.title3.weight(.semibold)).monospacedDigit()
            .foregroundStyle(dim.rough ? Theme.ink2 : Theme.ink)
            .fixedSize()
    }
    /// Where the size comes from. How sure it is stands in the mark beside it already.
    private var note: String {
        var words = dim.words(units)
        if let pm = dim.plusMinus(units), words.hasPrefix(pm + ", ") { words.removeFirst(pm.count + 2) }
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// Type in what a tape says for any of one thing's sizes.
struct TapeSheet: View {
    let scan: Scan
    let row: Measurements.Row
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("units") private var units = Units.m
    @State private var typed: [String: String] = [:]
    @State private var problem: String?
    @State private var asking = false            // the problem is a question ("are you sure?"), not a mistake
    @State private var asked: [String: String] = [:]
    @FocusState private var focus: String?

    private var inches: Bool { units == .ft }
    private static let fractions = ["⅛", "¼", "⅜", "½", "⅝", "¾", "⅞"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Type in what your tape says. Fill in only what you measured.").font(.subheadline).foregroundStyle(Theme.ink2)
                    Picker("Unit", selection: $units) { Text("Centimetres").tag(Units.m); Text("Feet and inches").tag(Units.ft) }.pickerStyle(.segmented)
                    VStack(spacing: 0) {
                        ForEach(row.dims) { dim in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dim.key.capitalized).font(.body).foregroundStyle(Theme.ink)
                                    Text("The app says " + appSays(dim)).font(.caption).monospacedDigit().foregroundStyle(Theme.ink2)
                                }
                                Spacer()
                                TextField("–", text: Binding(get: { typed[dim.key] ?? "" }, set: { typed[dim.key] = $0; problem = nil }))
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(Theme.ink)
                                    .frame(width: inches ? 128 : 104)
                                    .focused($focus, equals: dim.key)
                                    .accessibilityIdentifier("tape-" + dim.key)
                                // With a feet mark in it the number says its own units.
                                Text(inches ? ((typed[dim.key] ?? "").contains("'") ? "" : "in") : "cm").font(.body).foregroundStyle(Theme.ink2).fixedSize().frame(minWidth: 26, alignment: .leading)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .contentShape(Rectangle())
                            .onTapGesture { focus = dim.key }
                            if dim.id != row.dims.last?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 16) }
                        }
                    }
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                    if let problem {
                        Label(problem, systemImage: asking ? "questionmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(asking ? Theme.warn : Theme.bad)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("tape-problem")
                    }
                    Text(inches ? "Inches alone, like 81⅞, or feet and inches, like 6' 9⅞. Clear a number to take it back."
                                : "Clear a number to take it back.")
                        .font(.footnote).foregroundStyle(Theme.ink3)
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle(row.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .principal) { Text(row.name).font(.headline).lineLimit(1).minimumScaleFactor(0.7) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.fontWeight(.semibold) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if focus != nil { keys } }
            .watched("tape")
            .onAppear {
                fill()
                if let c = Launch.check, c.count == 3, c[0] == row.id, row.dims.allSatisfy({ $0.tape == nil }) { units = .m; typed[c[1]] = c[2]; save() }
            }
            .onChange(of: units) { was, now in convert(from: was, to: now) }
            // A tap on a number picks all of it, so the next key replaces it and delete takes it back.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard let field = note.object as? UITextField else { return }
                DispatchQueue.main.async { field.selectAll(nil) }
            }
        }
    }

    /// Above the number pad. A tape is read in feet, inches and fractions, and the pad has none of
    /// those, nor a way to put it away.
    private var keys: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) { signs; hide }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, inches ? 6 : 0)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
    @ViewBuilder private var signs: some View {
        if inches {
            Button { mark("'") } label: { Text("ft").font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Feet").accessibilityIdentifier("tape-feet")
            ForEach(Self.fractions, id: \.self) { fraction in
                Button { mark(fraction) } label: { Text(fraction).font(.system(size: 21)).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityIdentifier("tape-" + fraction)
            }
        }
    }
    private var hide: some View {
        Button { focus = nil } label: { Image(systemName: "keyboard.chevron.compact.down").frame(width: 56, height: 44).contentShape(Rectangle()) }
            .accessibilityLabel("Hide the keyboard").accessibilityIdentifier("tape-done")
    }

    /// The app's own figure for a size, as sure as it is and no surer: the scanner's estimate
    /// is not good to the millimetre, and is not shown as if it were.
    private func appSays(_ dim: Measurements.Dim) -> String {
        let own = dim.tape == nil ? dim.m : dim.m + (dim.off ?? 0)
        let rough = dim.tape == nil ? dim.rough : dim.lidar == nil
        let figure = inches ? Core.screen.feet(own, fine: !rough) : "\(Int((own * 100).rounded())) cm"
        // Kept together on one line: an "about" sign is not left behind at the end of the line before.
        return [rough ? "≈" : nil, figure, dim.plusMinus(units)].compactMap { $0 }.joined(separator: " ").replacingOccurrences(of: " ", with: "\u{00A0}")
    }
    /// What was typed, with its unit where the text does not say it itself ("2.08 m" already does).
    private func typedSays(_ text: String) -> String {
        let marks = inches ? "'′’\"″" : ""
        return text.contains(where: { $0.isLetter || marks.contains($0) }) ? text : text + (inches ? " in" : " cm")
    }
    private func fill() {
        for dim in row.dims { if let tape = dim.tape { typed[dim.key] = Core.screen.tapeText(tape, units: units) } }
    }
    /// The numbers already typed are the same sizes in the other unit.
    private func convert(from was: Units, to now: Units) {
        for (key, text) in typed { if let metres = Core.screen.tapeParse(text, units: was) { typed[key] = Core.screen.tapeText(metres, units: now) } }
        problem = nil
    }
    /// A key above the number pad: the feet mark, or a fraction of an inch, which takes the
    /// place of the fraction or the decimals that end the number now.
    private func mark(_ sign: String) {
        guard let key = focus else { return }
        var text = (typed[key] ?? "").trimmingCharacters(in: .whitespaces)
        if sign == "'" {
            guard !text.isEmpty, !text.contains("'"), text.allSatisfy(\.isNumber) else { Haptics.problem(); return }
            text += "' "
        } else {
            while let last = text.last, Self.fractions.contains(String(last)) { text.removeLast() }
            if let dot = text.lastIndex(of: "."), !text[dot...].contains("'") { text = String(text[..<dot]) }
            text += sign
        }
        Haptics.tap()
        typed[key] = text
        problem = nil
        // The field showed the old number picked out; it must not be typed over now.
        DispatchQueue.main.async {
            guard let field = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.firstResponderField else { return }
            field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
        }
    }
    private func save() {
        var values: [String: Double?] = [:], doubts: [(dim: Measurements.Dim, text: String)] = []
        for dim in row.dims {
            let text = (typed[dim.key] ?? "").trimmingCharacters(in: .whitespaces)
            // An untouched number is left exactly as it was, not rounded again.
            if let tape = dim.tape, text == Core.screen.tapeText(tape, units: units) { continue }
            if text.isEmpty { if dim.tape != nil { values.updateValue(nil, forKey: dim.key) }; continue }
            guard let metres = Core.screen.tapeParse(text, units: units), metres < 100 else {
                problem = "The \(dim.key) is not a size. " + (inches ? "Type inches, like 81.5 or 81⅞, or feet and inches, like 6' 9⅞." : "Type centimetres, like 208 or 207.5.")
                asking = false; focus = dim.key; Haptics.problem(); return
            }
            // Far from what the app measured: more often a slip than a discovery, so it is asked about once.
            if Core.screen.tapeDoubt(metres, app: dim.tape == nil ? dim.m : dim.m + (dim.off ?? 0)), asked[dim.key] != text { doubts.append((dim, text)) }
            values[dim.key] = metres
        }
        if let first = doubts.first {
            for doubt in doubts { asked[doubt.dim.key] = doubt.text }
            problem = "The app says the \(first.dim.key) is \(appSays(first.dim)), and \(typedSays(first.text)) is far from that. If your tape is right, tap Save again."
            asking = true; focus = first.dim.key; Haptics.problem(); return
        }
        do { try ScanStore.saveTape(values, id: row.id, for: scan); Haptics.done(); onSave(); dismiss() }
        catch { problem = "Could not save: " + error.localizedDescription; asking = false }
    }
}

private extension UIView {
    /// The text field that is being typed in, somewhere under this view.
    var firstResponderField: UITextField? {
        if let field = self as? UITextField, field.isFirstResponder { return field }
        for child in subviews { if let found = child.firstResponderField { return found } }
        return nil
    }
}
