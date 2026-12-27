import SwiftUI

/// What is drawn on top of the plan besides the room itself.
struct PlanLayers: Equatable {
    var names = true
    var sizes = true
    var spots = false
    /// The floor as it really looks, under everything.
    var floor = false
}

/// The floor as it looks from straight above, put together from the photos, and where on the plan it lies, in metres.
struct RealFloor: Equatable {
    let image: UIImage
    let place: CGRect

    static func == (a: RealFloor, b: RealFloor) -> Bool { a.image === b.image }
    /// The last two stay, and are there at once when their room is opened again. iOS 26 never lets go of a picture that a
    /// drawing was made with (iOS 27 does), so read anew each time it would take another 10 MB at every opening.
    private static let kept: NSCache<NSString, UIImage> = { let kept = NSCache<NSString, UIImage>(); kept.countLimit = 2; return kept }()
    /// Read from a scan's folder: not for the main thread.
    static func of(_ folder: URL) -> RealFloor? {
        guard let floor = RoomSurfaces(folder, files: true)?.floor, let url = floor.picture as? URL else { return nil }
        let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, key = "\(url.path) \(made?.timeIntervalSince1970 ?? 0)" as NSString
        guard let image = kept.object(forKey: key) ?? FileImage.load(url, maxPixel: 2400).map({ $0.preparingForDisplay() ?? $0 }) else { return nil }
        kept.setObject(image, forKey: key)
        return RealFloor(image: image, place: CGRect(x: CGFloat(floor.at.x), y: CGFloat(floor.at.y), width: CGFloat(floor.size.x), height: CGFloat(floor.size.y)))
    }
}

/// Where the room lands on the screen: metres in, points out, and back.
struct PlanFrame: Equatable {
    var scale: CGFloat          // points for one metre
    var mid: CGPoint            // the middle of the plan, in metres
    var centre: CGPoint         // where that middle is on the screen
    /// The plan stands on its side, its left edge at the top. Lettering stays upright.
    var turned: Bool

    init(bounds: CGRect, size: CGSize, inset: EdgeInsets, zoom: CGFloat, pan: CGSize, turned: Bool = false) {
        let room = CGSize(width: max(1, size.width - inset.leading - inset.trailing), height: max(1, size.height - inset.top - inset.bottom))
        scale = min(room.width / max(turned ? bounds.height : bounds.width, 0.5), room.height / max(turned ? bounds.width : bounds.height, 0.5)) * zoom
        mid = CGPoint(x: bounds.midX, y: bounds.midY)
        centre = CGPoint(x: inset.leading + room.width / 2 + pan.width, y: inset.top + room.height / 2 + pan.height)
        self.turned = turned
    }
    /// A wide room on a tall screen would be small, with empty paper above and below it. It is
    /// shown standing on its side when that makes it a good deal larger.
    static func turns(_ bounds: CGRect, in size: CGSize, _ inset: EdgeInsets) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        return PlanFrame(bounds: bounds, size: size, inset: inset, zoom: 1, pan: .zero, turned: true).scale > PlanFrame(bounds: bounds, size: size, inset: inset, zoom: 1, pan: .zero).scale * 1.12
    }
    func screen(_ p: CGPoint) -> CGPoint {
        let x = (p.x - mid.x) * scale, y = (p.y - mid.y) * scale
        return turned ? CGPoint(x: centre.x - y, y: centre.y + x) : CGPoint(x: centre.x + x, y: centre.y + y)
    }
    func room(_ s: CGPoint) -> CGPoint {
        let x = (s.x - centre.x) / scale, y = (s.y - centre.y) / scale
        return turned ? CGPoint(x: mid.x + y, y: mid.y - x) : CGPoint(x: mid.x + x, y: mid.y + y)
    }
    func screen(_ r: CGRect) -> CGRect {
        let a = screen(r.origin), b = screen(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
    /// A direction in the room, as it is seen.
    func screen(_ v: CGVector) -> CGVector { turned ? CGVector(dx: -v.dy, dy: v.dx) : v }
    /// Metres across and down the plan, as points across and down the screen.
    func screen(_ s: CGSize) -> CGSize { turned ? CGSize(width: s.height * scale, height: s.width * scale) : CGSize(width: s.width * scale, height: s.height * scale) }
    /// The room's metres to the screen's points, for whole paths at once.
    var placing: CGAffineTransform {
        turned ? CGAffineTransform(a: 0, b: scale, c: -scale, d: 0, tx: centre.x + mid.y * scale, ty: centre.y - mid.x * scale)
            : CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: centre.x - mid.x * scale, ty: centre.y - mid.y * scale)
    }

    /// Words that say where something is on the plan ("Top side of the plan", "toward the
    /// bottom-left of the plan"), for a plan that stands on its side.
    static func words(_ text: String, turned: Bool) -> String {
        guard turned, text.hasSuffix("of the plan") else { return text }
        let next = ["top-left": "top-right", "top-right": "bottom-right", "bottom-right": "bottom-left", "bottom-left": "top-left", "top": "right", "right": "bottom", "bottom": "left", "left": "top"]
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard let to = next[word.lowercased()] else { return String(word) }
            return word.first?.isUppercase == true ? to.prefix(1).uppercased() + to.dropFirst() : to
        }.joined(separator: " ")
    }
}

private struct PlanTurnedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The room's plan stands on its side, for whoever speaks of its sides.
    var planTurned: Bool { get { self[PlanTurnedKey.self] } set { self[PlanTurnedKey.self] = newValue } }
}

/// How far in the plan is and where it has been moved to. The screen owns it, so that the way
/// from the plan into 3D can start from exactly what the finger left.
@MainActor @Observable
final class PlanCamera {
    var zoom: CGFloat = CGFloat(Launch.zoom ?? 1) {
        didSet { let level = PlanScene.Place.level(zoom: zoom, was: nameLevel); if level != nameLevel { nameLevel = level } }
    }
    var pan = CGSize.zero
    /// The steps at which rooms' names may change place.
    private(set) var nameLevel = PlanScene.Place.level(zoom: CGFloat(Launch.zoom ?? 1), was: 0)
    /// A finger is on it: what is only for reading it aloud can wait.
    var busy = false
    @ObservationIgnored var bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    @ObservationIgnored var size = CGSize.zero
    @ObservationIgnored var inset = EdgeInsets()
    /// Where it was before it went to show something that was picked.
    @ObservationIgnored private var before: (zoom: CGFloat, pan: CGSize)?

    static let furthest: CGFloat = 16
    static let settle = Animation.spring(response: 0.42, dampingFraction: 0.88)

    var turned: Bool { PlanFrame.turns(bounds, in: size, inset) }
    var frame: PlanFrame { PlanFrame(bounds: bounds, size: size, inset: inset, zoom: zoom, pan: pan, turned: turned) }
    var isWhole: Bool { zoom < 1.01 && abs(pan.width) < 1 && abs(pan.height) < 1 }

