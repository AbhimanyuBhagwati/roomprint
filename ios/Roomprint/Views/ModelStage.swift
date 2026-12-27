import SceneKit
import SwiftUI
import os
import simd

/// Where the eye is: turned round a point in the room, a distance away from it. Fingers move
/// the goal; each frame brings the eye a little nearer to it, so it glides and settles.
struct Orbit {
    struct Place: Equatable {
        var target: SIMD3<Float>
        var turn: Float                // round the room, in radians; 0 looks at it from the front of the plan
        var tilt: Float                // down from straight above
        var distance: Float
        var lens = Orbit.lens          // how much is seen from top to bottom, in radians

        var back: SIMD3<Float> { SIMD3(sin(tilt) * sin(turn), cos(tilt), sin(tilt) * cos(turn)) }
        var right: SIMD3<Float> { SIMD3(cos(turn), 0, -sin(turn)) }
        var up: SIMD3<Float> { simd_cross(back, right) }
        var eye: SIMD3<Float> { target + back * distance }
        var transform: simd_float4x4 { simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(eye, 1)) }

        /// Part of the way from one place to another. Things on the screen grow evenly on the way.
        static func mix(_ a: Place, _ b: Place, _ t: Float) -> Place {
            Place(target: a.target + (b.target - a.target) * t, turn: a.turn + (b.turn - a.turn) * t, tilt: a.tilt + (b.tilt - a.tilt) * t,
                  distance: 1 / (1 / a.distance + (1 / b.distance - 1 / a.distance) * t), lens: a.lens + (b.lens - a.lens) * t)
        }
        /// The same eye with the same look, told as turned round the point it looks at that is nearest to
        /// `middle`. Somebody's eyes turn round nothing; with this, there is a point in the room that stays
        /// in the middle of the picture all the way in and all the way out.
        func round(_ middle: SIMD3<Float>) -> Place {
            guard isStanding else { return self }
            var place = self
            place.distance = max(1.2, simd_dot(eye - middle, back))
            place.target = eye - back * place.distance
            return place
        }
        /// Somebody's eyes, somewhere in the room: what they turn round is hardly in front of them.
        static func standing(_ eye: SIMD3<Float>, turn: Float, tilt: Float, lens: Float) -> Place { Place(target: eye, turn: turn, tilt: tilt, distance: 0.01, lens: lens) }
        var isStanding: Bool { distance < 0.1 }
    }
    static let lens: Float = 42 * .pi / 180
    /// What lies over the picture: the buttons at the top, the switch and the bar at the bottom.
    static let top: CGFloat = 122, bottom: CGFloat = 176
    var now: Place
    var goal: Place
    /// How quickly the eye follows: slow for the way in, quick under a finger.
    var haste: Float = 14

    /// Moves toward the goal. False once it is there.
    mutating func step(_ seconds: Float) -> Bool {
        let k = 1 - exp(-seconds * haste)
        let far = simd_distance(goal.target, now.target) + abs(goal.turn - now.turn) + abs(goal.tilt - now.tilt) + abs(goal.distance - now.distance) / max(1, goal.distance) + abs(goal.lens - now.lens)
        guard far > 0.0006 else { if now != goal { now = goal; return true }; return false }
        now.target += (goal.target - now.target) * k
        now.turn += (goal.turn - now.turn) * k
        now.tilt += (goal.tilt - now.tilt) * k
        now.distance += (goal.distance - now.distance) * k
        now.lens += (goal.lens - now.lens) * k
        return true
    }

    /// The place from which the whole room is seen, clear of what lies over the top and the bottom of the screen.
    static func whole(_ shape: RoomShape, turn: Float, tilt: Float, size: CGSize, top: CGFloat = top, bottom: CGFloat = bottom) -> Place {
        var place = Place(target: shape.middle + SIMD3(0, shape.top * 0.3, 0), turn: turn, tilt: tilt, distance: 1)
        let width = Float(max(1, size.width)), height = Float(max(1, size.height)), free = max(0.35, 1 - Float(top + bottom) / height)
        let ty = tan(lens / 2) * free * 0.96, tx = tan(lens / 2) * width / height * 0.92
        for x in [shape.bounds[0], shape.bounds[2]] { for y in [Float(0), shape.top] { for z in [shape.bounds[1], shape.bounds[3]] {
            let c = SIMD3(x, y, z) - place.target
            place.distance = max(place.distance, max(abs(simd_dot(c, place.right)) / tx, abs(simd_dot(c, place.up)) / ty) + simd_dot(c, place.back))
        } } }
        // The free part of the screen is not in its middle: the room is.
        place.target -= place.up * place.distance * tan(lens / 2) * Float((bottom - top) / max(1, size.height))
        return place
    }

    /// Where a room is first seen from: three quarters round and well above, so its inside and
    /// its depth both show. Of the ways to turn it, the one that fills the screen best: a long
    /// home stands across it cornerwise.
    static func home(_ shape: RoomShape, size: CGSize) -> Place {
        // From a plan that stands on its side the way round is shorter on one hand than on the other.
        let b = shape.bounds, side = PlanFrame.turns(CGRect(x: CGFloat(b[0]), y: CGFloat(b[1]), width: CGFloat(b[2] - b[0]), height: CGFloat(b[3] - b[1])), in: size, RoomStage.inset)
        return stride(from: Float(0.4), through: 1.15, by: 0.15).flatMap { side ? [$0] : [$0, -$0] }
            .map { whole(shape, turn: $0, tilt: 0.76, size: size) }
            .min { $0.distance * (1 + abs(abs($0.turn) - 0.55) * 0.12) < $1.distance * (1 + abs(abs($1.turn) - 0.55) * 0.12) } ?? whole(shape, turn: 0.55, tilt: 0.76, size: size)
    }

    /// Straight above, at the height from which the floor lies exactly where the plan has it.
    static func plan(_ frame: PlanFrame, size: CGSize) -> Place {
        let middle = frame.room(CGPoint(x: size.width / 2, y: size.height / 2))
        return Place(target: SIMD3(Float(middle.x), 0, Float(middle.y)), turn: frame.turned ? .pi / 2 : 0, tilt: 0, distance: Float(size.height / 2 / max(1, frame.scale)) / tan(lens / 2))
    }
}

