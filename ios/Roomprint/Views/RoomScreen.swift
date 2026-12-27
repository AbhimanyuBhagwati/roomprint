import SwiftUI

/// The way between a room's card on the list and the room on the whole screen.
@MainActor @Observable
final class Door {
    private(set) var session: RoomSession?
    /// 0: the room is its card. 1: it fills the screen.
    fileprivate(set) var open: CGFloat = 0
    /// The buttons come once the room has covered the list, and are the first to go.
    fileprivate(set) var controls = false
    /// The list's own button makes way at once, and comes back when the room is nearly its card again.
    private(set) var covers = false
    /// Where the card's picture is on the screen. Without a card in view the room fades in.
    private(set) var from: CGRect?
    private(set) var isLeaving = false
    /// The whole screen, edge to edge.
    var screen = CGSize.zero
    /// Where each card's picture is now, told by the cards themselves.
    @ObservationIgnored var frames: [String: CGRect] = [:]

    private static var motion: Animation { UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.22) : .spring(response: 0.48, dampingFraction: 0.9) }

    func enter(_ scan: Scan, store: ScanStore, picture: RoomPicture? = nil, fresh: Bool = false) {
        guard session == nil else { return }
        let made = RoomSession(scan, store: store, picture: picture, fresh: fresh)
        from = picture == nil ? nil : frames[scan.id]
        open = 0
        isLeaving = false
        session = made
        Task {
            await Task.yield()          // one picture of it as a card, so there is something to grow from
            guard session === made, !isLeaving else { return }
            withAnimation(Self.motion) { open = 1 } completion: { made.arrived() }
            withAnimation(.easeOut(duration: 0.14)) { covers = true }
            withAnimation(.easeOut(duration: 0.26).delay(0.2)) { controls = true }
        }
    }
    func leave() {
        guard let session, !isLeaving else { return }
        isLeaving = true
        from = session.picture == nil ? nil : frames[session.id] ?? from
        session.leaving(surely: true)
        withAnimation(.easeOut(duration: 0.12)) { controls = false }
        withAnimation(.easeOut(duration: 0.25).delay(0.16)) { covers = false }
        withAnimation(Self.motion) { open = 0 } completion: { [weak self] in
            guard let self, self.session === session else { return }
            session.gone()
            self.session = nil
            self.isLeaving = false
        }
    }
    /// A finger pulls the room back toward its card.
    fileprivate func pull(_ part: CGFloat) {
        guard let session, !isLeaving else { return }
        if open == 1 { from = session.picture == nil ? nil : frames[session.id] ?? from; session.leaving(surely: false); withAnimation(.easeOut(duration: 0.12)) { controls = false } }
        open = min(0.999, max(0.3, 1 - part * 0.62))
    }
    fileprivate func letGo(leaving: Bool) {
        guard open < 1, !isLeaving else { return }
        if leaving { leave(); return }
        withAnimation(Self.motion) { open = 1 }
        withAnimation(.easeOut(duration: 0.26).delay(0.1)) { controls = true }
        session?.staying()
    }
}

/// One room on the whole screen: its plan, the room in 3D, or a small model of it through the
/// camera, with everything that can be done with it one tap away.
struct RoomScreen: View {
    @Bindable var session: RoomSession
    let door: Door
    @Environment(ScanStore.self) private var store
    @AppStorage("units") private var units = Units.m
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Hero(open: still || door.from == nil ? 1 : door.open, from: door.from ?? .zero, room: session.picture?.box ?? .zero) { RoomStage(session: session, units: units) }
                .opacity(still || door.from == nil ? door.open : 1)
                .ignoresSafeArea()
            RoomControls(session: session, door: door, units: units)
                // Over the camera's picture everything is dark glass with light letters, as in the phone's own camera.
                .environment(\.colorScheme, session.mode == .table ? .dark : scheme)
                .opacity(door.controls ? 1 : 0)
                .allowsHitTesting(door.controls && !door.isLeaving)
        }
        // The left edge leads back to the list, as everywhere on the phone.
        .background { EdgePull(isOn: session.arranger == nil, moved: { door.pull(max(0, $0) / 360) }, ended: { door.letGo(leaving: $0 > 110 || $0 + $1 * 0.2 > 230) }).accessibilityHidden(true) }
        .task(id: store.scan(session.id)?.built) { await session.load() }
        .onChange(of: store.scan(session.id)?.pictured) { session.repaint() }
        .onChange(of: store.scan(session.id)?.name) { session.renamed() }
        .sheet(item: $session.sheet, onDismiss: { session.sheetIsDown() }) { SheetContent(which: $0, session: session, units: units) }
        .task(id: session.sheet) { await session.seeToTheSheet() }
        .task(id: session.question) { await session.seeToTheQuestion() }
        .photoViewer($session.photo, among: session.photo == nil ? [] : session.pages()) { session.stand(like: $0) }
        .toast($session.notice, at: .top, 58)
        .watched("room")
        .accessibilityAction(.escape) { if session.arranger == nil { door.leave() } }
        .onAppear { start() }
        .onDisappear { session.gone() }
    }

    /// What a scripted run asks for.
    private func start() {
        if Launch.reply != nil { session.sheet = .ask }
        if Launch.wantsSizes, !Launch.sizesShown { Launch.sizesShown = true; session.sheet = .sizes }
        Task {
            for _ in 0..<100 where session.shownSizes == nil { try? await Task.sleep(for: .milliseconds(50)) }
            if let name = Launch.design, !Launch.selectDone { await session.choose(name) }
            if Launch.arrange, !Launch.selectDone { session.arrange(); for _ in 0..<60 where session.arranger == nil { try? await Task.sleep(for: .milliseconds(50)) } }
            if let id = Launch.select, !Launch.selectDone { session.pick(id) }
            Launch.selectDone = true
            if Launch.arShot || Launch.tour, !Launch.room3DShown { Launch.room3DShown = true; await session.tour(); door.leave() }
        }
    }
}