    /// Zooms so that what is under `location` stays under it.
    func zoom(to target: CGFloat, around location: CGPoint, from: (zoom: CGFloat, pan: CGSize)) {
        let home = PlanFrame(bounds: bounds, size: size, inset: inset, zoom: 1, pan: .zero).centre
        let k = target / from.zoom, dx = location.x - home.x, dy = location.y - home.y
        pan = held(CGSize(width: dx - (dx - from.pan.width) * k, height: dy - (dy - from.pan.height) * k), zoom: target)
        zoom = target
    }
    /// The plan can be moved until its edge is just inside the view, no further.
    func held(_ p: CGSize, zoom z: CGFloat, slack: CGFloat = 30) -> CGSize {
        let seen = PlanFrame(bounds: bounds, size: size, inset: inset, zoom: z, pan: .zero, turned: turned).screen(bounds.size)
        let lx = max(0, (seen.width - (size.width - inset.leading - inset.trailing)) / 2 + slack)
        let ly = max(0, (seen.height - (size.height - inset.top - inset.bottom)) / 2 + slack)
        return CGSize(width: min(lx, max(-lx, p.width)), height: min(ly, max(-ly, p.height)))
    }
    func whole() { before = nil; withAnimation(Self.settle) { zoom = 1; pan = .zero } }
    /// A finger has moved it since: there is nothing to go back to any more.
    func touched() { before = nil }

    /// Brings something that was picked into the part of the screen that is free, closer if it
    /// is small. `covered` is how much of the bottom its sizes lie over.
    func show(_ box: CGRect, covered: CGFloat) {
        guard size.width > 0 else { return }
        let was = before ?? (zoom, pan), free = CGRect(x: 24, y: inset.top - 20, width: size.width - 48, height: size.height - covered - inset.top + 6)
        let large = max(box.width, box.height) * frame.scale
        var z = zoom
        if large < 84 { z = min(Self.furthest, min(zoom * 84 / max(large, 1), max(zoom, 3.4))) }
        let next = PlanFrame(bounds: bounds, size: size, inset: inset, zoom: z, pan: pan, turned: turned), at = next.screen(CGPoint(x: box.midX, y: box.midY)), seen = next.screen(box.size)
        // Its own dimension lines are lettered outside it, so there is some room round it.
        let half = CGSize(width: min(free.width / 2, seen.width / 2 + 34), height: min(free.height / 2, seen.height / 2 + 34))
        let to = CGPoint(x: min(max(at.x, free.minX + half.width), free.maxX - half.width), y: min(max(at.y, free.minY + half.height), free.maxY - half.height))
        guard z != zoom || abs(to.x - at.x) > 1 || abs(to.y - at.y) > 1 else { return }
        before = was
        withAnimation(Self.settle) { zoom = z; pan = CGSize(width: pan.width + to.x - at.x, height: pan.height + to.y - at.y) }
    }
    /// Nothing is picked any more: back to where it was, unless a finger has moved it since.
    func unshow() {
        guard let back = before else { return }
        before = nil
        withAnimation(Self.settle) { zoom = back.zoom; pan = back.pan }
    }
}

/// What is moving on the plan while a room is being arranged.
struct PlanLive: Equatable {
    struct Gap: Equatable { var a: CGPoint; var b: CGPoint; var metres: String; var feet: String; var wall: Bool }
    var things: [PlanScene.Shape]
    var names: [String: String] = [:]
    var held: String?
    var gaps: [Gap] = []
    var guides: [[CGPoint]] = []
    var trouble: Set<String> = []
}

/// Two points and how far apart they are.
struct PlanRuler: Equatable {
    var a: CGPoint
    var b: CGPoint
    var held: Int?                  // which end a finger is on
    var caught: [Bool] = [false, false]
    var length: CGFloat { PlanScene.distance(a, b) }
    /// The length as it is lettered. Whoever moves an end sets it.
    var metres = ""
    var feet = ""
}

/// The floor plan, drawn from the shared core's layout. Pinch to zoom, drag to move, tap
/// anything to pick it, tap twice to zoom in on that spot. While a room is being arranged a
/// finger on a thing moves the thing instead.
struct PlanView: View {
    let scene: PlanScene
    let camera: PlanCamera
    var selected: String?
    var layers = PlanLayers()
    var real: RealFloor?
    var units = Units.m
    var inset: EdgeInsets
    /// What the plan and the things on it are called for a test: "plan", "plan-sofa-1".
    var name = "plan"
    /// How much of it has been drawn, from 0 to 1: the walls first, then what stands between them.
    var drawn: CGFloat = 1
    var live: PlanLive?
    var ruler: PlanRuler?
    var hands = Hands()

    /// What a finger on the plan does, for whoever shows it.
    struct Hands {
        /// Something was tapped, or bare paper (nil).
        var pick: (String?) -> Void = { _ in }
        var spot: (String) -> Void = { _ in }
        /// Two taps: the first one is taken back.
        var unpick: () -> Void = {}
        /// A finger wants to move something: true when it is taken care of.
        var grab: ((CGPoint, PlanFrame) -> Bool)?
        var move: (CGPoint, CGPoint, PlanFrame) -> Void = { _, _, _ in }
        var drop: () -> Void = {}
        /// Two fingers on what is picked turn it: true when that is taken care of.
        var twist: ((CGPoint, PlanFrame) -> Bool)?
        var turn: (CGFloat) -> Void = { _ in }
        var turned: () -> Void = {}
    }

    /// Photo spots closer together than this many points are shown as one until the plan is zoomed in.
    static let spotGap: CGFloat = 13

    @State private var from: (zoom: CGFloat, pan: CGSize, at: CGPoint)?
    @State private var grabbed = false
    @State private var twisting = false
    @State private var lastTap: (at: CGPoint, when: Date)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type