/// The room in 3D, as `ModelStage` draws it.
struct ModelView: UIViewRepresentable {
    let stage: ModelStage
    func makeUIView(context: Context) -> SCNView { stage.view }
    func updateUIView(_ view: SCNView, context: Context) {}
}

/// The room in three dimensions: one finger turns it, two move it, a pinch comes closer and a
/// tap picks a thing. One can also step into it, look round and walk about.
///
/// It can stand up out of the floor plan and lie down into it again: seen from straight above
/// and pressed flat, the room is the plan, line for line. On the way the eye comes round while
/// the walls and the furniture grow to their height.
final class ModelStage: NSObject, UIGestureRecognizerDelegate, SCNSceneRendererDelegate {
    /// What a finger does to a thing while the room is being arranged.
    struct Hands {
        /// A finger on a thing: its id, and where on the floor's plane the finger points. True when it moves the thing from here on.
        var grab: (String, CGPoint) -> Bool
        var move: (CGPoint) -> Void
        var drop: () -> Void
        var twist: () -> Bool
        var turn: (CGFloat) -> Void
    }
    let view: SCNView = { Studio.begin(); return StageView(frame: .zero) }()
    var onPick: (String?) -> Void = { _ in }
    /// Told once the room has been moved by hand, and again when it is back in its first place.
    var onMoved: (Bool) -> Void = { _ in }
    /// Told when the first picture of the room is on the screen.
    var onDrawn: (() -> Void)?
    /// Told when one steps into the room, and out of it again.
    var onInside: (Bool) -> Void = { _ in }
    /// Told where one stands in it, on the plan, and which way one looks.
    var onLook: ((CGPoint, Float) -> Void)?
    var onWalk: () -> Void = {}
    var hands: Hands?
    private(set) var room: RoomModel
    private let eye = SCNNode()
    private var sun: SCNNode
    private var orbit: Orbit
    private var home: Orbit.Place
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var size = CGSize.zero
    private var selected: String?
    private var before: Orbit.Place?       // where the eye was before it went to look at what was picked
    private var moved = false { didSet { if moved != oldValue { let moved = moved; DispatchQueue.main.async { self.onMoved(moved) } } } }

    /// On its way up out of the plan, or down into it.
    private struct Rise { var from: Orbit.Place; var to: Orbit.Place?; var up: Bool; var at: Float = 0; var tall: Float; var length = ModelStage.length; var then: (() -> Void)? }
    private var rise: Rise?
    private var waiting: PlanFrame??          // asked to start before the screen's size was known
    /// How much of its height the room has: next to nothing while it is the plan.
    private var tall: Float = 1 { didSet { if tall != oldValue { room.node.simdScale = SIMD3(1, tall, 1) } } }
    private static let flat: Float = 0.02
    private static let length: Float = 0.95          // seconds from the plan to the room
    private var drawn = 0
    private var seat: Easel.Seat? = Easel.Seat()

    /// Where each thing is now, for a finger that wants to take hold of it.
    private struct Spot { var at: SIMD3<Float>; var yaw: Float; var size: SIMD3<Float> }
    private var spots: [String: Spot] = [:]
    private var holding: (id: String, height: Float)?
    private var twisting = false

    /// In the room, at the height of somebody's eyes.
    private(set) var isInside = false { didSet { if isInside != oldValue { let now = isInside; DispatchQueue.main.async { self.onInside(now) } } } }
    private var outside: Orbit.Place?      // where the eye was before
    private var ground: Ground?
    /// On the way to another place on the floor.
    private struct Walk { var from: SIMD3<Float>; var to: SIMD3<Float>; var at: Float = 0; var length: Float }
    private var walk: Walk?
    /// How much one sees from inside, from top to bottom: about as much as with the phone's widest camera.
    private static let wide: Float = 84 * .pi / 180

