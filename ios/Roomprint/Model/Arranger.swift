import QuartzCore
import SwiftUI

/// Something that can be added to a room. The shared logic holds the list, so the phone and
/// the Mac offer the same things: [name, kind, [width, height, depth], colour, how high it hangs?].
struct CatalogueItem: Decodable, Identifiable, Hashable {
    var name: String
    var kind: String
    var size: [Double]
    var colour: String
    var elevation: Double?
    var id: String { name }

    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        name = try list.decode(String.self)
        kind = try list.decode(String.self)
        size = try list.decode([Double].self)
        colour = try list.decode(String.self)
        elevation = list.isAtEnd ? nil : try list.decode(Double.self)
    }
    /// As the shared logic takes it.
    func json(size changed: [Double]? = nil) -> String {
        var parts: [String: Any] = ["kind": kind, "label": name.lowercased(), "size": changed ?? size]
        if !colour.isEmpty { parts["color"] = colour }
        if let elevation { parts["elevation"] = elevation }
        return (try? JSONSerialization.data(withJSONObject: parts)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
struct CatalogueGroup: Decodable, Identifiable {
    var title: String
    var items: [CatalogueItem]
    var id: String { title }
    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        title = try list.decode(String.self)
        items = try list.decode([CatalogueItem].self)
    }
}

/// Moving things about in a room: what stands where, what a finger is holding, and what can be undone.
///
/// The shared logic decides where a thing settles and what it is in the way of. This class
/// brings every thing there smoothly, so that a catch, an undo or a turn is seen, not just done.
@MainActor @Observable
final class Arranger {
    struct Thing: Decodable, Identifiable, Equatable {
        var id: String
        var name: String
        var kind: String
        var at: [Double]
        var yaw: Double
        var size: [Double]
        var base: Double
        var fill: String?
        var own: Bool
        var added: Bool
        var moved: Bool
        var look: [PlanStroke]
    }
    struct Warning: Decodable, Identifiable, Equatable {
        var id: String
        var other: String?
        var type: String
        var say: String
        var sayFt: String
        func text(_ units: Units) -> String { units == .m ? say : sayFt }
    }
    private struct State: Decodable { var things: [Thing]; var warnings: [Warning]; var undo: Int; var redo: Int; var changes: Int }
    private struct Move: Decodable {
        struct Guide: Decodable { var line: [[Double]]?; var with: String?; var wall: String? }
        struct Gap: Decodable { var m: Double; var s: String; var ft: String; var from: [Double]; var to: [Double]; var wall: Bool }
        struct Trouble: Decodable { var type: String; var other: String?; var say: String; var sayFt: String }
        var x: Double
        var z: Double
        var yaw: Double
        var caught: [Bool]
        var guides: [Guide]
        var gaps: [Gap]
        var trouble: [Trouble]
        var along: [String]
    }
    struct Pose: Equatable {
        var x: Double
        var z: Double
        var yaw: Double
        var point: CGPoint { CGPoint(x: x, y: z) }
    }
    private struct Hold { var id: String; var from: Pose; var grip: CGPoint; var along: [String: Pose]; var last: Move?; var turning: Bool; var caught = "" }

    private(set) var things: [Thing] = []
    private(set) var warnings: [Warning] = []
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// How many changes there are on top of the scan now, and on top of what was there at the start.
    private(set) var changes = 0
    var isChanged: Bool { canUndo }
    /// What the plan draws at this moment.
    private(set) var live = PlanLive(things: [])
    /// The thing that is picked: its name and what can be done with it are shown.
    var selected: String? { didSet { if selected != oldValue { showGaps(); if selected == nil { sizing = false }; onSelect(selected) } } }
    /// The sheet with its width, depth and height is up.
    var sizing = false
    /// What the thing in the hand is in the way of, in words.
    private(set) var trouble: (say: String, sayFt: String)?

    @ObservationIgnored private let session: ArrangeSession
    @ObservationIgnored private var hold: Hold?
    @ObservationIgnored private var shown: [String: Pose] = [:]
    @ObservationIgnored private var goal: [String: Pose] = [:]
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    /// Told each time a thing has moved a little on the screen, for the room in 3D.
    @ObservationIgnored var onPose: (String, Pose) -> Void = { _, _ in }
    /// Told when a thing has come, gone or changed its shape, so the room in 3D has to be made again.
    @ObservationIgnored var onShape: () -> Void = {}
    /// Told whenever something else is picked, wherever that was done, so the room in 3D lights up the same thing.
    @ObservationIgnored var onSelect: (String?) -> Void = { _ in }
    /// Told after every step.
    @ObservationIgnored var onStep: () -> Void = {}
    var isHolding: Bool { live.held != nil }

    init(roomJSON: String, editsJSON: String?) throws {
        session = try Core.screen.arrange(roomJSON: roomJSON, editsJSON: editsJSON)
        refresh(jump: true)
    }
    deinit { link?.invalidate() }

    func thing(_ id: String?) -> Thing? { id.flatMap { id in things.first { $0.id == id } } }
    /// The list of changes, as a design keeps it.
    var editsJSON: String { session.text("edits") ?? "[]" }
    /// The room as it stands now, for drawing it in 3D.
    var roomJSON: String? { session.text("roomText") }

    // MARK: A finger on a thing

    /// Takes hold of whatever is under a finger. What is picked already is easier to get hold of than the rest.
    func grab(_ p: CGPoint, reach: CGFloat) -> Bool {
        let shapes = live.things
        let mine = selected.flatMap { id in shapes.first { $0.id == id } }.flatMap { PlanScene.near(p, $0.points, reach) ? $0 : nil }
        guard let shape = mine ?? shapes.reversed().first(where: { PlanScene.inside(p, $0.points) }) ?? shapes.reversed().first(where: { PlanScene.near(p, $0.points, reach * 0.5) }), let id = shape.id, let now = shown[id] else { return false }
        begin(id, from: now, grip: CGPoint(x: now.x - p.x, y: now.z - p.y), turning: false)
        return true
    }
    /// Takes hold of this very thing, with the finger over `p`.
    func grab(_ id: String, at p: CGPoint) -> Bool {
        guard let now = shown[id] else { return false }
        begin(id, from: now, grip: CGPoint(x: now.x - p.x, y: now.z - p.y), turning: false)
        return true
    }
    /// Is this spot on what is picked, or close by?
    func isNear(_ p: CGPoint, reach: CGFloat) -> Bool { live.things.first { $0.id == selected }.map { PlanScene.near(p, $0.points, reach) } ?? false }
    private func begin(_ id: String, from now: Pose, grip: CGPoint, turning: Bool) {
        hold = Hold(id: id, from: now, grip: grip, along: [:], turning: turning)
        if selected != id { selected = id }
        live.held = id
        live.gaps = []
        Haptics.tap()
    }
    /// The finger is over `p` now. `reach` is how near something has to be, in metres, to catch.
    func move(_ p: CGPoint, reach: CGFloat) {
        guard let held = hold, !held.turning else { return }
        guard let answer = session.read("drag", held.id, p.x + held.grip.x, p.y + held.grip.y, reach, false, as: Move.self) else { return }
        follow(answer)
    }
    /// Two fingers have turned by `angle` radians since they came down.
    func twist() -> Bool {
        guard let id = selected, let now = shown[id] else { return false }
        begin(id, from: now, grip: .zero, turning: true)
        return true
    }
    func turn(_ angle: CGFloat) {
        guard let held = hold, held.turning, let answer = session.read("turning", held.id, held.from.yaw - angle * 180 / .pi, 5, as: Move.self) else { return }
        follow(answer)
    }

    private func follow(_ answer: Move) {
        guard var held = hold else { return }
        for id in answer.along where held.along[id] == nil { held.along[id] = goal[id] ?? shown[id] }
        // A little knock each time it catches on something new.
        let caught = answer.guides.map { ($0.wall ?? $0.with ?? "") }.joined(separator: "+") + (held.turning && answer.caught.first == true ? "\(Int(answer.yaw.rounded()))" : "")
        if caught != held.caught { if !caught.isEmpty { Haptics.pick() }; held.caught = caught }
        held.last = answer
        hold = held
        let pose = Pose(x: answer.x, z: answer.z, yaw: answer.yaw)
        goal[held.id] = near(pose, to: shown[held.id])
        for (id, was) in held.along { goal[id] = carried(was, from: held.from, to: pose) }
        live.guides = answer.guides.compactMap { $0.line?.map { CGPoint(x: $0[0], y: $0[1]) } }
        live.gaps = answer.gaps.map(Self.gap)
        live.trouble = answer.trouble.isEmpty ? [] : Set([held.id] + answer.trouble.compactMap(\.other))
        let first = answer.trouble.first.map { ($0.say, $0.sayFt) }
        if first?.0 != trouble?.say { trouble = first.map { (say: $0.0, sayFt: $0.1) } }
        wake()
    }
    /// Lets go: it stays where it settled.
    func drop() {
        guard let held = hold else { return }
        hold = nil
        live.held = nil
        live.guides = []
        trouble = nil
        if let last = held.last, session.does("put", held.id, last.x, last.z, last.yaw) { Haptics.tap() }
        refresh()
    }

    // MARK: What the buttons do

    func quarterTurn() { act { $0.does("turn", $1, 90) } }
    func remove() { act(shape: true) { $0.does("remove", $1) }; selected = nil }
    func resize(width: Double, height: Double, depth: Double) { act(shape: true) { $0.does("resize", $1, width, height, depth) } }
    func copy() {
        guard let id = selected, let made = session.text("again", id), !made.isEmpty else { return }
        Haptics.tap()
        arrive(made, from: shown[id])
    }
    func add(_ item: CatalogueItem, size: [Double]? = nil, near p: CGPoint) {
        guard let made = session.text("add", item.json(size: size), p.x, p.y), !made.isEmpty else { return }
        Haptics.done()
        arrive(made, from: nil)
    }
    /// Goes on from what was kept while the app was closed. It is one step, and can be undone.
    func resume(_ edits: String) {
        guard session.does("resume", edits) else { return }
        refresh()
        onShape()
    }
    func undo() { step("undo") }
    func redo() { step("redo") }

    private func act(shape: Bool = false, _ does: (ArrangeSession, String) -> Bool) {
        guard let id = selected, does(session, id) else { return }
        Haptics.tap()
        refresh()
        if shape { onShape() }
    }
    private func arrive(_ id: String, from: Pose?) {
        if let from { shown[id] = from }
        refresh()
        selected = id
        onShape()
    }
    private func step(_ name: String) {
        guard hold == nil else { return }
        let before = shapes
        guard session.does(name) else { return }
        Haptics.tap()
        refresh()
        if let id = selected, thing(id) == nil { selected = nil }
        if shapes != before { onShape() }
    }

    /// What there is, and how large and in which colour each is.
    private var shapes: [String] { things.map { "\($0.id) \($0.size) \($0.fill ?? "")" } }

    // MARK: Drawing it

    /// Reads the room again after a step, and lets everything glide to where it belongs now.
    private func refresh(jump: Bool = false) {
        guard let state = session.read("state", as: State.self) else { return }
        things = state.things
        warnings = state.warnings
        canUndo = state.undo > 0
        canRedo = state.redo > 0
        changes = state.changes
        live.names = Dictionary(things.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        live.trouble = Set(state.warnings.flatMap { [$0.id, $0.other].compactMap { $0 } }.filter { id in state.things.contains { $0.id == id } })
        var next: [String: Pose] = [:]
        for thing in things {
            let pose = Pose(x: thing.at[0], z: thing.at[1], yaw: thing.yaw)
            next[thing.id] = near(pose, to: shown[thing.id])
            if jump || shown[thing.id] == nil { shown[thing.id] = pose }
        }
        goal = next
        shown = shown.filter { next[$0.key] != nil }
        for (id, pose) in shown { onPose(id, pose) }
        draw()
        showGaps()
        wake()
        if !jump { onStep() }
    }
    private func showGaps() {
        guard hold == nil else { return }
        live.gaps = selected.flatMap { session.read("gaps", $0, as: [Move.Gap].self) }?.map(Self.gap) ?? []
    }
    private static func gap(_ g: Move.Gap) -> PlanLive.Gap {
        PlanLive.Gap(a: CGPoint(x: g.from[0], y: g.from[1]), b: CGPoint(x: g.to[0], y: g.to[1]), metres: g.s, feet: g.ft, wall: g.wall)
    }
    /// The same direction, the short way round from the one it has now.
    private func near(_ pose: Pose, to now: Pose?) -> Pose {
        guard let now else { return pose }
        var pose = pose
        pose.yaw += ((now.yaw - pose.yaw) / 360).rounded() * 360
        return pose
    }
    /// Where something that goes along ends up when what it belongs to has moved and turned.
    private func carried(_ p: Pose, from a: Pose, to b: Pose) -> Pose {
        let t = (b.yaw - a.yaw) * .pi / 180, dx = p.x - a.x, dz = p.z - a.z
        return Pose(x: b.x + dx * cos(t) + dz * sin(t), z: b.z - dx * sin(t) + dz * cos(t), yaw: p.yaw + b.yaw - a.yaw)
    }
    private func draw() {
        live.things = things.map { thing in
            let pose = shown[thing.id] ?? Pose(x: thing.at[0], z: thing.at[1], yaw: thing.yaw)
            return PlanScene.Shape(id: thing.id, points: Self.corners(pose, thing.size), closed: true, kind: thing.kind,
                                   fill: thing.fill.flatMap { $0.hasPrefix("#") && $0.count == 7 ? UInt32($0.dropFirst(), radix: 16) : nil },
                                   added: thing.added, at: pose.point, yaw: pose.yaw, look: thing.look, own: thing.own)
        }
    }
    private static func corners(_ p: Pose, _ size: [Double]) -> [CGPoint] {
        let a = p.yaw * .pi / 180, ux = cos(a) * size[0] / 2, uz = -sin(a) * size[0] / 2, vx = sin(a) * size[2] / 2, vz = cos(a) * size[2] / 2
        return [CGPoint(x: p.x - ux - vx, y: p.z - uz - vz), CGPoint(x: p.x + ux - vx, y: p.z + uz - vz), CGPoint(x: p.x + ux + vx, y: p.z + uz + vz), CGPoint(x: p.x - ux + vx, y: p.z - uz + vz)]
    }

    private func wake() {
        if link == nil {
            let made = CADisplayLink(target: Ticker { [weak self] in self?.tick($0) }, selector: #selector(Ticker.tick))
            made.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            made.add(to: .main, forMode: .common)
            link = made
        }
        if link?.isPaused == true { last = 0 }
        link?.isPaused = false
    }
    private func tick(_ link: CADisplayLink) {
        let seconds = last == 0 ? 1 / 120 : min(0.05, link.timestamp - last)
        last = link.timestamp
        let quick = UIAccessibility.isReduceMotionEnabled
        var moving = false
        for (id, to) in goal {
            guard let now = shown[id], now != to else { continue }
            // What is in the hand keeps up with the finger; everything else takes its time.
            let k = quick ? 1 : 1 - exp(-seconds * (hold?.id == id || hold?.along[id] != nil ? 46 : 15))
            var next = Pose(x: now.x + (to.x - now.x) * k, z: now.z + (to.z - now.z) * k, yaw: now.yaw + (to.yaw - now.yaw) * k)
            if abs(to.x - next.x) + abs(to.z - next.z) < 0.0004, abs(to.yaw - next.yaw) < 0.03 { next = to }
            shown[id] = next
            moving = true
            onPose(id, next)
        }
        if moving { draw() } else { link.isPaused = true }
    }
    /// The screen is closed: nothing moves any more.
    func stop() { link?.invalidate(); link = nil }
}