    /// There is a floor to show: the one in the photos, or the colour that a design gave it.
    private var floored: Bool { layers.floor && (real != nil || scene.floor.contains { $0.own }) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            PlanSurface(scene: scene, selected: selected, layers: layers, units: units, detailed: true, inset: inset, dark: scheme == .dark,
                        turned: PlanFrame.turns(scene.bounds, in: size, inset), live: live, ruler: ruler, lettering: Self.lettering(type),
                        zoom: camera.zoom, panX: camera.pan.width, panY: camera.pan.height, names: CGFloat(camera.nameLevel), drawn: drawn, real: real, realShown: floored ? 1 : 0, busy: true)
                .animation(.easeInOut(duration: 0.3), value: camera.nameLevel)
                .animation(.easeInOut(duration: 0.45), value: floored)
                .overlay { TouchPad(hands: touches(in: size)) }
                // The drawing is one picture; this lays an unseen element over each thing in it,
                // so the plan can be read aloud and each thing picked without seeing it.
                .overlay {
                    if !camera.busy {
                        PlanParts(parts: live.map { scene.parts(with: $0.things, names: $0.names) } ?? scene.parts, frame: frame(size), size: size, name: name, selected: selected) { hands.pick($0) }
                            .allowsHitTesting(false)
                        if layers.spots, live == nil {
                            PlanParts(parts: scene.spots(apart: Self.spotGap, scale: frame(size).scale).map(\.part), frame: frame(size), size: size, name: name, selected: nil) { hands.spot($0) }
                                .allowsHitTesting(false)
                        }
                    }
                }
                .onChange(of: size, initial: true) { settle(size) }
                .onChange(of: scene.bounds) { settle(size) }
                .onChange(of: inset) { settle(size) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floor plan")
        .accessibilityIdentifier(name)
    }

    static func lettering(_ type: DynamicTypeSize) -> CGFloat {
        switch type {
        case .xSmall, .small, .medium, .large: return 1
        case .xLarge: return 1.08
        case .xxLarge: return 1.16
        default: return 1.28
        }
    }

    private func settle(_ size: CGSize) { camera.bounds = scene.bounds; camera.size = size; camera.inset = inset }
    private func frame(_ size: CGSize) -> PlanFrame { PlanFrame(bounds: scene.bounds, size: size, inset: inset, zoom: camera.zoom, pan: camera.pan, turned: PlanFrame.turns(scene.bounds, in: size, inset)) }

    private func touches(in size: CGSize) -> TouchPad.Hands {
        TouchPad.Hands(
            tap: { at in
                // The second of two taps, close by and soon after: closer, or back out.
                if let last = lastTap, Date().timeIntervalSince(last.when) < 0.32, hypot(last.at.x - at.x, last.at.y - at.y) < 28, live == nil {
                    lastTap = nil
                    hands.unpick()
                    if camera.zoom < 2.4 { camera.touched(); withAnimation(PlanCamera.settle) { camera.zoom(to: 2.8, around: at, from: (camera.zoom, camera.pan)) } } else { camera.whole() }
                    return
                }
                lastTap = (at, Date())
                let frame = frame(size), spots = layers.spots && live == nil ? scene.spots(apart: Self.spotGap, scale: frame.scale) : []
                let hit = scene.hit(frame.room(at), reach: 16 / frame.scale, spots: spots, things: live?.things)
                if let hit, hit.hasPrefix("photo-") { hands.spot(hit) } else { hands.pick(hit) }
            },
            pan: { phase, start, moved, speed in
                let frame = frame(size)
                switch phase {
                case .began:
                    camera.busy = true
                    grabbed = hands.grab?(start, frame) ?? false
                    if grabbed { hands.move(start, CGPoint(x: start.x + moved.width, y: start.y + moved.height), frame) } else { from = (camera.zoom, camera.pan, start) }
                case .changed:
                    if grabbed { hands.move(start, CGPoint(x: start.x + moved.width, y: start.y + moved.height), frame); return }
                    guard let from else { return }
                    camera.touched()
                    camera.pan = camera.held(CGSize(width: from.pan.width + moved.width, height: from.pan.height + moved.height), zoom: camera.zoom)
                case .ended:
                    camera.busy = false
                    if grabbed { grabbed = false; hands.drop(); return }
                    guard from != nil else { return }
                    self.from = nil
                    if camera.zoom < 1.01 { withAnimation(PlanCamera.settle) { camera.pan = .zero }; return }
                    // It glides on a little, and slows down by itself.
                    let glide = CGSize(width: camera.pan.width + speed.width * 0.16, height: camera.pan.height + speed.height * 0.16)
                    withAnimation(still ? nil : .easeOut(duration: 0.42)) { camera.pan = camera.held(glide, zoom: camera.zoom) }
                }
            },
            pinch: { phase, middle, scale in
                switch phase {
                case .began:
                    camera.busy = true
                    twisting = hands.twist?(middle, frame(size)) ?? false
                    if !twisting { from = (camera.zoom, camera.pan, middle) }
                case .changed:
                    guard !twisting, let from else { return }
                    camera.touched()
                    let start = (zoom: from.zoom, pan: CGSize(width: from.pan.width + middle.x - from.at.x, height: from.pan.height + middle.y - from.at.y))
                    camera.zoom(to: min(PlanCamera.furthest, max(0.8, from.zoom * scale)), around: middle, from: start)
                case .ended:
                    camera.busy = false
                    if twisting { twisting = false; hands.turned(); return }
                    from = nil
                    if camera.zoom < 1 { camera.whole() }
                }
            },
            turn: { angle in if twisting { hands.turn(angle) } }
        )
    }
}

/// Every finger on a picture, in one place: a tap, one finger moving, two fingers.
struct TouchPad: UIViewRepresentable {
    enum Phase { case began, changed, ended }
    struct Hands {
        var tap: (CGPoint) -> Void
        /// Where it started, how far it has come, and how fast it is going.
        var pan: (Phase, CGPoint, CGSize, CGSize) -> Void
        /// The point between the fingers, and how far apart they are against the start.
        var pinch: (Phase, CGPoint, CGFloat) -> Void
        /// Two fingers turned, in radians since they came down.
        var turn: (CGFloat) -> Void
    }
    let hands: Hands

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        let c = context.coordinator
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped)), pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.panned))
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinched)), turn = UIRotationGestureRecognizer(target: c, action: #selector(Coordinator.turned))
        pan.maximumNumberOfTouches = 1
        for gesture in [tap, pan, pinch, turn] { gesture.delegate = c; view.addGestureRecognizer(gesture) }
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.hands = hands }
    func makeCoordinator() -> Coordinator { Coordinator(hands) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var hands: Hands
        private var start = CGPoint.zero
        private var panning = false
        private var pinching = false
        private var middle = CGPoint.zero
        init(_ hands: Hands) { self.hands = hands }

        @objc func tapped(_ g: UITapGestureRecognizer) { hands.tap(g.location(in: g.view)) }
        @objc func panned(_ g: UIPanGestureRecognizer) {
            let moved = g.translation(in: g.view), at = g.location(in: g.view), v = g.velocity(in: g.view)
            switch g.state {
            case .began:
                // Where the finger came down, not where it was when it had moved far enough to count.
                start = CGPoint(x: at.x - moved.x, y: at.y - moved.y)
                panning = true
                hands.pan(.began, start, CGSize(width: moved.x, height: moved.y), .zero)
            case .changed: if panning { hands.pan(.changed, start, CGSize(width: moved.x, height: moved.y), .zero) }
            case .ended, .cancelled, .failed:
                guard panning else { return }
                panning = false
                hands.pan(.ended, start, CGSize(width: moved.x, height: moved.y), g.state == .ended ? CGSize(width: v.x, height: v.y) : .zero)
            default: break
            }
        }
        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began: pinching = true; middle = g.location(in: g.view); hands.pinch(.began, middle, 1)
            case .changed:
                // With one finger left the middle would jump to it.
                if g.numberOfTouches >= 2 { middle = g.location(in: g.view) }
                if pinching { hands.pinch(.changed, middle, g.scale) }
            case .ended, .cancelled, .failed: if pinching { pinching = false; hands.pinch(.ended, middle, g.scale) }
            default: break
            }
        }
        @objc func turned(_ g: UIRotationGestureRecognizer) { if g.state == .began || g.state == .changed { hands.turn(g.rotation) } }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Two fingers do their things together; one finger is either moving or tapping.
            (g is UIPinchGestureRecognizer && other is UIRotationGestureRecognizer) || (g is UIRotationGestureRecognizer && other is UIPinchGestureRecognizer)
        }
    }
}

/// One unseen element for each thing on the plan, where the thing is drawn.
private struct PlanParts: View {
    let parts: [PlanScene.Part]
    let frame: PlanFrame
    let size: CGSize
    let name: String
    let selected: String?
    let pick: (String) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(parts) { part in
                // Only the part of it that is on the screen, and never too small to be found.
                let seen = frame.screen(part.box).intersection(CGRect(origin: .zero, size: size))
                if !seen.isNull, seen.width > 3 || seen.height > 3 {
                    Color.clear
                        .frame(width: max(28, seen.width), height: max(28, seen.height))
                        .position(x: seen.midX, y: seen.midY)
                        .accessibilityElement()
                        .accessibilityLabel(part.name)
                        .accessibilityAddTraits(selected == part.id ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { pick(part.id) }
                        .accessibilityIdentifier(name + "-" + part.id)
                }
            }
        }
    }
}

/// The plan as a small picture, for a card.
struct PlanThumb: View {
    let scene: PlanScene
    var margin: CGFloat = 16
    var drawn: CGFloat = 1
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        PlanSurface(scene: scene, selected: nil, layers: PlanLayers(names: false, sizes: false, spots: false), units: .m, detailed: false,
                    inset: EdgeInsets(top: margin, leading: margin, bottom: margin, trailing: margin), dark: scheme == .dark, zoom: 1, panX: 0, panY: 0, drawn: drawn, realShown: 1)
            .accessibilityHidden(true)
    }
}