/// A finger that comes in over the left edge of the screen. One that begins anywhere else, and
/// every tap, is left to whatever is under it.
///
/// It listens on the screen's own view, the way the phone's own way back does, and not as a
/// gesture of the room's: as one of those it now and then took a tap from the button beside it.
private struct EdgePull: UIViewRepresentable {
    let isOn: Bool
    /// How far the finger has come, in points.
    let moved: (CGFloat) -> Void
    /// How far it had come when it let go, and how fast it was.
    let ended: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> Listener { Listener() }
    func updateUIView(_ view: Listener, context: Context) { view.moved = moved; view.ended = ended; view.pull.isEnabled = isOn }
    static func dismantleUIView(_ view: Listener, coordinator: ()) { view.pull.view?.removeGestureRecognizer(view.pull) }

    final class Listener: UIView, UIGestureRecognizerDelegate {
        var moved: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat, CGFloat) -> Void = { _, _ in }
        let pull = UIScreenEdgePanGestureRecognizer()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pull.edges = .left
            pull.delegate = self
            pull.addTarget(self, action: #selector(pulled))
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pull.view?.removeGestureRecognizer(pull)
            guard window != nil else { return }
            // The whole screen's view, but not what comes up over it: a sheet has a view of its own.
            var host: UIView = self
            while !(host.next is UIViewController), let up = host.superview { host = up }
            host.addGestureRecognizer(pull)
        }
        /// Whatever a finger does on the room itself waits until it is clear that it does not come from the edge.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

        @objc private func pulled() {
            let x = pull.translation(in: pull.view).x
            switch pull.state {
            case .began, .changed: moved(x)
            case .ended: ended(x, pull.velocity(in: pull.view).x)
            case .cancelled, .failed: ended(0, 0)
            default: break
            }
        }
    }
}

/// Carries the stage from the card's frame to the whole screen and back: the picture grows with
/// the frame round it, so the room on the card is the room that fills the screen.
private struct Hero<Content: View>: View, Animatable {
    var open: CGFloat
    let from: CGRect
    /// Where the room stands on the whole screen.
    let room: CGRect
    @ViewBuilder var content: Content
    var animatableData: CGFloat { get { open } set { open = newValue } }

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size), p = open, whole = p >= 0.9995 || from.width < 1
            let k0 = room.width > 0 ? RoomPicture.fit(room.size, in: from.size) : 1, k = whole ? 1 : k0 + (1 - k0) * p
            let to = CGPoint(x: room.midX, y: room.midY), middle = CGPoint(x: from.midX + (to.x - from.midX) * p, y: from.midY + (to.y - from.midY) * p)
            let frame = whole ? full : Self.mix(from, full, p)
            ZStack {
                Theme.page
                if !whole { Theme.surface.opacity(1 - p) }
                content
                    .frame(width: full.width, height: full.height)
                    .scaleEffect(k, anchor: .topLeading)
                    .offset(x: whole ? 0 : middle.x - to.x * k, y: whole ? 0 : middle.y - to.y * k)
            }
            .clipShape(Frame(frame: frame, top: whole ? 0 : Theme.corner + (52 - Theme.corner) * p, bottom: whole ? 0 : 52 * p))
        }
    }
    private static func mix(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p, width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
    }
    private struct Frame: Shape {
        var frame: CGRect
        var top: CGFloat
        var bottom: CGFloat
        func path(in rect: CGRect) -> Path {
            top == 0 && bottom == 0 ? Path(rect) : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous).path(in: frame)
        }
    }
}

extension RoomPicture {
    /// How large a room is shown on a card of this size, against the whole screen.
    static func fit(_ room: CGSize, in card: CGSize) -> CGFloat { min((card.width - 20) / max(1, room.width), (card.height - 12) / max(1, room.height)) }
}