    init(_ room: RoomModel) {
        self.room = room
        home = Orbit.Place(target: room.shape.middle, turn: 0.55, tilt: 0.76, distance: 12)
        orbit = Orbit(now: home, goal: home)
        let scene = SCNScene()
        sun = Studio.furnish(scene, for: room)
        super.init()
        scene.rootNode.addChildNode(room.node)
        eye.camera = Studio.camera()
        scene.rootNode.addChildNode(eye)
        note(room.shape)

        view.scene = scene
        view.pointOfView = eye
        view.delegate = self
        // The page's colour is drawn by the picture itself: over a see-through one, glass comes out white.
        scene.background.contents = UIColor(Theme.page).resolvedColor(with: view.traitCollection)
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SCNView, _: UITraitCollection) in
            view.scene?.background.contents = UIColor(Theme.page).resolvedColor(with: view.traitCollection)
            view.setNeedsDisplay()
        }
        view.backgroundColor = UIColor(Theme.page)
        view.antialiasingMode = Launch.coarse ? .multisampling2X : .multisampling4X
        view.preferredFramesPerSecond = 120
        view.isAccessibilityElement = true
        view.accessibilityLabel = "The room in 3D"
        view.accessibilityHint = "The plan has the same things, one by one."
        view.accessibilityIdentifier = "model"
        (view as? StageView)?.onLayout = { [weak self] in self?.resized($0) }

        let turn = UIPanGestureRecognizer(target: self, action: #selector(turned)), slide = UIPanGestureRecognizer(target: self, action: #selector(slid))
        turn.maximumNumberOfTouches = 1
        slide.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched)), tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(twisted))
        for gesture in [turn, slide, pinch, tap, twist] { gesture.delegate = self; view.addGestureRecognizer(gesture) }

        // The link holds on to its target, so it is given a stand-in that does not hold on to this.
        let link = CADisplayLink(target: Ticker { [weak self] in self?.tick($0) }, selector: #selector(Ticker.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    deinit { link?.invalidate() }

    private func note(_ shape: RoomShape) {
        spots = Dictionary(shape.things.map { ($0.id, Spot(at: SIMD3($0.at[0], $0.at[1], $0.at[2]), yaw: $0.yaw, size: SIMD3($0.size[0], $0.size[1], $0.size[2]))) }, uniquingKeysWith: { first, _ in first })
    }

    /// Has the phone read and make everything it takes to draw the room, beside whatever goes on on the
    /// screen. Otherwise the first picture does it, and the whole screen stands still for that long.
    func ready() async {
        guard let scene = view.scene else { return }
        // Nothing of its own may be left waiting for the lock that is held meanwhile.
        SCNTransaction.flush()
        await Studio.ready(scene, for: view)
    }
    /// The same for another version of the room, when there is something in it that has not been drawn yet.
    func ready(for next: RoomModel) async {
        guard next.surfaces !== room.surfaces, let light = view.scene?.lightingEnvironment else { return }
        let scene = SCNScene()
        _ = Studio.furnish(scene, for: next)
        scene.lightingEnvironment.intensity = light.intensity
        scene.rootNode.addChildNode(next.node)
        await Studio.ready(scene, for: view)
        next.node.removeFromParentNode()
    }

    /// Stays as it is and draws nothing more: something else is about to take its place.
    func freeze() { link?.isPaused = true; rise = nil }

    /// Lets go of everything at once: the picture is leaving the screen for good.
    func stop() {
        link?.invalidate()
        link = nil
        rise = nil
        hands = nil
        view.delegate = nil
        view.isPlaying = false
        room.node.removeFromParentNode()
        view.scene = nil
        seat = nil
    }

    // MARK: Up out of the plan, and down into it

    /// Starts: out of the plan as `frame` has it, or where it stands when there is none.
    func enter(from frame: PlanFrame?) {
        view.isHidden = false
        guard size != .zero else { waiting = .some(frame); return }
        waiting = nil
        guard let frame, !UIAccessibility.isReduceMotionEnabled else {
            rise = nil
            tall = 1
            orbit.now = orbit.goal
            eye.simdTransform = orbit.now.transform
            room.see(from: orbit.now.eye, after: 100)
            wake()
            return
        }
        // Turned back on the way up, or on the way down: it goes on from where it is.
        let from = rise == nil ? Orbit.plan(frame, size: size) : orbit.now
        if rise == nil { tall = Self.flat }
        rise = Rise(from: from, to: nil, up: true, tall: tall)
        orbit.now = from
        eye.simdTransform = from.transform
        wake()
    }
    /// Lies down into the plan as `frame` has it, then says so.
    func leave(to frame: PlanFrame, then: @escaping () -> Void) {
        guard size != .zero, link != nil, !UIAccessibility.isReduceMotionEnabled else { stepOut(); then(); return }
        if holding != nil { holding = nil; hands?.drop() }
        let inside = isInside
        stepOut()
        // Not once round for every time it has been turned.
        let flat = Orbit.plan(frame, size: size)
        orbit.now.turn -= ((orbit.now.turn - flat.turn) / (2 * .pi)).rounded() * 2 * .pi
        // Should it be wanted again before it lies flat, it is seen from where it was; or from above, by somebody who stood in it.
        orbit.goal = inside ? outside ?? home : orbit.now
        outside = nil
        rise = Rise(from: orbit.now.round(room.shape.middle), to: flat, up: false, tall: tall, then: then)
        wake()
    }
    /// Out of sight, and at rest, until it is wanted again.
    func hide() {
        view.isHidden = true
        link?.isPaused = true
        stepOut()
        outside = nil
        orbit.goal = home
        before = nil
        moved = false
    }

    /// Another version of the room, looked at from the same place. What is in both goes over
    /// from where it was; what is new grows, what is gone sinks away. A new look, with the real
    /// floor and walls, comes through the old one.
    func swap(_ next: RoomModel, gently: Bool = true) {
        guard next !== room, let scene = view.scene else { return }
        if next.surfaces !== room.surfaces { dissolve() }
        let old = room
        next.mark(selected)
        next.node.simdScale = SIMD3(1, tall, 1)
        next.see(from: orbit.now.eye, after: 100)
        room = next
        note(next.shape)
        scene.rootNode.addChildNode(next.node)
        old.node.removeFromParentNode()
        sun.removeFromParentNode()
        sun = RoomLight.sun(reach: simd_length(SIMD2(next.shape.width, next.shape.depth)), middle: next.shape.middle)
        scene.rootNode.addChildNode(sun)
        if size != .zero { home = Orbit.home(next.shape, size: size) }
        if isInside, ground != nil { ground = Ground(next.shape); next.node.addChildNode(next.ceiling()); _ = next.close(after: 100) }
        guard gently, !UIAccessibility.isReduceMotionEnabled else { wake(); return }
        next.take(over: old)
        wake()
    }
    /// What is on the screen now stays for a moment, and fades from whatever comes after it.
    private func dissolve() {
        guard !view.isHidden, view.window != nil, size != .zero, rise == nil else { return }
        let old = UIImageView(image: view.snapshot())
        old.frame = view.bounds
        view.addSubview(old)
        UIView.animate(withDuration: 0.9, delay: 0.05, options: [.curveEaseInOut, .allowUserInteraction]) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }
    }
    /// A thing has been moved or turned by hand.
    func place(_ id: String, x: Double, z: Double, yaw: Double) {
        guard var spot = spots[id], let node = room.things[id] else { return }
        spot.at.x = Float(x)
        spot.at.z = Float(z)
        spot.yaw = Float(yaw)
        spots[id] = spot
        node.simdPosition = spot.at
        node.simdOrientation = simd_quatf(angle: spot.yaw * .pi / 180, axis: [0, 1, 0])
    }

    private func resized(_ new: CGSize) {
        guard new.width > 0, new.height > 0, new != size else { return }
        let first = size == .zero
        size = new
        home = Orbit.home(room.shape, size: new)
        if first || !moved && !isInside { orbit.goal = home }
        if first { orbit.now = home; eye.simdTransform = home.transform; room.see(from: home.eye, after: 100) }
        if let frame = waiting { enter(from: frame) } else { wake() }
    }

    /// The whole room again, seen from where it is first seen.
    func whole() {
        before = nil
        moved = false
        orbit.haste = 7
        orbit.goal = home
        // The short way round, however often it has been turned.
        orbit.goal.turn += ((orbit.now.turn - home.turn) / (2 * .pi)).rounded() * 2 * .pi
        wake()
    }

    /// Lights up what is picked. `closer`: and goes to look at it, above the sizes that come up from below.
    func show(selected id: String?, closer: Bool = true) {
        guard id != selected else { return }
        selected = id
        room.mark(id)
        if isInside {
            // From inside one only turns to it.
            if closer, let id, let spot = spots[id] { look(at: spot.at + SIMD3(0, spot.size.y / 2, 0)) }
        } else if closer, let id, let spot = spots[id] {
            if before == nil { before = orbit.goal }
            let reach = spot.size.max()
            orbit.goal.distance = min(orbit.goal.distance, max(2.4, reach * 3.4))
            orbit.goal.target = spot.at + SIMD3(0, spot.size.y / 2, 0)
            orbit.goal.target -= orbit.goal.up * orbit.goal.distance * tan(Orbit.lens / 2) * 0.42
            orbit.haste = 7
        } else if let back = before {
            orbit.goal = back
            orbit.haste = 7
            before = nil
        }
        wake()
    }

    // MARK: Standing in it

    /// Into the room, to where the most of it can be seen; or out again, to where the eye was before.
    func step(inside on: Bool) {
        guard on != isInside, size != .zero, link != nil else { return }
        guard on else {
            stepOut()
            fly(to: outside ?? home, for: 1.15)
            outside = nil
            return
        }
        isInside = true
        // Looking for the place takes a moment, and the picture is not to wait for it.
        let shape = room.shape, turn = orbit.goal.turn, across = 2 * atan(tan(Self.wide / 2) * Float(size.width / size.height))
        Task.detached(priority: .userInitiated) {
            let ground = Ground(shape), spot = ground.best(seeing: across, turn: turn)
            await MainActor.run { [weak self] in
                guard let self, isInside, self.ground == nil, link != nil else { return }
                outside = orbit.goal
                self.ground = ground
                room.node.addChildNode(room.ceiling())
                // A little down: the floor and what stands on it are what there is to see.
                fly(to: .standing(SIMD3(spot.at.x, ground.eyes, spot.at.y), turn: spot.turn, tilt: .pi / 2 - 0.16, lens: Self.wide), for: 1.5)
            }
        }
    }
    private func fly(to place: Orbit.Place, for seconds: Float) {
        orbit.goal = place
        before = nil
        orbit.goal.turn += ((orbit.now.turn - orbit.goal.turn) / (2 * .pi)).rounded() * 2 * .pi
        if UIAccessibility.isReduceMotionEnabled {
            rise = nil
            tall = 1
            orbit.now = orbit.goal
        } else { rise = Rise(from: orbit.now.round(room.shape.middle), to: nil, up: true, tall: tall, length: seconds) }
        wake()
    }
    /// Nobody stands in it any more. The eye stays where it is for now.
    private func stepOut() {
        isInside = false
        walk = nil
        ground = nil
        guard let lid = room.node.childNode(withName: RoomModel.lid, recursively: false) else { return }
        lid.name = nil
        lid.runAction(.sequence([.fadeOut(duration: 0.2), .removeFromParentNode()]))
    }
    /// Over the floor to another place on it.
    private func walk(to p: SIMD2<Float>) {
        guard let ground, let free = ground.free(near: p) else { return }
        let from = orbit.goal.target, to = SIMD3(free.x, ground.eyes, free.y), far = simd_distance(from, to)
        guard far > 0.05 else { return }
        onWalk()
        ring(at: SIMD3(p.x, 0.012, p.y), for: 0.5)
        if UIAccessibility.isReduceMotionEnabled { orbit.goal.target = to; orbit.now.target = to } else { walk = Walk(from: from, to: to, length: min(2.2, max(0.55, far / 2.4))) }
        wake()
    }
    /// To a place that was pointed at on the plan: on foot when it can be seen from here, else at once.
    func stand(at place: CGPoint) {
        guard isInside, rise == nil, let ground, let free = ground.free(near: SIMD2(Float(place.x), Float(place.y))) else { return }
        let here = SIMD2(orbit.goal.target.x, orbit.goal.target.z)
        if ground.open(from: here, to: free), simd_distance(here, free) < 8 { walk(to: free); return }
        var there = orbit.goal
        there.target = SIMD3(free.x, ground.eyes, free.y)
        blink(to: there)
    }
    /// Into the room at the very place a photo was taken from, looking the way it does and seeing as much from side to side.
    func stand(like photo: PhotoPage.Spot) {
        guard size != .zero, link != nil else { return }
        let lens = min(Self.wide * 1.1, 2 * atan(photo.across * Float(size.height / size.width)))
        let there = Orbit.Place.standing(photo.at, turn: photo.turn, tilt: min(2.4, max(0.55, photo.tilt)), lens: lens)
        if isInside, ground != nil { blink(to: there); return }
        outside = orbit.goal
        ground = Ground(room.shape)
        isInside = true
        room.node.addChildNode(room.ceiling())
        fly(to: there, for: 1.5)
    }
    /// Somewhere else in the room at once, with the eyes shut on the way: there may be walls between.
    private func blink(to place: Orbit.Place) {
        walk = nil
        UIView.animate(withDuration: 0.16) { self.view.alpha = 0 } completion: { _ in
            if self.isInside {
                self.rise = nil
                self.orbit.goal = place
                self.orbit.now = place
                self.wake()
            }
            UIView.animate(withDuration: 0.24) { self.view.alpha = 1 }
        }
    }
    /// Turns the eyes to something, and a little under it, so that it stands above the sizes that come up.
    private func look(at point: SIMD3<Float>) {
        let d = point - orbit.goal.target, flat = simd_length(SIMD2(d.x, d.z))
        guard flat > 0.15 else { return }
        var turn = atan2(-d.x, -d.z)
        turn += ((orbit.now.turn - turn) / (2 * .pi)).rounded() * 2 * .pi
        orbit.goal.turn = turn
        orbit.goal.tilt = min(2.3, max(0.7, .pi / 2 + atan2(d.y, flat) - orbit.goal.lens * 0.2))
        orbit.haste = 6
    }
    /// Shows for a moment where on the floor a tap was.
    private func ring(at p: SIMD3<Float>, for seconds: Double) {
        let shape = SCNTorus(ringRadius: 0.15, pipeRadius: 0.012), paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = UIColor(Theme.accent)
        shape.materials = [paint]
        let node = SCNNode(geometry: shape)
        node.castsShadow = false
        node.simdPosition = p
        node.simdScale = SIMD3(0.4, 0.4, 0.4)
        node.opacity = 0
        room.node.addChildNode(node)
        let open = SCNAction.group([.fadeIn(duration: 0.12), .scale(to: 1, duration: 0.24)])
        open.timingMode = .easeOut
        node.runAction(.sequence([open, .wait(duration: seconds), .fadeOut(duration: 0.3), .removeFromParentNode()]))
    }
    /// One step of the way over the floor.
    private func stroll(_ seconds: Float) -> Bool {
        guard var way = walk else { return false }
        way.at = min(1, way.at + seconds / way.length)
        let p = way.from + (way.to - way.from) * way.at * way.at * (3 - 2 * way.at)
        orbit.goal.target = p
        orbit.now.target = p
        walk = way.at < 1 ? way : nil
        return true
    }

    // MARK: Each frame

    private func wake() { Easel.moves(); if link?.isPaused == true { last = 0 }; if !view.isHidden { link?.isPaused = false } }
    private func tick(_ link: CADisplayLink) {
        Easel.moves()
        let seconds = last == 0 ? 1 / 120 : Float(min(0.05, link.timestamp - last))
        last = link.timestamp
        guard size != .zero else { return }
        let walking = rise == nil && stroll(seconds), moving = (rise == nil ? orbit.step(seconds) : climb(seconds)) || walking
        eye.simdTransform = orbit.now.transform
        let lens = CGFloat(orbit.now.lens * 180 / .pi)
        if let camera = eye.camera, camera.fieldOfView != lens { camera.fieldOfView = lens }
        // Under the ceiling every wall is there. From above, and on the way in, those that one would look at from behind are not.
        let here = orbit.now.eye, under = isInside && here.y < room.shape.top && (rise == nil || ground?.has(SIMD2(here.x, here.z)) == true)
        let fading = under ? room.close(after: seconds) : room.see(from: here, after: seconds)
        if isInside { onLook?(CGPoint(x: CGFloat(orbit.now.eye.x), y: CGFloat(orbit.now.eye.z)), orbit.now.turn) }
        // Nothing left to move: rest until a finger comes back.
        if !moving, !fading {
            link.isPaused = true
            let round = (Int((orbit.now.turn * 180 / .pi).rounded()) % 360 + 360) % 360, above = Int((90 - orbit.now.tilt * 180 / .pi).rounded()), eye = orbit.now.eye, b = room.shape.bounds
            view.accessibilityValue = isInside ? String(format: "Standing in it, %.1f metres across and %.1f metres down the plan, turned %d degrees", eye.x - b[0], eye.z - b[1], round)
                : "Turned \(round) degrees, seen from \(above) degrees above the floor"
        }
    }
    /// One step between the plan and the room. The end of the way up is wherever the eye is wanted by then, so a finger may take over at any time.
    private func climb(_ seconds: Float) -> Bool {
        guard var way = rise else { return false }
        way.at = min(1, way.at + seconds / way.length)
        func ease(_ t: Float) -> Float { let t = min(1, max(0, t)); return t * t * t * (t * (6 * t - 15) + 10) }
        let to = way.to ?? orbit.goal
        orbit.now = way.at < 1 ? .mix(way.from, to.round(room.shape.middle), ease(way.at)) : to
        let height = way.up ? ease((way.at - 0.06) / 0.86) : ease(way.at / 0.86)
        tall = way.tall + ((way.up ? 1 : Self.flat) - way.tall) * height
        rise = way
        guard way.at >= 1 else { return true }
        rise = nil
        tall = way.up ? 1 : Self.flat
        orbit.haste = 14
        way.then?()
        return true
    }
    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        // The very first picture may still be without its shadows.
        guard drawn < 3 else { return }
        drawn += 1
        if drawn == 3 { DispatchQueue.main.async { self.onDrawn?(); self.onDrawn = nil } } else { DispatchQueue.main.async { self.view.setNeedsDisplay() } }
    }

    // MARK: Fingers

    private func begin() { orbit.haste = 16; before = nil; if !isInside { moved = true }; wake() }
    private var metresPerPoint: Float { 2 * orbit.goal.distance * tan(Orbit.lens / 2) / Float(max(1, size.height)) }
    /// So that the middle of the picture never leaves the room by far.
    private func keepNear() {
        let b = room.shape.bounds, t = orbit.goal.target
        orbit.goal.target = SIMD3(min(max(t.x, b[0] - 1), b[2] + 1), min(max(t.y, -6), 3), min(max(t.z, b[1] - 1), b[3] + 1))
    }

    @objc private func turned(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: view)
        if g.state == .began, let hands, let ray = ray(CGPoint(x: g.location(in: view).x - d.x, y: g.location(in: view).y - d.y)), let hit = thing(ray), hands.grab(hit.id, hit.point.floor) {
            holding = (hit.id, hit.point.y)
        }
        if let held = holding {
            switch g.state {
            case .began, .changed: if let ray = ray(g.location(in: view)), let p = Self.plane(ray, at: held.height) { hands?.move(p.floor); wake() }
            default: holding = nil; hands?.drop()
            }
            return
        }
        g.setTranslation(.zero, in: view)
        if g.state == .began { begin() }
        var x = Float(d.x), y = Float(d.y)
        if g.state == .ended { let v = g.velocity(in: view); x = Float(v.x) * 0.12; y = Float(v.y) * 0.08; orbit.haste = 6 }          // it swings on a little
        if isInside {
            // The room goes with the finger, a little faster than it, so that one can look all round without much wiping.
            let k = orbit.goal.lens / Float(max(1, size.height)) * 1.7
            orbit.goal.turn += x * k
            orbit.goal.tilt = min(2.4, max(0.55, orbit.goal.tilt + y * k * 0.8))
            wake()
            return
        }
        orbit.goal.turn -= x * 0.0068
        orbit.goal.tilt = min(1.5, max(0.02, orbit.goal.tilt - y * 0.0052))
        wake()
    }
    @objc private func slid(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        guard !twisting, !isInside else { return }
        if g.state == .began { begin() }
        let forward = SIMD3(-sin(orbit.goal.turn), 0, -cos(orbit.goal.turn)), k = metresPerPoint
        orbit.goal.target -= orbit.goal.right * Float(d.x) * k
        orbit.goal.target += forward * Float(d.y) * k / max(0.45, cos(orbit.goal.tilt))
        keepNear()
        wake()
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard !twisting else { g.scale = 1; return }
        if g.state == .began { begin() }
        guard g.scale > 0 else { return }
        if isInside {
            orbit.goal.lens = min(Self.wide * 1.1, max(0.5, orbit.goal.lens / Float(g.scale)))
            g.scale = 1
            wake()
            return
        }
        let was = orbit.goal.distance, now = min(home.distance * 1.7, max(1.3, was / Float(g.scale)))
        // What is between the fingers stays between them.
        if let ray = ray(g.location(in: view)), let under = Self.plane(ray, at: 0), simd_distance(under, room.shape.middle) < 60 { orbit.goal.target = under + (orbit.goal.target - under) * (now / was) }
        orbit.goal.distance = now
        g.scale = 1
        keepNear()
        wake()
    }
    /// Two fingers on the thing that is picked turn it, while the room is being arranged.
    @objc private func twisted(_ g: UIRotationGestureRecognizer) {
        switch g.state {
        case .began:
            guard let hands, let ray = ray(g.location(in: view)), let hit = thing(ray), hit.id == selected else { return }
            twisting = hands.twist()
        case .changed: if twisting { hands?.turn(g.rotation) }
        default: if twisting { twisting = false; hands?.drop() }
        }
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let point = g.location(in: view)
        guard let ray = ray(point) else { return }
        let id: String?
        if hands != nil { id = thing(ray)?.id } else {
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .boundingBoxOnly: false])
            id = room.pick(from: ray.from, toward: ray.toward, hits: hits.filter { $0.node.name != RoomModel.lid })
        }
        // Standing in the room, a tap on the floor walks there.
        if id == nil, selected == nil, let ground, let p = Self.plane(ray, at: 0), ground.has(SIMD2(p.x, p.z)) { walk(to: SIMD2(p.x, p.z)); return }
        onPick(id)
    }

    private typealias Ray = (from: SIMD3<Float>, toward: SIMD3<Float>)
    private func ray(_ point: CGPoint) -> Ray? {
        let a = simd_float3(view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))), b = simd_float3(view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1)))
        return simd_distance(a, b) > 0 ? (a, simd_normalize(b - a)) : nil
    }
    /// Where a ray meets the level `height` metres above the floor.
    private static func plane(_ ray: Ray, at height: Float) -> SIMD3<Float>? {
        guard abs(ray.toward.y) > 1e-4 else { return nil }
        let t = (height - ray.from.y) / ray.toward.y
        return t > 0 ? ray.from + ray.toward * t : nil
    }
    /// The first thing a ray meets, anywhere in its box, and where on it.
    private func thing(_ ray: Ray) -> (id: String, point: SIMD3<Float>)? {
        var best: (id: String, far: Float)?
        for (id, spot) in spots {
            let turn = simd_quatf(angle: -spot.yaw * .pi / 180, axis: [0, 1, 0]), half = spot.size / 2 + 0.03
            let p = turn.act(ray.from - spot.at - SIMD3(0, spot.size.y / 2, 0)), d = turn.act(ray.toward)
            var near: Float = 0, far = Float.greatestFiniteMagnitude, met = true
            for a in 0..<3 {
                if abs(d[a]) < 1e-6 { if abs(p[a]) > half[a] { met = false; break }; continue }
                let t0 = (-half[a] - p[a]) / d[a], t1 = (half[a] - p[a]) / d[a]
                near = max(near, min(t0, t1)); far = min(far, max(t0, t1))
                if near > far { met = false; break }
            }
            if met, best.map({ near < $0.far }) ?? true { best = (id, near) }
        }
        return best.map { ($0.id, ray.from + ray.toward * $0.far) }
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private extension SIMD3 where Scalar == Float {
    /// Where it is on the plan.
    var floor: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(z)) }
}