/// The drawing itself. Zoom and position can be animated: the picture is drawn again for each step.
struct PlanSurface: View, Animatable {
    let scene: PlanScene
    let selected: String?
    let layers: PlanLayers
    let units: Units
    let detailed: Bool
    let inset: EdgeInsets
    let dark: Bool
    var turned = false
    var live: PlanLive?
    var ruler: PlanRuler?
    var lettering: CGFloat = 1
    var zoom: CGFloat
    var panX: CGFloat
    var panY: CGFloat
    /// Which of their places the rooms' names are in: see `PlanScene.Place.spots(level:)`.
    var names: CGFloat = 0
    /// How much of the plan has been drawn, from 0 to 1.
    var drawn: CGFloat = 1
    /// The real floor, and how much of it shows.
    var real: RealFloor?
    var realShown: CGFloat = 0
    /// There are buttons over its upper and lower end: names that come under those, or run out of the picture, fade.
    var busy = false
    /// For paper: nothing lies on anything, and doors and windows carry the marks that the list of sizes calls them by.
    var print = false

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(AnimatablePair(zoom, names), AnimatablePair(AnimatablePair(drawn, realShown), AnimatablePair(panX, panY))) }
        set {
            zoom = newValue.first.first; names = newValue.first.second
            drawn = newValue.second.first.first; realShown = newValue.second.first.second
            panX = newValue.second.second.first; panY = newValue.second.second.second
        }
    }

    var body: some View {
        Canvas { context, size in
            let frame = PlanFrame(bounds: scene.bounds, size: size, inset: inset, zoom: zoom, pan: CGSize(width: panX, height: panY), turned: turned)
            PlanPainter(scene: scene, frame: frame, selected: selected, layers: layers, units: units, detailed: detailed, ink: PlanInk(dark: dark, print: print),
                        live: live, ruler: ruler, lettering: lettering, names: names, drawn: drawn, real: real, realShown: realShown,
                        free: busy ? CGRect(x: 4, y: inset.top - 14, width: size.width - 8, height: size.height - inset.top - inset.bottom + 24) : nil).draw(&context)
        }
    }
}

/// The plan's own colours, for a light and a dark screen: white floors, ink for what is built,
/// and quiet tints for what can be moved.
struct PlanInk {
    let dark: Bool
    var print = false
    var paper: Color { print ? .white : Color(hex: dark ? 0x0E1113 : 0xF6F5F1) }
    var floorHex: UInt32 { dark ? 0x1C2226 : 0xFFFFFF }
    var floor: Color { Color(hex: floorHex) }
    var wall: Color { Color(hex: dark ? 0xDDE2E6 : 0x20262B) }
    var line: Color { Color(hex: dark ? 0x9AA5AD : 0x59636B) }
    var faint: Color { Color(hex: dark ? 0x66717A : 0x9AA3AA) }
    var label: Color { Color(hex: dark ? 0xECEEEF : 0x14181B) }
    var sub: Color { Color(hex: dark ? 0xA3ADB5 : 0x5A646C) }
    var glass: Color { Color(hex: dark ? 0x7DB7EA : 0x4B93CC) }
    var accent: Color { Color(hex: dark ? 0x2DD4BF : 0x0F766E) }
    var good: Color { Color(hex: dark ? 0x4ADE80 : 0x15803D) }
    var warn: Color { Color(hex: dark ? 0xFBBF24 : 0xB45309) }

    /// The shades one thing is drawn in.
    struct Tones { var base: Color; var light: Color; var deep: Color; var dark: Color }
    func tones(_ shape: PlanScene.Shape, picked: Bool) -> Tones {
        var hex = Self.usual(shape.kind ?? "")
        if shape.own, let fill = shape.fill { hex = fill }
        // On a dark screen the same tints are seen as if by lamplight.
        let t = shape.own ? (dark ? 0.62 : 0.55) : dark ? 0.2 : 0.85
        var base = mix(floorHex, hex, t), light = mix(floorHex, hex, t * 0.36), deep = mix(floorHex, hex, dark ? t * 1.5 : 1), black = mix(floorHex, dark ? 0x05070A : 0x3A4046, dark ? 0.8 : 1)
        if picked {
            let tint: UInt32 = dark ? 0x2DD4BF : 0x0F766E, k = dark ? 0.3 : 0.2
            base = mix(base, tint, k); light = mix(light, tint, k * 0.6); deep = mix(deep, tint, k * 1.4); black = mix(black, tint, 0.35)
        }
        return Tones(base: Color(hex: base), light: Color(hex: light), deep: Color(hex: deep), dark: Color(hex: black))
    }
    private func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        [16, 8, 0].reduce(UInt32(0)) { sum, shift in
            let x = Double((a >> shift) & 255), y = Double((b >> shift) & 255)
            return sum | UInt32((x + (y - x) * min(1, t)).rounded()) << shift
        }
    }
    /// Textiles cool, wood warm, plants green, metal and porcelain grey.
    private static func usual(_ kind: String) -> UInt32 {
        func has(_ words: String...) -> Bool { words.contains { kind.contains($0) } }
        if has("sofa", "armchair", "couch", "bed", "crib") { return 0xCFDCDA }
        if has("chair", "stool", "bench") { return 0xDDE3DC }
        if has("plant", "tree") { return 0xBFD8BB }
        if has("rug", "curtain") { return 0xE2D9C8 }
        if has("lamp") { return 0xF3E3B8 }
        if has("fridge", "stove", "oven", "washer", "sink", "toilet", "bathtub") { return 0xD5DCE1 }
        if has("table", "desk") { return 0xE6D3B8 }
        if has("storage", "case", "shel", "cabinet", "dresser", "wardrobe", "nightstand", "sideboard", "fireplace") { return 0xEADFCD }
        return 0xE3E2DC
    }

    func sure(_ word: String) -> Color {
        switch word {
        case "tape": return accent
        case "lidar", "agrees": return good
        case "differs": return warn
        default: return sub
        }
    }
}

struct PlanPainter {
    let scene: PlanScene
    let frame: PlanFrame
    let selected: String?
    let layers: PlanLayers
    let units: Units
    let detailed: Bool
    let ink: PlanInk
    var live: PlanLive?
    var ruler: PlanRuler?
    var lettering: CGFloat = 1
    var names: CGFloat = 0
    var drawn: CGFloat = 1
    var real: RealFloor?
    var realShown: CGFloat = 0
    /// Where a name can be read whole.
    var free: CGRect?

    /// How much of a name shows: all of it where it can be read, and less the farther it runs out of there.
    private func shows(_ name: CGRect) -> Double {
        guard let free else { return 1 }
        return Double(min(1, max(0, 1 + min(name.minX - free.minX, free.maxX - name.maxX, name.minY - free.minY, free.maxY - name.maxY) / 22)))
    }

    private var things: [PlanScene.Shape] { live?.things ?? scene.things }
    /// How far a part of the drawing has got when the whole has got to `drawn`: each part has its own stretch of the time.
    private func part(_ from: CGFloat, _ to: CGFloat) -> CGFloat { drawn >= 1 ? 1 : min(1, max(0, (drawn - from) / (to - from))) }