// MARK: The stage

/// The pictures of the room, one in front of the other.
struct RoomStage: View {
    @Bindable var session: RoomSession
    let units: Units
    /// The part of the screen that is the room's: the rest is for the buttons and the plan's own two sizes.
    static let inset = EdgeInsets(top: Orbit.top + 16, leading: 40, bottom: Orbit.bottom + 8, trailing: 40)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let stage = session.stage {
                    ModelView(stage: stage)
                        .id(ObjectIdentifier(stage))
                        .opacity(Easel.seen(session.modelShown))
                        .allowsHitTesting(session.mode == .model)
                }
                if let scene = session.shownScene, session.planThere {
                    PlanView(scene: scene, camera: session.camera, selected: session.arranger?.selected ?? session.selected, layers: session.arranger == nil ? session.layers : PlanLayers(names: session.layers.names, sizes: false, spots: false, floor: session.layers.floor),
                             real: session.real, units: units, inset: Self.inset, drawn: session.drawn, live: session.arranger?.live ?? session.gliding, ruler: session.ruler, hands: hands)
                        .opacity(session.planShown)
                        .allowsHitTesting(session.mode == .plan)
                }
                if session.cameraThere { camera.environment(\.colorScheme, .dark).opacity(Easel.seen(session.cameraShown)).allowsHitTesting(session.mode == .table) }
                if let picture = session.picture, session.pictureShown > 0 {
                    Image(uiImage: picture.image).resizable()
                        .frame(width: picture.box.width, height: picture.box.height)
                        .position(x: picture.box.midX, y: picture.box.midY)
                        .opacity(session.pictureShown)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let words = session.problem { StageMessage(icon: "cube.transparent", text: words) }
                else if session.shownScene == nil, session.pictureShown == 0 { Waiting(store: session.store, id: session.id) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // The way from the plan into 3D starts from here, even when the plan itself has not been up yet.
            .onChange(of: geo.size, initial: true) { settle(geo.size) }
            .onChange(of: session.shownScene?.bounds) { settle(geo.size) }
        }
    }
    private func settle(_ size: CGSize) {
        session.camera.size = size
        session.camera.inset = Self.inset
        if let bounds = session.shownScene?.bounds { session.camera.bounds = bounds }
    }

    @ViewBuilder private var camera: some View {
        Color.black
        if let table = session.table {
            TableView(stage: table, onPick: { session.pick($0) })
                .watched("camera")
                .id(ObjectIdentifier(table))
            Color.black.opacity(table.state == .starting ? 1 : 0).allowsHitTesting(false).animation(.easeOut(duration: 0.3), value: table.state)
            switch table.state {
            case .denied:
                StageMessage(icon: "camera", text: "Roomprint may not use the camera. Allow it in Settings to see the room on your table.", button: "Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            case .unsupported: StageMessage(icon: "arkit", text: "This device cannot show the room through its camera.")
            case .failed(let why): StageMessage(icon: "camera", text: why, button: "Try again") { table.begin() }
            default: EmptyView()
            }
        }
    }
    /// What a finger on the plan does just now.
    private var hands: PlanView.Hands {
        var hands = PlanView.Hands()
        hands.pick = { session.pick($0) }
        hands.spot = { session.openPhoto($0) }
        hands.unpick = { session.close() }
        if let arranger = session.arranger {
            hands.grab = { p, frame in arranger.grab(frame.room(p), reach: 18 / frame.scale) }
            hands.move = { _, at, frame in arranger.move(frame.room(at), reach: min(0.12, max(0.015, 7 / frame.scale))) }
            hands.drop = { arranger.drop() }
            hands.twist = { middle, frame in arranger.isNear(frame.room(middle), reach: 60 / frame.scale) && arranger.twist() }
            hands.turn = { arranger.turn($0) }
            hands.turned = { arranger.drop() }
        } else if session.ruler != nil {
            hands.grab = { p, frame in session.grabRuler(p, frame) }
            hands.move = { _, at, frame in session.moveRuler(at, frame) }
            hands.drop = { session.dropRuler() }
        }
        return hands
    }
}

/// There is nothing to show yet: how far the work on it has got, or that nothing will come of it.
private struct Waiting: View {
    let store: ScanStore
    let id: String
    var body: some View {
        if store.hopeless[id] != nil { StageMessage(icon: "exclamationmark.triangle", text: "This scan could not be read. Its files may be damaged or incomplete.") }
        else if let work = store.working[id] { WorkLine(work: work).frame(maxWidth: 240) }
        else { ProgressView().controlSize(.large) }
    }
}

/// A calm card in the middle of the screen: what is the matter, and what to do.
struct StageMessage: View {
    let icon: String
    let text: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.accent)
            Text(text).font(.body).foregroundStyle(Theme.ink).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let button { Button(button, action: action).buttonStyle(PrimaryButtonStyle()) }
        }
        .padding(22)
        .frame(maxWidth: 320)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trouble-3d")
    }
}

