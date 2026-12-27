import SwiftUI

/// Over the room while it is being arranged: the way out, the way to keep it, and whatever stands in the way of something.
struct ArrangeTop: View {
    let session: RoomSession
    let arranger: Arranger
    let units: Units

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                GlassButton(title: "Cancel") { Haptics.tap(); if arranger.isChanged { session.ask(.throwAway) } else { session.stopArranging() } }
                    .accessibilityIdentifier("arrange-cancel")
                    .confirmationDialog("Throw your changes away?", isPresented: session.asks(.throwAway), titleVisibility: .visible) {
                        Button("Throw away", role: .destructive) { session.stopArranging() }
                        Button("Keep arranging", role: .cancel) {}
                    } message: { Text("Everything goes back to where it was.") }
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    Text("Arrange").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(arranger.changes == 0 ? "No changes yet" : arranger.changes == 1 ? "1 change" : "\(arranger.changes) changes")
                        .font(.caption2).monospacedDigit().foregroundStyle(Theme.ink2).contentTransition(.numericText())
                        .accessibilityIdentifier("arrange-changes")
                }
                .lineLimit(1)
                .padding(.horizontal, 18).frame(height: 44)
                .glassEffect(Theme.glass, in: .capsule)
                .animation(Theme.quick, value: arranger.changes)
                Spacer(minLength: 0)
                GlassButton(title: "Done", strong: true, busy: session.saving) {
                    Haptics.tap()
                    if arranger.isChanged, session.design != nil { session.ask(.keepHow) } else { Task { await session.keep(asNew: false) } }
                }
                .disabled(session.saving)
                .accessibilityIdentifier("arrange-done")
                .confirmationDialog("Keep these changes?", isPresented: session.asks(.keepHow), titleVisibility: .visible) {
                    Button("Change “\(session.design ?? "")”") { Task { await session.keep(asNew: false) } }
                    Button("Save as a new design") { Task { await session.keep(asNew: true) } }
                    Button("Keep arranging", role: .cancel) {}
                }
            }
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            if let words = trouble {
                Button { next() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                        Text(words).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .glassEffect(Theme.glass, in: .rect(cornerRadius: 19))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("arrange-trouble")
                .transition(.opacity.combined(with: .offset(y: -8)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .animation(Theme.quick, value: trouble)
    }
    private var trouble: String? {
        if arranger.isHolding { return arranger.trouble.map { units == .m ? $0.say : $0.sayFt } }
        guard let first = arranger.warnings.first(where: { $0.id == arranger.selected }) ?? arranger.warnings.first else { return nil }
        let more = arranger.warnings.count - 1
        return first.text(units) + (more > 0 ? "  +\(more)" : "")
    }
    /// Goes to the next thing that is in the way.
    private func next() {
        guard !arranger.warnings.isEmpty else { return }
        let now = arranger.warnings.firstIndex { $0.id == arranger.selected }
        session.pick(arranger.warnings[now.map { ($0 + 1) % arranger.warnings.count } ?? 0].id)
    }
}

/// Undo and redo, something new for the room, and what can be done with the thing that is picked.
struct ArrangeBottom: View {
    let session: RoomSession
    @Bindable var arranger: Arranger
    let units: Units
    @State private var adding = false
    @AppStorage("arranged") private var arrangedBefore = false

    var body: some View {
        VStack(spacing: 12) {
            if let thing = arranger.thing(arranger.selected) { picked(thing).transition(.opacity.combined(with: .offset(y: 14))) }
            else if !arrangedBefore, arranger.changes == 0 {
                Text("Drag anything to move it. It catches on walls and on what stands beside it.")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .glassEffect(Theme.glass, in: .rect(cornerRadius: 22))
                    .padding(.horizontal, 32)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            ZStack {
                GlassChoice(items: [.init(value: .plan, title: "Plan", label: "Floor plan", id: "mode-plan"), .init(value: .model, title: "3D", id: "mode-model")], chosen: session.mode, width: 58) { session.go($0) }
                HStack {
                    HStack(spacing: 0) {
                        step("arrow.uturn.backward", "Undo", arranger.canUndo) { arranger.undo() }
                        step("arrow.uturn.forward", "Redo", arranger.canRedo) { arranger.redo() }
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(Theme.glass, in: .capsule)
                    Spacer()
                    GlassButton(title: "Add", icon: "plus", strong: true, height: 46) { Haptics.tap(); adding = true }
                    .accessibilityIdentifier("arrange-add")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .padding(.bottom, 10)
        // While something is in the hand, what lies over the room steps back.
        .opacity(arranger.sizing ? 0 : arranger.isHolding ? 0.12 : 1)
        .animation(.easeOut(duration: 0.18), value: arranger.sizing)
        .allowsHitTesting(!arranger.isHolding)
        .animation(.easeOut(duration: 0.18), value: arranger.isHolding)
        .animation(Theme.move, value: arranger.selected == nil)
        .onChange(of: arranger.changes) { if arranger.changes > 0 { arrangedBefore = true } }
        .sheet(isPresented: $adding) { AddSheet(units: units) { add($0) } }
        .sheet(isPresented: $arranger.sizing, onDismiss: { session.sheetIsDown() }) {
            // Another thing can be picked while it is up: then it is about that one, from the start.
            if let thing = arranger.thing(arranger.selected) { SizeSheet(thing: thing, units: units) { arranger.resize(width: $0[0], height: $0[1], depth: $0[2]) }.id(thing.id) }
        }
    }

    private func picked(_ thing: Arranger.Thing) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(thing.name).font(.headline).foregroundStyle(Theme.ink).accessibilityIdentifier("arrange-name")
                    Text(Core.screen.sizeWords(thing.size, units: units)).font(.footnote).monospacedDigit().foregroundStyle(Theme.ink2)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Button { session.pick(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink2).frame(width: 30, height: 30).background(Theme.ink.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Let go of it")
                .accessibilityIdentifier("arrange-unpick")
            }
            .padding(.horizontal, 18).padding(.top, 14)
            HStack(spacing: 0) {
                BarButton(icon: "rotate.right", title: "Turn") { arranger.quarterTurn() }.accessibilityIdentifier("arrange-turn")
                BarButton(icon: "arrow.up.left.and.arrow.down.right", title: "Size") { arranger.sizing = true }.accessibilityIdentifier("arrange-size")
                BarButton(icon: "plus.square.on.square", title: "Copy") { arranger.copy() }.accessibilityIdentifier("arrange-copy")
                BarButton(icon: "trash", title: "Remove", tint: Theme.bad) { arranger.remove() }.accessibilityIdentifier("arrange-remove")
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: 420)
        .glassEffect(Theme.glass, in: .rect(cornerRadius: 30))
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
    private func step(_ icon: String, _ name: String, _ can: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(can ? Theme.ink : Theme.ink3.opacity(0.6)).frame(width: 42, height: 46).contentShape(Rectangle())
        }
        .disabled(!can)
        .accessibilityLabel(name)
        .accessibilityIdentifier("arrange-" + name.lowercased())
    }

    private func add(_ item: CatalogueItem) {
        adding = false
        let camera = session.camera, middle = session.mode == .plan
            ? camera.frame.room(CGPoint(x: camera.size.width / 2, y: (camera.size.height - Orbit.bottom + Orbit.top) / 2))
            : CGPoint(x: camera.bounds.midX, y: camera.bounds.midY)
        // It comes in once the list is out of the way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation(Theme.move) { arranger.add(item, near: middle) } }
    }
}

// MARK: Something new for the room

/// The things that can be put in, each with its picture.
private struct AddSheet: View {
    let units: Units
    let choose: (CatalogueItem) -> Void
    @State private var groups: [CatalogueGroup] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            SectionLabel(group.title)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                                ForEach(group.items) { item in
                                    Button { Haptics.tap(); choose(item) } label: { CatalogueCard(item: item, units: units) }
                                        .buttonStyle(CardButtonStyle())
                                        .accessibilityLabel("\(item.name), \(Core.screen.sizeWords(item.size, units: units))")
                                        .accessibilityIdentifier("add-" + item.name)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle("Add to the room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { groups = await Task.detached(priority: .userInitiated) { Core.shared.catalogue() }.value }
        .watched("add")
    }
}

private struct CatalogueCard: View {
    let item: CatalogueItem
    let units: Units
    @State private var picture: UIImage?
    var body: some View {
        VStack(spacing: 6) {
            ZStack { if let picture { Image(uiImage: picture).resizable().scaledToFit().transition(.opacity) } }
                .frame(height: 82).frame(maxWidth: .infinity)
            Text(item.name).font(.footnote.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 11)
        .background(Theme.stand, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .task {
            let made = await ThingPictures.shared.picture(of: item)
            withAnimation(.easeOut(duration: 0.2)) { picture = made }
        }
    }
}

/// Draws each thing of the catalogue once, away from the screen.
actor ThingPictures {
    static let shared = ThingPictures()
    private var ready: [String: UIImage] = [:]

    func picture(of item: CatalogueItem) -> UIImage? {
        if let have = ready[item.name] { return have }
        // A room no bigger than the thing itself, with nothing else in it.
        let w = item.size[0], h = item.size[1], d = item.size[2], x = w / 2, z = d / 2
        var thing: [String: Any] = ["id": "it", "kind": item.kind, "label": item.name.lowercased(), "size": [w, h, d], "center": [0, h / 2, 0], "yaw": 0]
        if !item.colour.isEmpty { thing["color"] = item.colour }
        let room: [String: Any] = ["name": item.name, "floor": ["outline": [[-x, -z], [x, -z], [x, z], [-x, z]]], "walls": [Any](), "openings": [Any](), "objects": [thing], "sections": [Any](), "photos": [Any](), "ceiling": ["height": h]]
        guard let data = try? JSONSerialization.data(withJSONObject: room), let shape = try? Core.shared.shape(roomJSON: String(decoding: data, as: UTF8.self)) else { return nil }
        let made = Studio.portrait(of: RoomModel(shape), side: 116, scale: 3)
        if let made { ready[item.name] = made }
        return made
    }
}

// MARK: Another size

/// The width, depth and height of the thing that is picked, each on a slider.
private struct SizeSheet: View {
    let thing: Arranger.Thing
    let units: Units
    let change: ([Double]) -> Void
    @State private var size: [Double] = [1, 1, 1]
    @State private var first: [Double] = [1, 1, 1]
    @Environment(\.dismiss) private var dismiss
    private static let names = [(0, "Width"), (2, "Depth"), (1, "Height")]
    private var step: Double { units == .m ? 0.01 : 0.0254 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(thing.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).accessibilityIdentifier("size-name")
                Spacer()
                Button { Haptics.tap(); dismiss() } label: { Text("Done").font(.headline).foregroundStyle(Theme.accent) }.accessibilityIdentifier("size-done")
            }
            ForEach(Self.names, id: \.0) { index, name in
                HStack(spacing: 14) {
                    Text(name).font(.subheadline).foregroundStyle(Theme.ink2).frame(width: 56, alignment: .leading)
                    Slider(value: Binding(get: { size[index] }, set: { size[index] = ($0 / step).rounded() * step }), in: range(index)) { editing in if !editing { apply() } }
                        .accessibilityLabel(name)
                        .accessibilityValue(words(size[index]))
                        .accessibilityIdentifier("size-" + name.lowercased())
                    Text(words(size[index])).font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.ink).frame(width: 74, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 26)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(250)])
        .presentationBackgroundInteraction(.enabled)
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
        .onAppear { size = thing.size; first = thing.size }
        .sensoryFeedback(.selection, trigger: size)
    }
    private func words(_ m: Double) -> String { units == .m ? "\(Int((m * 100).rounded())) cm" : Core.screen.feet(m, fine: false) }
    private func range(_ i: Int) -> ClosedRange<Double> { let m = max(0.05, first[i]); return max(0.02, min(m, m * 0.35))...max(m * 2.2, 0.6) }
    private func apply() { if size != thing.size { change(size) } }
}