    func draw(_ context: inout GraphicsContext) {
        guard drawn > 0 else { return }
        let floors = part(0.3, 0.62)
        if floors > 0 { floor(&context, strength: Double(floors)) }
        let all = things, wide = wallWidth
        for (index, shape) in all.enumerated() where shape.id != live?.held {
            // While it draws itself, the things arrive one after the other.
            let share = CGFloat(index) / CGFloat(max(1, all.count)) * 0.28, k = part(0.52 + share, 0.72 + share)
            if k > 0 { thing(shape, &context, strength: k) }
        }
        // All walls are one shape, so no seam shows where two of them meet.
        let built = part(0, 0.5)
        var walls = Path()
        for (index, wall) in scene.walls.enumerated() {
            let share = CGFloat(index) / CGFloat(max(1, scene.walls.count)) * 0.6, k = built >= 1 ? 1 : min(1, max(0, (built - share) / 0.4))
            if k > 0 { walls.addPath(band(wall, share: k)) }
        }
        fill(walls, &context, color: ink.wall, width: wide)
        let cut = part(0.45, 0.65)
        if cut > 0 {
            for gap in scene.gaps { opening(gap, &context, wall: wide) }
            context.drawLayer { layer in
                layer.opacity = Double(cut)
                for swing in scene.swings where detailed { layer.stroke(path(swing.points, closed: false), with: .color(ink.faint), style: StrokeStyle(lineWidth: 0.7)) }
                for door in scene.doors { layer.stroke(path(door.points, closed: false), with: .color(ink.wall), style: StrokeStyle(lineWidth: detailed ? 1.4 : 0.9, lineCap: .round)) }
            }
        }
        guard detailed, drawn > 0.9 else { return }
        if let selected { highlight(selected, &context, wall: wide) }
        if let live { arranged(live, &context, wall: wide); return }
        if let ruler { measure(ruler, &context); return }
        // Lettering never runs into other lettering. The sizes of what is picked come first,
        // then the rooms' names, then the things' names, the biggest thing first; one that
        // would touch another is left out until the plan is zoomed in far enough.
        let sizes = scene.dims.filter { $0.of != nil && $0.of == selected }.compactMap { figure($0, context, gap: 13, strong: true)?.frame }
        let titles = scene.places.flatMap { heading($0, context, clearOf: sizes) }
        if layers.names {
            var taken = sizes + titles.map(\.frame)
            let shapes = Dictionary(things.compactMap { shape in shape.id.map { ($0, shape) } }, uniquingKeysWith: { first, _ in first })
            for name in scene.names where !name.hidden { label(name, on: shapes[name.id], &context, &taken) }
        }
        for title in titles { self.title(title, &context) }
        if ink.print { for gap in scene.gaps { mark(gap, &context, wall: wide, clearOf: titles.map { $0.frame.insetBy(dx: 5, dy: 3) }) } }
        // The plan's own two sizes step back while something is picked, so its sizes can be read without them.
        if layers.sizes, selected == nil { for dim in scene.dims where dim.of == nil { dimension(dim, &context, gap: wide + (ink.print ? 18 : 11)) } }
        if let selected { for dim in scene.dims where dim.of == selected { dimension(dim, &context, gap: 13, strong: true) } }
        if layers.spots { for spot in scene.spots(apart: PlanView.spotGap, scale: frame.scale) { self.spot(spot, &context) } }
    }

    /// Walls are drawn at their true thickness, but never thinner than can be seen.
    private var wallWidth: CGFloat { max(scene.thick * frame.scale, detailed ? 2.6 : 1.7) }
    /// A wall from its first end on, as far as it has been drawn: its face first, then its back.
    private func band(_ wall: PlanScene.Shape, share: CGFloat = 1) -> Path {
        guard wall.points.count == 4 else { return Path() }
        var p = wall.points.map(frame.screen)
        if share < 1 {
            p[1] = CGPoint(x: p[0].x + (p[1].x - p[0].x) * share, y: p[0].y + (p[1].y - p[0].y) * share)
            p[2] = CGPoint(x: p[3].x + (p[2].x - p[3].x) * share, y: p[3].y + (p[2].y - p[3].y) * share)
        }
        return Path { $0.addLines(p); $0.closeSubpath() }
    }
    private func fill(_ walls: Path, _ context: inout GraphicsContext, color: Color, width: CGFloat) {
        context.fill(walls, with: .color(color))
        context.stroke(walls, with: .color(color), style: StrokeStyle(lineWidth: max(0.6, width - scene.thick * frame.scale), lineJoin: .miter))
    }