// MARK: What lies over it

// A menu that is open is made anew with the view it stands in, and a tap on it is lost while that goes on.
// So each menu is a view of its own that changes only when what is in it does, and what changes
// all the time while a scan is being worked out, the figure under the room's name, is one too.

/// The room's name, and with it the way to its other versions.
private struct VersionMenu: View, Equatable {
    let session: RoomSession
    @AppStorage("units") private var units = Units.m
    nonisolated static func == (a: Self, b: Self) -> Bool { MainActor.assumeIsolated { a.session === b.session } }

    var body: some View {
        Group {
            if session.designs.isEmpty { RoomTitle(session: session, units: units, more: false) } else {
                Menu {
                    Picker("Version", selection: Binding(get: { session.design ?? "" }, set: { name in Task { await session.choose(name.isEmpty ? nil : name) } })) {
                        Label("As scanned", systemImage: "viewfinder").tag("")
                        ForEach(session.designs, id: \.self) { Label($0, systemImage: "wand.and.sparkles").tag($0) }
                    }
                    if session.design != nil {
                        Section { Button(role: .destructive) { session.ask(.deleteDesign) } label: { Label("Delete this design", systemImage: "trash") } }
                    }
                } label: { RoomTitle(session: session, units: units, more: true) }
                .modifier(TitleSpoken(session: session, units: units))
                .accessibilityValue(session.design ?? "As scanned")
                .accessibilityHint("Shows the other versions of the room")
            }
        }
        .accessibilityIdentifier("version")
        .confirmationDialog("Delete the design “\(session.design ?? "")”? The scan itself stays as it is.", isPresented: session.asks(.deleteDesign), titleVisibility: .visible) {
            Button("Delete design", role: .destructive) { Task { await session.deleteDesign() } }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// What the plan shows, the units, and what can be done with the scan itself.
private struct RoomMenu: View, Equatable {
    @Bindable var session: RoomSession
    let door: Door
    @AppStorage("units") private var units = Units.m
    nonisolated static func == (a: Self, b: Self) -> Bool { MainActor.assumeIsolated { a.session === b.session } }

    var body: some View {
        Menu {
            if session.mode == .plan {
                Section("On the plan") {
                    Toggle(isOn: $session.layers.names.animation(Theme.quick)) { Label("Names", systemImage: "textformat") }
                    Toggle(isOn: $session.layers.sizes.animation(Theme.quick)) { Label("Sizes", systemImage: "arrow.left.and.right") }
                    if session.scan.pictured != nil { Toggle(isOn: $session.layers.floor) { Label("Real floor", systemImage: "square.stack.3d.down.right") } }
                    if session.hasPhotos { Toggle(isOn: $session.layers.spots.animation(Theme.quick)) { Label("Where the photos were taken", systemImage: "camera") } }
                }
            }
            Picker("Units", selection: $units) { ForEach(Units.allCases) { Text($0.name).tag($0) } }
            Section {
                Button { session.open(.about) } label: { Label("About this scan", systemImage: "info.circle") }
                Button { session.ask(.name) } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { session.ask(.deleteScan) } label: { Label("Delete scan", systemImage: "trash") }
            }
        } label: { FloatingIcon(name: "ellipsis") }
        .glassEffect(Theme.glass.interactive(), in: .circle)
        .accessibilityLabel("More")
        .accessibilityIdentifier("more")
        .confirmationDialog("Delete this scan and its photos from the phone?", isPresented: session.asks(.deleteScan), titleVisibility: .visible) {
            Button("Delete scan", role: .destructive) { door.leave(); withAnimation(Theme.move) { session.store.delete(session.scan) } }
        }
    }
}

/// The room's name, and under it how large it is or how far the work on it has got.
private struct RoomTitle: View {
    let session: RoomSession
    let units: Units
    /// There are other versions to choose from.
    let more: Bool
    var body: some View {
        HStack(spacing: 7) {
            VStack(spacing: 1) {
                Text(session.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(session.facts(units)).font(.caption2).monospacedDigit().foregroundStyle(Theme.ink2).contentTransition(.numericText())
            }
            .lineLimit(1)
            if more { Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink2) }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .touchable()
        .accessibilityElement(children: .combine)
        .glassEffect((session.design == nil ? Theme.glass : Theme.glassDesign).interactive(more), in: .capsule)
        .animation(Theme.quick, value: session.title)
    }
}
private struct TitleSpoken: ViewModifier {
    let session: RoomSession
    let units: Units
    func body(content: Content) -> some View { content.accessibilityLabel(session.scan.name + ", " + session.facts(units)) }
}
extension RoomSession {
    fileprivate func facts(_ units: Units) -> String {
        // While another room has its turn, this one is as good as it was.
        if let work, !work.waits { return "\(work.brief) · \(Int((work.fraction * 100).rounded())) %" }
        var parts = summary.map { [units.area($0.floorArea)] } ?? []
        if let dim = shownSizes?.row("ceiling")?.row.dims.first { parts.append("ceiling " + (dim.rough ? "≈ " : "") + dim.value(units)) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

private struct RoomControls: View {
    @Bindable var session: RoomSession
    let door: Door
    let units: Units
    @AppStorage("turned3D") private var turnedBefore = false
    @AppStorage("walked3D") private var walkedBefore = false

    var body: some View {
        VStack(spacing: 0) {
            if let arranger = session.arranger {
                ArrangeTop(session: session, arranger: arranger, units: units).transition(.move(edge: .top).combined(with: .opacity))
                Spacer(minLength: 0)
                ArrangeBottom(session: session, arranger: arranger, units: units).transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                top.transition(.move(edge: .top).combined(with: .opacity))
                if session.inside, let scene = session.shownScene {
                    MiniPlan(scene: scene, standing: session.standing, turned: session.camera.turned) { session.stage?.stand(at: $0) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .opacity(session.sheet == .item ? 0 : 1)
                        .animation(.easeOut(duration: 0.18), value: session.sheet == .item)
                        .transition(.scale(scale: 0.7, anchor: .topTrailing).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                bottom.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Whatever has been moved up under the clock fades there, so the time can always be read.
        .background(alignment: .top) {
            LinearGradient(stops: [.init(color: Theme.page, location: 0), .init(color: Theme.page.opacity(0.9), location: 0.5), .init(color: Theme.page.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 74)
                .opacity(1 - session.cameraShown)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .renaming(session.asks(.name), from: session.scan.name) { name in Task { await session.store.rename(session.scan, to: name) } }
        // The phone closed the app in the middle of it.
        .alert("Carry on arranging?", isPresented: session.asks(.goOn), presenting: session.draft) { draft in
            Button("Carry on") { session.resume(draft) }
            Button("Throw away", role: .destructive) { session.dropDraft() }
            Button("Not now", role: .cancel) { session.draft = nil }
        } message: { draft in
            Text("Roomprint was closed before you had kept your " + (draft.changes == 1 ? "change." : "\(draft.changes) changes."))
        }
    }

    // MARK: At the top

    private var top: some View {
        HStack(spacing: 8) {
            FloatingButton(name: "chevron.left") { Haptics.tap(); door.leave() }
                .accessibilityLabel("Back to the rooms")
                .accessibilityIdentifier("back")
            Spacer(minLength: 0)
            VersionMenu(session: session).equatable()
            Spacer(minLength: 0)
            RoomMenu(session: session, door: door).equatable()
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: At the bottom

    private var bottom: some View {
        VStack(spacing: 12) {
            if let words = hint {
                HStack(spacing: 8) {
                    if session.mode == .table, session.table?.state ?? .starting == .starting { ProgressView().controlSize(.small) }
                    Text(words).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                        .id(words)
                        .transition(.blurReplace)
                }
                .padding(.horizontal, 18).padding(.vertical, 11)
                .glassEffect(Theme.glass, in: .rect(cornerRadius: 22))
                .padding(.horizontal, 32)
                .allowsHitTesting(false)
                .accessibilityIdentifier("hint")
                .transition(.opacity.combined(with: .offset(y: 8)))
            }
            ZStack {
                GlassChoice(items: [.init(value: .plan, title: "Plan", label: "Floor plan", id: "mode-plan"), .init(value: .model, title: "3D", id: "mode-model"),
                                    .init(value: .table, title: "AR", label: "AR, a small model through the camera", id: "mode-table")],
                            chosen: session.mode, width: 66) { session.go($0) }
                HStack {
                    if session.mode == .plan {
                        FloatingButton(name: "ruler", on: session.ruler != nil) { session.toggleRuler() }
                            .accessibilityLabel("Ruler")
                            .accessibilityAddTraits(session.ruler == nil ? [] : .isSelected)
                            .accessibilityValue(session.ruler.map { units == .m ? $0.metres : $0.feet } ?? "")
                            .accessibilityIdentifier("ruler")
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                    if session.mode == .model {
                        FloatingButton(name: "figure.walk", on: session.inside) { session.step(inside: !session.inside) }
                            .accessibilityLabel(session.inside ? "Step out of the room" : "Step into the room")
                            .accessibilityAddTraits(session.inside ? .isSelected : [])
                            .accessibilityIdentifier("inside")
                            .disabled(session.modelShown < 1)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                    Spacer()
                    if away {
                        FloatingButton(name: "arrow.counterclockwise") { session.whole() }
                            .accessibilityLabel("Show the whole room")
                            .accessibilityIdentifier("whole")
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            if session.mode != .table { bar.transition(.opacity.combined(with: .offset(y: 20))) }
        }
        .padding(.bottom, 6)
        // A thing's sizes come up over them: nothing is to shine through the glass.
        .opacity(session.sheet == .item ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: session.sheet == .item)
        .animation(Theme.move, value: session.mode)
        .animation(Theme.quick, value: away)
        .animation(.easeOut(duration: 0.25), value: hint)
        // Help that has been taken is not given again.
        .onChange(of: session.turned) { if session.turned { turnedBefore = true } }
        .onChange(of: session.standing.walked) { if session.standing.walked { walkedBefore = true } }
    }
    /// It is not seen whole, or not from where it is first seen.
    private var away: Bool { session.mode == .plan ? !session.camera.isWhole : session.mode == .model && session.turned && !session.inside }

    private var bar: some View {
        HStack(spacing: 0) {
            BarButton(icon: "list.bullet.rectangle", title: "Sizes") { session.open(.sizes) }.accessibilityIdentifier("sizes")
            if session.hasPhotos { BarButton(icon: "photo.on.rectangle", title: "Photos") { session.open(.photos) }.accessibilityIdentifier("photos") }
            BarButton(icon: "arrow.up.and.down.and.arrow.left.and.right", title: "Arrange") { session.arrange() }.accessibilityIdentifier("arrange")
            BarButton(icon: "sparkles", title: "Ask AI") { session.open(.ask) }.accessibilityIdentifier("ask")
            BarButton(icon: "square.and.arrow.up", title: "Share") { session.open(.share) }.accessibilityIdentifier("share")
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 420)
        .glassEffect(Theme.glass, in: .capsule)
        .padding(.horizontal, 16)
        .disabled(session.shownScene == nil)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// The one line of help, when there is something to say.
    private var hint: String? {
        switch session.mode {
        case .plan: return session.ruler == nil ? nil : "Drag an end of the ruler. It catches on corners and edges."
        case .model:
            guard session.modelShown == 1, session.selected == nil else { return nil }
            if session.inside { return walkedBefore ? nil : "Drag to look round. Tap the floor to walk there." }
            return turnedBefore ? nil : "Drag to turn the room. Tap a thing for its sizes."
        case .table:
            guard let table = session.table else { return "Starting the camera…" }
            switch table.state {
            case .starting: return "Starting the camera…"
            case .looking: return table.advice ?? "Point the phone at a table or the floor, and move it slowly."
            case .placed: return table.advice ?? (table.isNew ? "Drag to move it. Pinch to resize it. Twist to turn it." : nil)
            default: return nil
            }
        }
    }
}

/// The plan, small, with where one stands in the room and what one looks at. A tap on it goes there.
private struct MiniPlan: View {
    let scene: PlanScene
    let standing: Standing
    let turned: Bool
    let go: (CGPoint) -> Void
    @Environment(\.colorScheme) private var scheme
    private static let inset = EdgeInsets(top: 9, leading: 9, bottom: 9, trailing: 9)

    var body: some View {
        let b = scene.bounds, wide = turned ? b.height : b.width, high = turned ? b.width : b.height, k = min(110 / max(1, wide), 132 / max(1, high))
        let size = CGSize(width: max(64, wide * k), height: max(64, high * k)), frame = PlanFrame(bounds: b, size: size, inset: Self.inset, zoom: 1, pan: .zero, turned: turned)
        ZStack {
            PlanSurface(scene: scene, selected: nil, layers: PlanLayers(names: false, sizes: false, spots: false), units: .m, detailed: false, inset: Self.inset, dark: scheme == .dark, turned: turned, zoom: 1, panX: 0, panY: 0)
            Eyes(standing: standing, frame: frame)
        }
        .frame(width: size.width, height: size.height)
        .background(Theme.page.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.tap(); go(frame.room($0)) }
        .accessibilityElement()
        .accessibilityLabel("Where you stand, on the plan")
        .accessibilityIdentifier("mini-plan")
    }

    /// Somebody's place on the plan, and what they see from there.
    private struct Eyes: View {
        let standing: Standing
        let frame: PlanFrame
        var body: some View {
            Canvas { context, _ in
                let p = frame.screen(standing.at), ahead = frame.screen(CGVector(dx: -CGFloat(sin(standing.turn)), dy: -CGFloat(cos(standing.turn)))), way = atan2(ahead.dy, ahead.dx)
                var cone = Path()
                cone.move(to: p)
                cone.addArc(center: p, radius: 26, startAngle: .radians(way - 0.4), endAngle: .radians(way + 0.4), clockwise: false)
                cone.closeSubpath()
                context.fill(cone, with: .radialGradient(Gradient(colors: [Theme.accent.opacity(0.6), Theme.accent.opacity(0.05)]), center: p, startRadius: 2, endRadius: 26))
                context.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(.white))
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)), with: .color(Theme.accent))
            }
            .allowsHitTesting(false)
        }
    }
}

/// One of the five things that can be done with a room.
struct BarButton: View {
    let icon: String
    let title: String
    var tint: Color = Theme.ink
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: icon) }
    }
}
private struct BarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? configuration.isPressed ? 0.55 : 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
    }
}

// MARK: The ruler

extension RoomSession {
    func toggleRuler() {
        Haptics.tap()
        close()
        withAnimation(Theme.quick) {
            guard ruler == nil else { ruler = nil; return }
            let frame = camera.frame, y = (camera.size.height - Orbit.bottom + Orbit.top) / 2, x = camera.size.width / 2, half = min(90, 1.2 * frame.scale)
            ruler = Self.lettered(PlanRuler(a: frame.room(CGPoint(x: x - half, y: y)), b: frame.room(CGPoint(x: x + half, y: y))))
        }
    }
    func grabRuler(_ p: CGPoint, _ frame: PlanFrame) -> Bool {
        guard let ruler else { return false }
        let a = PlanScene.distance(frame.screen(ruler.a), p), b = PlanScene.distance(frame.screen(ruler.b), p)
        guard min(a, b) < 44 else { return false }
        self.ruler?.held = a < b ? 0 : 1
        Haptics.tap()
        return true
    }
    func moveRuler(_ p: CGPoint, _ frame: PlanFrame) {
        guard var ruler, let held = ruler.held else { return }
        let at = frame.room(p), caught = shownScene?.catching(at, reach: 13 / frame.scale), was = ruler.caught[held]
        if held == 0 { ruler.a = caught ?? at } else { ruler.b = caught ?? at }
        // Nearly straight along the room is meant to be straight.
        if caught == nil {
            let other = held == 0 ? ruler.b : ruler.a, slack = 7 / frame.scale
            if abs(at.x - other.x) < slack { if held == 0 { ruler.a.x = other.x } else { ruler.b.x = other.x } }
            if abs(at.y - other.y) < slack { if held == 0 { ruler.a.y = other.y } else { ruler.b.y = other.y } }
        }
        ruler.caught[held] = caught != nil
        if caught != nil, !was { Haptics.pick() }
        self.ruler = Self.lettered(ruler)
    }
    private static func lettered(_ ruler: PlanRuler) -> PlanRuler {
        var ruler = ruler
        ruler.metres = String(format: "%.2f m", Double(ruler.length))
        ruler.feet = Core.screen.feet(Double(ruler.length), fine: false)
        return ruler
    }
    func dropRuler() { ruler?.held = nil }
}

extension PlanScene {
    /// The corner nearest to a point, or else the nearest spot on an edge: of a thing, or of a
    /// wall, a door or a window on the side that was measured. Never the back of a wall: how
    /// thick it is nobody measured.
    func catching(_ p: CGPoint, reach: CGFloat) -> CGPoint? {
        let edges = walls.map { ($0.face, false) } + gaps.map { ($0.face, false) } + things.map { ($0.points, $0.closed) }
        var best: (at: CGPoint, far: CGFloat)?
        for (points, _) in edges { for q in points { let far = Self.distance(p, q); if far < reach, far < best?.far ?? .infinity { best = (q, far) } } }
        if let best { return best.at }
        for (points, closed) in edges where points.count > 1 {
            for (i, a) in points.enumerated() {
                guard closed || i + 1 < points.count else { continue }
                let b = points[(i + 1) % points.count], dx = b.x - a.x, dy = b.y - a.y, long = dx * dx + dy * dy
                guard long > 0 else { continue }
                let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / long)), q = CGPoint(x: a.x + dx * t, y: a.y + dy * t), far = Self.distance(p, q)
                if far < reach * 0.8, far < best?.far ?? .infinity { best = (q, far) }
            }
        }
        return best?.at
    }
}

// MARK: Sheets

/// What comes up from below for each of the buttons.
private struct SheetContent: View {
    let which: RoomSession.Sheet
    @Bindable var session: RoomSession
    let units: Units
    /// As tall as what a thing's sheet has to say: it measures itself and says so.
    @State private var height: CGFloat = 340

    var body: some View { content.environment(\.planTurned, session.camera.turned) }
    @ViewBuilder private var content: some View {
        switch which {
        case .item: item
        case .sizes:
            NavigationStack { MeasurementsView(scan: session.scan, roomJSON: session.result?.roomJSON, title: session.design, onFind: { session.find($0) }) }
                .presentationDragIndicator(.visible)
        case .photos: PhotosSheet(pages: session.pages()) { session.stand(like: $0) }.presentationDragIndicator(.visible)
        case .ask: AskSheet(session: session).presentationDragIndicator(.visible)
        case .share: RoomShareSheet(session: session, units: units)
        case .about: AboutSheet(session: session, units: units).presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder private var item: some View {
        Group {
            if let id = session.selected ?? last, let found = session.shownSizes?.row(id) {
                ItemSheet(scan: session.scan, row: found.row, group: found.group, photos: Array(session.pages(showing: id).prefix(24)), units: units, onTape: { await session.tapeChanged() },
                          onHeight: { height = $0; session.covered = $0; session.reveal() }, stand: { session.stand(like: $0) }) { session.close() }
                    .onAppear { last = id }
                    .onChange(of: id) { last = id }
            } else { Color.clear }
        }
        .presentationDetents([.height(height), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(height)))
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
    }
    /// What it showed last, for as long as it takes to go down.
    @State private var last: String?
}

/// Every photo of a scan, in a grid.
struct PhotosSheet: View {
    let pages: [PhotoPage]
    let stand: (PhotoPage.Spot) -> Void
    @State private var photo: URL?
    @Namespace private var small
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 3)], spacing: 3) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        Button { Haptics.tap(); photo = page.url } label: {
                            Color.clear.aspectRatio(3 / 4, contentMode: .fit)
                                .overlay { FileImage(url: page.url, maxPixel: 420) }
                                .clipped()
                                .contentShape(Rectangle())
                                .photoSource(page, in: small)
                        }
                        .buttonStyle(CardButtonStyle())
                        .accessibilityLabel("Photo \(index + 1), looking \(page.looking ?? "at the room")")
                        .accessibilityIdentifier("photo-\(index + 1)")
                    }
                }
            }
            .background(Theme.page)
            .navigationTitle(pages.count == 1 ? "1 photo" : "\(pages.count) photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") } }
            .photoViewer($photo, among: pages, from: small, stand: stand)
        }
        .watched("photos")
    }
}

// MARK: By itself

extension RoomSession {
    /// `-arshot`, for a real phone, where no test can tap: 3D, the camera, 3D, the camera and 3D
    /// again, with a picture of each, how long it took and how much memory was in use, in
    /// Documents/debug. `-tour`: the same without the camera, once into the room and out of it, and
    /// once more the moment in which the real floor and walls come in.
    func tour() async {
        let folder = StallWatch.folder
        var lines: [String] = []
        func tell(_ words: String) {
            lines.append(words + "  \(StallWatch.memory) MB")
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tour.txt"), atomically: true, encoding: .utf8)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        tell("start")
        // The most memory it ever had, looked at while nothing else is.
        var most = 0
        let watch = Task { while !Task.isCancelled { most = max(most, StallWatch.memory); try? await Task.sleep(for: .milliseconds(30)) } }
        defer { watch.cancel() }
        for (n, which) in (Launch.arShot ? [Mode.model, .plan, .model, .table, .model, .table, .plan] : [.model, .plan, .model, .plan]).enumerated() {
            try? await Task.sleep(for: .seconds(1.5))
            let asked = CACurrentMediaTime()
            go(which)
            func since() -> String { String(format: "%.2f s", CACurrentMediaTime() - asked) }
            var said = ""
            // Every step it goes through on the way, for twenty seconds at most.
            while CACurrentMediaTime() - asked < 20 {
                let now: String
                switch which {
                case .plan: now = planShown == 1 ? "the plan is up" : "nothing yet"
                case .model: now = modelShown == 1 ? "3D is up" : problem ?? "nothing yet"
                case .table: now = table.map { "camera \($0.state)" + ($0.advice.map { " (\($0))" } ?? "") } ?? problem ?? "nothing yet"
                }
                if now != said { said = now; tell("\(n + 1)  \(since())  \(now)") }
                if which == .plan, planShown == 1 { break }
                if which == .model, modelShown == 1 { break }
                if which == .table, let table, table.state != .starting, table.state != .looking { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .seconds(which == .table ? 2.5 : 1.5))
            if let table { try? table.view.snapshot().jpegData(compressionQuality: 0.8)?.write(to: folder.appendingPathComponent("tour-\(n + 1)-camera.jpg")) }
            if let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
                let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
                try? picture.jpegData(compressionQuality: 0.8)?.write(to: folder.appendingPathComponent("tour-\(n + 1).jpg"))
            }
        }
        go(.model)
        try? await Task.sleep(for: .seconds(5))
        if Launch.tour {
            step(inside: true)
            try? await Task.sleep(for: .seconds(4))
            tell("inside the room")
            step(inside: false)
            try? await Task.sleep(for: .seconds(4))
            plain = true
            try? await Task.sleep(for: .seconds(3))
            tell("in plain colours")
            plain = false
            try? await Task.sleep(for: .seconds(4))
            tell("the real floor and walls are back")
        }
        tell("done, \(most) MB at most")
    }
}