/// The phone's 3D engine has one lock for everything in it, and whoever touches a room on the screen needs it. The first
/// time something is drawn the phone has to work out how. That can take a second, and the lock is held meanwhile: the
/// room stands still, and the whole screen with it. (Afterwards the same drawing holds nobody up.) So what is drawn out
/// of sight and what is on the screen take turns here.
enum Easel {
    private struct State { var drawing = 0, coming = 0, cameras = 0, seats = 0, moved: CFTimeInterval = 0, known: Set<String> = [] }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    private static let one = NSLock()

    /// Draws something out of sight, as soon as whoever is at it has finished. Never called on the main thread.
    static func draw<T>(_ work: () -> T) -> T {
        state.withLock { $0.drawing += 1 }
        defer { over() }
        return one.withLock(work)
    }
    /// For what can wait: comes back in a moment in which nobody will notice, with the turn taken. Nothing else is being
    /// drawn, no camera is on, no room is on its way to the screen, and one that is there has been at rest for a while. `first`: the phone does not
    /// know yet how to draw it, so there must be no room on the screen at all. False when it is no longer wanted.
    static func turn(first: Bool) async -> Bool {
        while !Task.isCancelled {
            if state.withLock({ s in
                guard s.drawing == 0, s.coming == 0, s.cameras == 0, !first || s.seats == 0, CACurrentMediaTime() - s.moved > 1.2 else { return false }
                s.drawing += 1
                return true
            }) { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
    static func over() { state.withLock { $0.drawing -= 1 } }

    /// The room on the screen moves.
    static func moves() { state.withLock { $0.moved = CACurrentMediaTime() } }
    /// A room is on its way to the screen, or has arrived there.
    static func comes(_ on: Bool) { state.withLock { $0.coming += on ? 1 : -1; $0.moved = CACurrentMediaTime() } }
    static func camera(_ on: Bool) { state.withLock { $0.cameras += on ? 1 : -1; $0.moved = CACurrentMediaTime() } }
    /// Held by a room on the screen for as long as it is there.
    final class Seat: Sendable {
        init() { Easel.state.withLock { $0.seats += 1 } }
        deinit { Easel.state.withLock { $0.seats -= 1 } }
    }
    /// How clear a live picture may get on its way in and out: never wholly. Its canvases come back only while it can be
    /// seen, and one that waits for a canvas waits a whole second, with the lock in its hand.
    static func seen(_ much: Double) -> Double { max(0.01, much) }
    static var isBusy: Bool { state.withLock { $0.drawing > 0 } }
    /// Waits until nothing is being drawn out of sight any more. The screen goes on meanwhile.
    static func quiet() async { while isBusy { try? await Task.sleep(for: .milliseconds(12)) } }

    /// The phone keeps what it has learnt about drawing a look until the app or iOS is another one.
    private static let stamp = StallWatch.version + ", " + ProcessInfo.processInfo.operatingSystemVersionString
    static func knows(_ look: Studio.Look) -> Bool { state.withLock { $0.known.contains(look.rawValue) } || UserDefaults.standard.string(forKey: "look." + look.rawValue) == stamp }
    static func learnt(_ look: Studio.Look) {
        state.withLock { _ = $0.known.insert(look.rawValue) }
        UserDefaults.standard.set(stamp, forKey: "look." + look.rawValue)
    }
    static func forget() { for look in Studio.Look.allCases { UserDefaults.standard.removeObject(forKey: "look." + look.rawValue) } }
}

/// The light and the lens every room is seen with, and pictures of a room that nobody has to look at while they are made.
enum Studio {
    /// The first time anything is made that draws, SceneKit writes down the graphics chip in a place they all share, with
    /// no lock on it. Two made at that very moment, and the app goes down (iOS 26 and 27: `setGlobalMetalDevice:`,
    /// at 0x400000000000bad0). So the first is made here, once, and everybody else waits for it. To be asked before each.
    static func begin() { first }
    private static let first: Void = { if let device = MTLCreateSystemDefaultDevice() { _ = SCNRenderer(device: device, options: nil) } }()
    private static func renderer() -> SCNRenderer? {
        begin()
        return MTLCreateSystemDefaultDevice().map { SCNRenderer(device: $0, options: nil) }
    }

    static func camera() -> SCNCamera {
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(Orbit.lens * 180 / .pi)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 400
        return camera
    }
    /// Has the phone make what it takes to draw a scene in a view, beside everything else, and waits until it has;
    /// not for ever, because then the room would never come.
    @MainActor static func ready(_ scene: SCNScene, for view: SCNView) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let first = OSAllocatedUnfairLock(initialState: true)
            let go: @Sendable () -> Void = { if first.withLock({ now in defer { now = false }; return now }) { done.resume() } }
            view.prepare([scene]) { _ in go() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: go)
        }
    }
    /// A room is drawn in plain colours, or with the photos on it.
    typealias Look = RoomModel.Look
    /// Has the phone work out how a room's look is drawn, if it has not yet: once, small and out of sight, before the room comes to the screen.
    static func learn(_ room: RoomModel) async {
        guard !Easel.knows(room.look) else { return }
        await Task.detached(priority: .userInitiated) { await rehearse(room) }.value
    }
    /// Both looks, while there is only the list to look at. It takes the made-up room that comes with the app: that has
    /// everything a room can have in it, and is there before the first scan.
    static func learn() async {
        for look in Look.allCases where !Easel.knows(look) {
            guard await Easel.turn(first: true) else { return }
            defer { Easel.over() }
            if let shape = ScanStore.sampleShape() { await rehearse(RoomModel(shape, surfaces: look == .plain ? nil : RoomSurfaces(blankFor: shape))) }
        }
    }
    private static func rehearse(_ room: RoomModel) async {
        // For an app that is not in front the phone draws nothing.
        let before = await Front.shared.wait()
        Easel.draw { act(room) }
        if await Front.shared.left == before { Easel.learnt(room.look) }
    }
    /// Draws all that a look can bring: the near walls faded, something that is picked, and the ceiling over one's head.
    private static func act(_ room: RoomModel) {
        guard let renderer = renderer() else { return }
        let scene = SCNScene(), eye = SCNNode(), size = CGSize(width: 48, height: 104), home = Orbit.home(room.shape, size: size), lid = room.ceiling()
        furnish(scene, for: room)
        scene.background.contents = UIColor.gray
        scene.rootNode.addChildNode(room.node)
        eye.camera = camera()
        eye.simdTransform = home.transform
        scene.rootNode.addChildNode(eye)
        renderer.scene = scene
        renderer.pointOfView = eye
        func draw() { _ = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X) }
        room.see(from: home.eye, after: 100)
        draw()
        for id in [room.shape.things.first?.id, room.shape.walls.first?.id].compactMap({ $0 }) { room.mark(id); draw() }
        room.mark(nil)
        room.node.addChildNode(lid)
        _ = room.close(after: 100)
        draw()
        // It may be about to come to the screen: everything is put back as it was.
        lid.removeFromParentNode()
        room.see(from: home.eye, after: 100)
        room.node.removeFromParentNode()
        renderer.scene = nil
    }