    private func path(_ points: [CGPoint], closed: Bool) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: frame.screen(first))
        for point in points.dropFirst() { path.addLine(to: frame.screen(point)) }
        if closed { path.closeSubpath() }
        return path
    }
    /// The middle line of a long thin box (the gap of a door), end to end.
    private func middle(_ shape: PlanScene.Shape) -> (CGPoint, CGPoint)? {
        guard shape.points.count == 4 else { return nil }
        let p = shape.points.map(frame.screen)
        return (CGPoint(x: (p[0].x + p[3].x) / 2, y: (p[0].y + p[3].y) / 2), CGPoint(x: (p[1].x + p[2].x) / 2, y: (p[1].y + p[2].y) / 2))
    }
    private func line(_ shape: PlanScene.Shape, _ context: inout GraphicsContext, color: Color, width: CGFloat, cap: CGLineCap, dash: [CGFloat] = []) {
        guard let (a, b) = middle(shape) else { return }
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: cap, dash: dash))
    }

    private func floor(_ context: inout GraphicsContext, strength: Double) {
        var outline = Path()
        for shape in scene.floor { outline.addPath(path(shape.points, closed: true)) }
        context.drawLayer { layer in
            layer.opacity = strength
            // The plan lies on the page like a sheet of card.
            if detailed, !ink.print { layer.addFilter(.shadow(color: .black.opacity(ink.dark ? 0.5 : 0.1), radius: 16, x: 0, y: 7)) }
            layer.fill(outline, with: .color(ink.floor))
        }
        guard realShown > 0 else { return }
        // A design that wants another floor shows that one, and not the one in the photos.
        if let new = scene.floor.first(where: { $0.own }) {
            guard let hex = new.fill else { return }
            context.drawLayer { layer in
                layer.opacity = strength * Double(realShown)
                layer.fill(outline, with: .color(Color(hex: hex)))
                if ink.dark { layer.fill(outline, with: .color(.black.opacity(0.3))) }
            }
            return
        }
        guard let real else { return }
        context.drawLayer { layer in
            layer.opacity = strength * Double(realShown)
            layer.clip(to: outline)
            layer.concatenate(frame.placing)
            layer.draw(Image(uiImage: real.image), in: real.place)
            // In the evening it is seen by lamplight, like the rest.
            if ink.dark { layer.fill(Path(real.place), with: .color(.black.opacity(0.3))) }
        }
    }

    // MARK: Things

    /// A thing as a draughtsman draws it. When it is small on the screen its fine lines are left out.
    private func thing(_ shape: PlanScene.Shape, _ context: inout GraphicsContext, strength: CGFloat = 1, picked: Bool = false, lifted: Bool = false) {
        let tones = ink.tones(shape, picked: picked), line = picked ? ink.accent : ink.line
        var size = CGSize.zero
        if shape.points.count == 4 { size = CGSize(width: PlanScene.distance(shape.points[0], shape.points[1]) * frame.scale, height: PlanScene.distance(shape.points[1], shape.points[2]) * frame.scale) }
        let small = min(size.width, size.height), fine = detailed ? max(size.width, size.height) > 22 && small > 7 : max(size.width, size.height) > 30
        var move = shape.placing.concatenating(frame.placing)
        if strength < 1 {
            // Growing into its place from a little smaller.
            let k = 0.86 + 0.14 * strength, at = frame.screen(shape.at)
            move = move.concatenating(CGAffineTransform(translationX: -at.x, y: -at.y)).concatenating(CGAffineTransform(scaleX: k, y: k)).concatenating(CGAffineTransform(translationX: at.x, y: at.y))
        }
        let strokes = shape.look.isEmpty ? [PlanStroke(s: .area, p: shape.points.flatMap { [Double($0.x), Double($0.y)] }, f: .base)] : shape.look
        let placed = shape.look.isEmpty ? frame.placing : move
        let paint = { (layer: inout GraphicsContext) in
            for (index, stroke) in strokes.enumerated() {
                if stroke.thin == true, !fine, index > 0 { continue }
                let path = stroke.path.applying(placed)
                if let tone = stroke.f {
                    let color = switch tone { case .base: tones.base; case .light: tones.light; case .deep: tones.deep; case .dark: tones.dark }
                    layer.fill(path, with: .color(color))
                }
                let weight: CGFloat = stroke.thin == true ? (detailed ? 0.5 : 0.35) : (detailed ? 0.9 : 0.55)
                layer.stroke(path, with: .color(line.opacity(stroke.thin == true ? 0.62 : 1)),
                             style: StrokeStyle(lineWidth: picked && stroke.thin != true ? weight + 0.7 : weight, lineCap: .round, lineJoin: .round, dash: stroke.dash == true && detailed ? [3.5, 2.5] : []))
            }
        }
        if lifted {
            // It is off the floor, in the hand.
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(ink.dark ? 0.6 : 0.26), radius: 11, x: 0, y: 8))
                layer.drawLayer { paint(&$0) }
            }
        } else if strength < 1 {
            context.drawLayer { layer in layer.opacity = Double(strength); paint(&layer) }
        } else { paint(&context) }
        guard detailed, strength >= 1 else { return }
        if shape.added, !picked, live == nil {
            context.stroke(outline(shape, grow: 3), with: .color(ink.accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round, dash: [4, 3]))
        } else if shape.unsure, live == nil {
            context.stroke(outline(shape, grow: 2.5), with: .color(ink.warn.opacity(0.6)), style: StrokeStyle(lineWidth: 0.8, lineJoin: .round, dash: [2, 2.5]))
        }
    }
    /// The thing's measured box, a few points larger.
    private func outline(_ shape: PlanScene.Shape, grow: CGFloat) -> Path {
        guard shape.points.count == 4 else { return path(shape.points, closed: true) }
        let w = PlanScene.distance(shape.points[0], shape.points[1]) * frame.scale + grow * 2, d = PlanScene.distance(shape.points[1], shape.points[2]) * frame.scale + grow * 2
        let at = frame.screen(CGPoint(x: (shape.points[0].x + shape.points[2].x) / 2, y: (shape.points[0].y + shape.points[2].y) / 2))
        let along = frame.screen(CGVector(dx: shape.points[1].x - shape.points[0].x, dy: shape.points[1].y - shape.points[0].y)), angle = atan2(along.dy, along.dx)
        return Path(roundedRect: CGRect(x: -w / 2, y: -d / 2, width: w, height: d), cornerRadius: min(5, min(w, d) / 3), style: .continuous)
            .applying(CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: at.x, y: at.y)))
    }

    /// A door, a window or an open doorway: the wall is cut, then the symbol goes in the cut.
    private func opening(_ gap: PlanScene.Shape, _ context: inout GraphicsContext, wall: CGFloat) {
        line(gap, &context, color: ink.floor, width: wall + 1.5, cap: .butt)
        if gap.kind == "window" {
            line(gap, &context, color: ink.wall, width: wall, cap: .butt)
            line(gap, &context, color: ink.floor, width: max(0.8, wall - 1.6), cap: .butt)
            line(gap, &context, color: ink.glass, width: detailed ? 1.3 : 1, cap: .butt)
        } else if gap.kind == "opening", detailed {
            line(gap, &context, color: ink.faint, width: 0.8, cap: .butt, dash: [3, 3])
        }
    }

    /// W1, D2: what the list of sizes calls a window or a door, outside the wall beside it, or inside where a room's name is in its way.
    private func mark(_ gap: PlanScene.Shape, _ context: inout GraphicsContext, wall: CGFloat, clearOf titles: [CGRect]) {
        guard let name = gap.id.flatMap(PlanScene.mark), gap.points.count == 4, gap.face.count == 2 else { return }
        let c = CGPoint(x: (gap.points[0].x + gap.points[2].x) / 2, y: (gap.points[0].y + gap.points[2].y) / 2)
        let out = frame.screen(CGVector(dx: c.x - (gap.face[0].x + gap.face[1].x) / 2, dy: c.y - (gap.face[0].y + gap.face[1].y) / 2)), long = max(0.001, hypot(out.dx, out.dy)), at = frame.screen(c), far = wall / 2 + 6.5
        let places = [far, -far].map { CGPoint(x: at.x + out.dx / long * $0, y: at.y + out.dy / long * $0) }
        let free = places.first { p in !titles.contains { $0.intersects(CGRect(x: p.x - 7, y: p.y - 4, width: 14, height: 8)) } }
        context.draw(Text(name).font(.system(size: 6.5, weight: .semibold)).foregroundStyle(ink.sub), at: free ?? places[0], anchor: .center)
    }

    private func highlight(_ id: String, _ context: inout GraphicsContext, wall: CGFloat) {
        if let shape = things.first(where: { $0.id == id }) {
            guard id != live?.held else { return }
            thing(shape, &context, picked: true)
        } else if let shape = scene.walls.first(where: { $0.id == id }) {
            fill(band(shape), &context, color: ink.accent, width: wall + 1)
        } else if let shape = scene.gaps.first(where: { $0.id == id }) {
            line(shape, &context, color: ink.accent, width: wall + 2.5, cap: .round)
        } else if let place = scene.places.first(where: { $0.id == id }) {
            let box = Path(roundedRect: frame.screen(place.box), cornerRadius: 3)
            context.fill(box, with: .color(ink.accent.opacity(0.07)))
            context.stroke(box, with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
        }
    }

    // MARK: Arranging

    /// What is moving: the lines it has lined up with, the thing itself in the hand, and how far it is from what is round it.
    private func arranged(_ live: PlanLive, _ context: inout GraphicsContext, wall: CGFloat) {
        for id in live.trouble { if let shape = things.first(where: { $0.id == id }), id != live.held { context.stroke(outline(shape, grow: 3), with: .color(ink.warn), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)) } }
        for guide in live.guides { context.stroke(path(guide, closed: false), with: .color(ink.accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
        if let held = live.held, let shape = things.first(where: { $0.id == held }) {
            thing(shape, &context, picked: true, lifted: true)
            if live.trouble.contains(held) { context.stroke(outline(shape, grow: 4), with: .color(ink.warn), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)) }
        } else if let selected, let shape = things.first(where: { $0.id == selected }) {
            context.stroke(outline(shape, grow: 4), with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
        var taken: [CGRect] = []
        for gap in live.gaps { distance(gap, &context, &taken) }
        guard layers.names else { return }
        let all = things
        for (index, shape) in all.enumerated().sorted(by: { area($0.element) > area($1.element) }) {
            guard let id = shape.id, let text = live.names[id], shape.points.count == 4 else { continue }
            // What stands on it would lie over its name.
            if all[(index + 1)...].contains(where: { PlanScene.near(shape.at, $0.points, 0.1) }) { continue }
            let xs = shape.points.map(\.x), zs = shape.points.map(\.y), square = abs(sin(2 * shape.yaw * .pi / 180)) < 0.2
            let box = CGSize(width: (xs.max()! - xs.min()!) * (square ? 1 : 0.6), height: (zs.max()! - zs.min()!) * (square ? 1 : 0.6))
            label(PlanScene.Name(id: id, at: shape.at, text: text, room: box), on: shape, &context, &taken)
        }
    }
    private func area(_ shape: PlanScene.Shape) -> CGFloat { shape.points.count == 4 ? PlanScene.distance(shape.points[0], shape.points[1]) * PlanScene.distance(shape.points[1], shape.points[2]) : 0 }

    /// How far it is from here to there: a line with a stop at each end, and the figure on it.
    private func distance(_ gap: PlanLive.Gap, _ context: inout GraphicsContext, _ taken: inout [CGRect]) {
        let a = frame.screen(gap.a), b = frame.screen(gap.b), length = PlanScene.distance(a, b)
        guard length > 2 else { return }
        let along = CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
        var lines = Path()
        lines.move(to: a); lines.addLine(to: b)
        for end in [a, b] { lines.move(to: CGPoint(x: end.x - along.dy * 4, y: end.y + along.dx * 4)); lines.addLine(to: CGPoint(x: end.x + along.dy * 4, y: end.y - along.dx * 4)) }
        context.stroke(lines, with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        let (text, size) = words(units == .m ? gap.metres : gap.feet, size: 11, weight: .semibold, color: ink.dark ? Color(hex: 0x04211E) : .white, context)
        let box = CGSize(width: size.width + 12, height: size.height + 5), middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        // On a short gap the figure goes beside it.
        let long = abs(along.dx) > 0.5 ? box.width : box.height
        let at = length > long + 8 ? middle : CGPoint(x: middle.x + (abs(along.dx) > 0.5 ? 0 : box.width / 2 + 8), y: middle.y - (abs(along.dx) > 0.5 ? box.height / 2 + 7 : 0))
        let pill = CGRect(x: at.x - box.width / 2, y: at.y - box.height / 2, width: box.width, height: box.height)
        taken.append(pill)
        context.fill(Path(roundedRect: pill, cornerRadius: box.height / 2, style: .continuous), with: .color(ink.accent))
        context.draw(text, at: at, anchor: .center)
    }

    /// The ruler: a line between its two ends, a ring round each, and the length.
    private func measure(_ ruler: PlanRuler, _ context: inout GraphicsContext) {
        let a = frame.screen(ruler.a), b = frame.screen(ruler.b)
        var line = Path()
        line.move(to: a); line.addLine(to: b)
        context.stroke(line, with: .color(ink.paper.opacity(0.9)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        context.stroke(line, with: .color(ink.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        for (index, end) in [a, b].enumerated() {
            let held = ruler.held == index, r: CGFloat = held ? 15 : 10
            context.fill(Path(ellipseIn: CGRect(x: end.x - r, y: end.y - r, width: r * 2, height: r * 2)), with: .color(ink.accent.opacity(ruler.caught[index] ? 0.3 : 0.16)))
            context.stroke(Path(ellipseIn: CGRect(x: end.x - r, y: end.y - r, width: r * 2, height: r * 2)), with: .color(ink.accent), lineWidth: ruler.caught[index] ? 2 : 1.2)
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(ink.accent))
        }
        // The figure stands beside the middle of the line, on its upper side, where no finger is.
        let (text, size) = words(units == .m ? ruler.metres : ruler.feet, size: 14, weight: .semibold, color: ink.dark ? Color(hex: 0x04211E) : .white, context)
        let box = CGSize(width: size.width + 20, height: size.height + 10), length = max(1, PlanScene.distance(a, b))
        var out = CGVector(dx: (b.y - a.y) / length, dy: -(b.x - a.x) / length)
        if out.dy > 0.01 || abs(out.dy) <= 0.01 && out.dx < 0 { out = CGVector(dx: -out.dx, dy: -out.dy) }
        let far = abs(out.dx) * box.width / 2 + abs(out.dy) * box.height / 2 + 9, at = CGPoint(x: (a.x + b.x) / 2 + out.dx * far, y: (a.y + b.y) / 2 + out.dy * far)
        context.fill(Path(roundedRect: CGRect(x: at.x - box.width / 2, y: at.y - box.height / 2, width: box.width, height: box.height), cornerRadius: box.height / 2, style: .continuous), with: .color(ink.accent))
        context.draw(text, at: at, anchor: .center)
    }

    // MARK: Lettering

    private func words(_ string: String, size: CGFloat, weight: Font.Weight, color: Color, _ context: GraphicsContext) -> (GraphicsContext.ResolvedText, CGSize) {
        let text = context.resolve(Text(string).font(.system(size: size * lettering, weight: weight).monospacedDigit()).foregroundStyle(color))
        return (text, text.measure(in: CGSize(width: 600, height: 80)))
    }

    /// A thing's name, when the thing is big enough on the screen to hold it. On a thing
    /// that is taller than it is wide, the name may run up it instead of across.
    private func label(_ name: PlanScene.Name, on shape: PlanScene.Shape?, _ context: inout GraphicsContext, _ taken: inout [CGRect]) {
        let (text, size) = words(name.text, size: 9.5, weight: .medium, color: ink.label.opacity(0.85), context)
        let room = frame.screen(name.room), wide = room.width, tall = room.height, at = frame.screen(name.at)
        let across = size.width + 6 <= wide && size.height + 2 <= tall
        guard across || (size.width + 6 <= tall && size.height + 2 <= wide) else { return }
        let box = across ? size : CGSize(width: size.height, height: size.width)
        let spot = CGRect(x: at.x - box.width / 2, y: at.y - box.height / 2, width: box.width, height: box.height)
        let shown = shows(spot)
        guard shown > 0, !taken.contains(where: { $0.intersects(spot.insetBy(dx: -3, dy: -1)) }) else { return }
        taken.append(spot)
        var here = context
        here.opacity *= shown
        here.translateBy(x: at.x, y: at.y)
        if !across { here.rotate(by: .degrees(-90)) }
        if let shape, !shape.look.isEmpty {
            // The thing's own colour round the letters, so its fine lines stop short of them.
            let (edge, _) = words(name.text, size: 9.5, weight: .medium, color: tone(of: shape, at: name.at), context)
            for step in 0..<8 { let a = CGFloat(step) * .pi / 4; here.draw(edge, at: CGPoint(x: cos(a) * 1.7, y: sin(a) * 1.7), anchor: .center) }
        }
        here.draw(text, at: .zero, anchor: .center)
    }
    /// What a thing is filled with at a point of the room: the last of its strokes that has the point in it.
    private func tone(of shape: PlanScene.Shape, at p: CGPoint) -> Color {
        let tones = ink.tones(shape, picked: shape.id != nil && (shape.id == selected || shape.id == live?.held)), own = p.applying(shape.placing.inverted())
        switch shape.look.last(where: { $0.f != nil && $0.path.contains(own) })?.f ?? .base {
        case .base: return tones.base
        case .light: return tones.light
        case .deep: return tones.deep
        case .dark: return tones.dark
        }
    }

    /// A room's name with its size under it, set and ready to be drawn in its place.
    private struct Title {
        var lines: [(GraphicsContext.ResolvedText, CGSize)]
        var frame: CGRect
        var strength: Double
    }
    private func heading(_ place: PlanScene.Place, _ context: GraphicsContext, clearOf sizes: [CGRect]) -> [Title] {
        var lines = place.lines.map { words($0, size: 12.5, weight: .semibold, color: ink.label, context) }
        let room = frame.screen(place.box.size).width
        guard (lines.map { $0.1.width }.max() ?? 0) + 10 <= room else { return [] }
        let sub = words(units == .m ? place.size : place.sizeFt, size: 10.5, weight: .regular, color: ink.sub, context)
        if layers.sizes, sub.1.width + 10 <= room { lines.append(sub) }
        let width = (lines.map { $0.1.width }.max() ?? 0) + 14, height = lines.reduce(0) { $0 + $1.1.height } + 8
        // While something else is picked the rooms' names step back, and one that its sizes would cover goes.
        let quiet = selected != nil && selected != place.id ? 0.4 : 1
        return place.spots(level: names, turned: frame.turned).compactMap { spot in
            let at = frame.screen(spot.at), box = CGRect(x: at.x - width / 2, y: at.y - height / 2, width: width, height: height)
            let shown = shows(box)
            return shown == 0 || sizes.contains { $0.intersects(box) } ? nil : Title(lines: lines, frame: box, strength: spot.strength * quiet * shown)
        }
    }
    /// The name goes on a patch of floor colour, so it reads over anything.
    private func title(_ title: Title, _ context: inout GraphicsContext) {
        context.drawLayer { layer in
            layer.opacity = title.strength
            layer.fill(Path(roundedRect: title.frame, cornerRadius: 7, style: .continuous), with: .color(ink.floor.opacity(0.86)))
            var y = title.frame.minY + 4
            for (text, size) in title.lines {
                layer.draw(text, at: CGPoint(x: title.frame.midX, y: y), anchor: .top)
                y += size.height
            }
        }
    }

    /// The figure of a dimension line: its lettering, and where on the screen it goes.
    private struct Figure {
        var text: GraphicsContext.ResolvedText
        var color: Color
        var mid: CGPoint
        var box: CGSize
        var angle: CGFloat
        /// The upright box around it.
        var frame: CGRect {
            let w = abs(cos(angle)) * box.width + abs(sin(angle)) * box.height, h = abs(sin(angle)) * box.width + abs(cos(angle)) * box.height
            return CGRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h)
        }
    }
    private func figure(_ dim: PlanScene.Dimension, _ context: GraphicsContext, gap: CGFloat, strong: Bool) -> Figure? {
        let a = frame.screen(dim.a), b = frame.screen(dim.b), length = PlanScene.distance(a, b)
        guard length > 3 else { return nil }
        let color = strong && dim.sure == "scan" ? ink.accent : ink.sure(dim.sure), rough = dim.sure == "scan" || dim.sure == "differs"
        let (text, size) = words((rough ? "≈ " : "") + (units == .m ? dim.metres : dim.feet), size: 10.5, weight: .semibold, color: color, context)
        let box = CGSize(width: size.width + 10, height: size.height + 4)
        // On a short line the figure sits beside it, further out, so it does not hide it.
        let away = gap + (length < box.width + 12 ? box.height / 2 + 5 : 0)
        // The figure runs along its line, as on a drawing, and is never upside down:
        // one that runs up and down reads from the bottom.
        var angle = atan2(b.y - a.y, b.x - a.x)
        if angle >= .pi / 2 - 0.01 { angle -= .pi } else if angle < -.pi / 2 - 0.01 { angle += .pi }
        let out = frame.screen(dim.out)
        return Figure(text: text, color: color, mid: CGPoint(x: (a.x + b.x) / 2 + out.dx * away, y: (a.y + b.y) / 2 + out.dy * away), box: box, angle: angle)
    }

    /// A dimension line beside a-b: two short lines out from the ends, the line between
    /// them with a tick at each end, and the figure in the middle.
    private func dimension(_ dim: PlanScene.Dimension, _ context: inout GraphicsContext, gap: CGFloat, strong: Bool = false) {
        guard let figure = figure(dim, context, gap: gap, strong: strong) else { return }
        let a = frame.screen(dim.a), b = frame.screen(dim.b), length = PlanScene.distance(a, b)
        let out = frame.screen(dim.out), along = CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
        func off(_ p: CGPoint, _ d: CGFloat) -> CGPoint { CGPoint(x: p.x + out.dx * d, y: p.y + out.dy * d) }
        let a2 = off(a, gap), b2 = off(b, gap), color = figure.color, box = figure.box
        var lines = Path()
        lines.move(to: off(a, 3)); lines.addLine(to: off(a, gap + 4))
        lines.move(to: off(b, 3)); lines.addLine(to: off(b, gap + 4))
        lines.move(to: a2); lines.addLine(to: b2)
        let tick = CGVector(dx: (along.dx + out.dx) * 3.2, dy: (along.dy + out.dy) * 3.2)
        for end in [a2, b2] {
            lines.move(to: CGPoint(x: end.x - tick.dx, y: end.y - tick.dy))
            lines.addLine(to: CGPoint(x: end.x + tick.dx, y: end.y + tick.dy))
        }
        context.stroke(lines, with: .color(color.opacity(strong ? 1 : 0.8)), style: StrokeStyle(lineWidth: strong ? 1 : 0.8, lineCap: .round))

        var turned = context
        turned.translateBy(x: figure.mid.x, y: figure.mid.y)
        turned.rotate(by: .radians(figure.angle))
        let pill = Path(roundedRect: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height), cornerRadius: box.height / 2, style: .continuous)
        turned.fill(pill, with: .color(strong ? ink.floor : ink.paper))
        if strong { turned.stroke(pill, with: .color(color.opacity(0.55)), lineWidth: 0.6) }
        turned.draw(figure.text, at: .zero, anchor: .center)
    }

    /// Where a photo was taken: a dot, and a short line the way the camera looked.
    private func spot(_ spot: PlanScene.Spot, _ context: inout GraphicsContext) {
        let at = frame.screen(spot.at), angle = spot.degrees * .pi / 180, toward = frame.screen(CGVector(dx: cos(angle), dy: -sin(angle)))
        var look = Path()
        look.move(to: at)
        look.addLine(to: CGPoint(x: at.x + toward.dx * 9, y: at.y + toward.dy * 9))
        context.stroke(look, with: .color(ink.accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        let dot = Path(ellipseIn: CGRect(x: at.x - 3.4, y: at.y - 3.4, width: 6.8, height: 6.8))
        context.fill(dot, with: .color(ink.accent))
        context.stroke(dot, with: .color(ink.floor), lineWidth: 1)
    }
}

/// A short bar that says how long one metre (or one foot) is at this zoom.
struct ScaleBar: View {
    let pointsPerMetre: CGFloat
    let units: Units

    var body: some View {
        let pick = choice
        VStack(alignment: .leading, spacing: 3) {
            Text(pick.label).font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.ink2)
            Path { path in
                path.move(to: CGPoint(x: 0.5, y: 0)); path.addLine(to: CGPoint(x: 0.5, y: 5))
                path.addLine(to: CGPoint(x: pick.width - 0.5, y: 5)); path.addLine(to: CGPoint(x: pick.width - 0.5, y: 0))
            }
            .stroke(Theme.ink2, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            .frame(width: pick.width, height: 5)
        }
        .animation(nil, value: pick.label)
        .accessibilityHidden(true)
    }
    private var choice: (width: CGFloat, label: String) {
        let steps: [(Double, String)] = units == .m
            ? [(0.1, "10 cm"), (0.25, "25 cm"), (0.5, "50 cm"), (1, "1 m"), (2, "2 m"), (5, "5 m"), (10, "10 m")]
            : [(0.1524, "6 in"), (0.3048, "1 ft"), (0.6096, "2 ft"), (1.524, "5 ft"), (3.048, "10 ft"), (6.096, "20 ft")]
        let fits = steps.last { CGFloat($0.0) * pointsPerMetre <= 92 } ?? steps[0]
        return (max(8, CGFloat(fits.0) * pointsPerMetre), fits.1)
    }
}