    /// The light a room stands in. Hands back the sun, which goes with the room's size.
    @discardableResult
    static func furnish(_ scene: SCNScene, for room: RoomModel) -> SCNNode {
        scene.lightingEnvironment.contents = RoomLight.sky
        scene.lightingEnvironment.intensity = 0.66
        let sun = RoomLight.sun(reach: simd_length(SIMD2(room.shape.width, room.shape.depth)), middle: room.shape.middle)
        scene.rootNode.addChildNode(sun)
        return sun
    }

    /// The room as it is first seen, with nothing round it: the same picture the stage begins with.
    static func picture(of room: RoomModel, size: CGSize, scale: CGFloat) -> UIImage? {
        shot(of: room, from: Orbit.home(room.shape, size: size), size: size, scale: scale)
    }
    /// One thing by itself, for the list of things that can be added.
    static func portrait(of room: RoomModel, side: CGFloat, scale: CGFloat) -> UIImage? {
        room.node.childNode(withName: "floor", recursively: false)?.removeFromParentNode()
        let size = CGSize(width: side * 1.3, height: side)
        return shot(of: room, from: Orbit.whole(room.shape, turn: 0.55, tilt: 1.12, size: size, top: 4, bottom: 4), size: size, scale: scale)
    }
    private static func shot(of room: RoomModel, from place: Orbit.Place, size: CGSize, scale: CGFloat) -> UIImage? { Easel.draw { drawn(room, from: place, size: size, scale: scale) } }
    private static func drawn(_ room: RoomModel, from place: Orbit.Place, size: CGSize, scale: CGFloat) -> UIImage? {
        guard let renderer = renderer() else { return nil }
        let scene = SCNScene(), eye = SCNNode()
        furnish(scene, for: room)
        scene.rootNode.addChildNode(room.node)
        eye.camera = camera()
        eye.simdTransform = place.transform
        scene.rootNode.addChildNode(eye)
        room.see(from: place.eye, after: 100)
        renderer.scene = scene
        renderer.pointOfView = eye
        // Over nothing at all SceneKit makes glass white. So it is drawn on black and on white: how much the two differ is how much is seen through.
        let wide = Int(size.width * scale), high = Int(size.height * scale), paper = CGColorSpace(name: CGColorSpace.sRGB)!
        func dots(on colour: UIColor) -> CGContext? {
            scene.background.contents = colour
            let picture = renderer.snapshot(atTime: 0, with: CGSize(width: wide, height: high), antialiasingMode: .multisampling4X)
            guard let image = picture.cgImage, let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: paper, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
            return context
        }
        defer { room.node.removeFromParentNode(); renderer.scene = nil }
        guard let black = dots(on: .black), let white = dots(on: .white), let a = black.data?.assumingMemoryBound(to: UInt8.self), let b = white.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var air = false
        for i in stride(from: 0, to: wide * high * 4, by: 4) {
            let through = max(0, max(Int(b[i]) - Int(a[i]), max(Int(b[i + 1]) - Int(a[i + 1]), Int(b[i + 2]) - Int(a[i + 2])))), solid = UInt8(255 - through)
            // What is left on black is the colour already thinned by it.
            a[i] = min(a[i], solid); a[i + 1] = min(a[i + 1], solid); a[i + 2] = min(a[i + 2], solid); a[i + 3] = solid
            if solid == 0 { air = true }
        }
        // Round a room there is always some air. Without any, the phone has drawn nothing at all: the app was not in front.
        return !air ? nil : black.makeImage().map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
    }
}

/// A picture that says when its size changes.
final class StageView: SCNView {
    var onLayout: (CGSize) -> Void = { _ in }
    override func layoutSubviews() { super.layoutSubviews(); onLayout(bounds.size) }
    /// Light or dark is only known once the picture is on the screen.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { scene?.background.contents = UIColor(Theme.page).resolvedColor(with: traitCollection) }
    }
}

/// Passes each frame on without keeping anybody alive.
final class Ticker: NSObject {
    private let block: (CADisplayLink) -> Void
    init(_ block: @escaping (CADisplayLink) -> Void) { self.block = block }
    @objc func tick(_ link: CADisplayLink) { block(link) }
}
