import Foundation
import simd

/// Knows, while the scan is still running, which doors and windows no photo shows well enough to
/// be measured in, and asks for them.
///
/// A door's width and height are measured afterwards in the photos (`PhotoEdges`). That needs a few
/// that were taken from in front of it, near enough, with the whole of it in the picture. Whoever
/// walks round a room passes most doors sideways: in two real scans 15 of 20 doors and windows had
/// no such photo, none had three, and only 6 of the 20 could be measured at least one way. So a
/// photo is taken whenever one can be seen well and is still short of them, and whoever is near
/// one that is gets told.
///
/// Everything is in the scan's own coordinates: metres, y up. A camera looks along its own -z.
struct DoorSight {
    struct Door: Equatable {
        var id: UUID
        var isWindow: Bool
        /// Its middle, with x along its width, y up and z out of the wall.
        var pose: simd_float4x4
        var size: SIMD2<Float>
        var middle: SIMD3<Float> { SIMD3(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z) }
    }
    /// A wall from above, end to end (x and z).
    struct Wall: Equatable { var a: SIMD2<Float>, b: SIMD2<Float> }
    /// Focal lengths, centre and size of the picture as the sensor gives it, lying down.
    struct Camera {
        var pose: simd_float4x4
        var focal: SIMD2<Float>, centre: SIMD2<Float>, size: SIMD2<Float>
        var place: SIMD3<Float> { SIMD3(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z) }
    }

    /// How many good photos of one are enough.
    static let enough = 3
    /// From farther away than this an edge is too coarse in the picture, and from more than this far to the side the frame hides it.
    static let far: Float = 3.6, aside: Float = cos(48 * .pi / 180)

    enum Side: Equatable { case ahead, left, right, behind }
    /// What to ask for: to go and stand in front of it, or to step back because not all of it is in the picture.
    struct Tip: Equatable {
        var isWindow: Bool
        var side: Side
        var tooNear: Bool

        var words: String {
            let it = isWindow ? "window" : "door"
            if tooNear { return "Step back until the whole \(it) is in the picture." }
            let place: String
            switch side {
            case .ahead: place = "ahead"
            case .left: place = "on your left"
            case .right: place = "on your right"
            case .behind: place = "behind you"
            }
            return "Stand in front of the \(it) \(place) for a moment, to measure it."
        }
    }

    private(set) var doors: [Door] = []
    private var walls: [Wall] = []
    /// The cameras of the photos taken so far, and how many of them see each door well.
    private var cameras: [Camera] = []
    private var seen: [Int] = []
    private var known: [UUID: TimeInterval] = [:]           // since when there is this door
    private var asked: [UUID: TimeInterval] = [:]           // for how long it has been asked for
    private var asking: UUID?
    private var last: TimeInterval?

    /// What the scanner has made out by now. It moves doors about while it learns, so the photos are counted again.
    mutating func learn(_ doors: [Door], _ walls: [Wall], now: TimeInterval) {
        self.walls = walls
        guard doors != self.doors else { return }
        self.doors = doors
        seen = doors.map { door in cameras.reduce(0) { $0 + (Self.sees(door, $1) ? 1 : 0) } }
        for door in doors where known[door.id] == nil { known[door.id] = now }
    }
    mutating func took(_ camera: Camera) {
        cameras.append(camera)
        for n in doors.indices where Self.sees(doors[n], camera) { seen[n] += 1 }
    }
    /// How many good photos there are of a door.
    func photos(of id: UUID) -> Int { doors.firstIndex { $0.id == id }.map { seen[$0] } ?? 0 }
    /// Would a photo taken from here help one that is still short of them?
    func wants(_ camera: Camera) -> Bool { doors.indices.contains { seen[$0] < Self.enough && Self.sees(doors[$0], camera) } }

    /// Is the whole of it in this picture, from in front and near enough?
    static func sees(_ door: Door, _ camera: Camera) -> Bool { isFacing(door, camera) && holds(door, camera) }
    private static func isFacing(_ door: Door, _ camera: Camera) -> Bool {
        let way = door.middle - camera.place, flat = SIMD2(way.x, way.z), far = simd_length(flat), out = SIMD2(door.pose.columns.2.x, door.pose.columns.2.z)
        guard far > 0.5, far < Self.far, simd_length(out) > 0.5 else { return false }
        return abs(simd_dot(flat / far, simd_normalize(out))) > aside
    }
    private static func holds(_ door: Door, _ camera: Camera) -> Bool {
        let inverse = camera.pose.inverse
        for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] as [(Float, Float)] {
            let p = inverse * (door.pose * SIMD4(door.size.x * x, door.size.y * y, 0, 1)), z = -p.z
            guard z > 0.1 else { return false }
            let u = camera.focal.x * p.x / z + camera.centre.x, v = camera.centre.y - camera.focal.y * p.y / z
            // The foot of a door may be cut off a little: its width and its top still can be measured.
            let slack = camera.size * (y < 0 ? 0.06 : 0)
            guard u > -slack.x, v > -slack.y, u < camera.size.x + slack.x, v < camera.size.y + slack.y else { return false }
        }
        return true
    }

    /// Whom to ask for now. It is one that is near, in sight, known for a while and short of photos; once
    /// asked for it stays the one until it is done or left behind, and nobody is asked for the same one for long.
    mutating func tip(_ camera: Camera, now: TimeInterval) -> Tip? {
        let passed = min(0.5, max(0, now - (last ?? now)))
        last = now
        func near(_ n: Int) -> Float { let way = doors[n].middle - camera.place; return simd_length(SIMD2(way.x, way.z)) }
        func open(_ n: Int) -> Bool { seen[n] < Self.enough && (asked[doors[n].id] ?? 0) < 12 && now - (known[doors[n].id] ?? now) > 3 && isInSight(doors[n], from: camera) }
        var chosen = doors.firstIndex { $0.id == asking }.flatMap { open($0) && near($0) < 4.5 ? $0 : nil }
        if chosen == nil { chosen = doors.indices.filter { open($0) && near($0) < 3 }.min { near($0) < near($1) } }
        guard let n = chosen else { asking = nil; return nil }
        let door = doors[n]
        asking = door.id
        asked[door.id, default: 0] += passed
        let way = door.middle - camera.place, ahead = SIMD2(-camera.pose.columns.2.x, -camera.pose.columns.2.z), to = SIMD2(way.x, way.z)
        var side = Side.ahead
        // Held flat, the phone looks nowhere in particular.
        if simd_length(ahead) > 0.3, simd_length(to) > 0.1 {
            let f = simd_normalize(ahead), d = simd_normalize(to), forward = simd_dot(f, d), right = simd_dot(SIMD2(-f.y, f.x), d)
            side = forward > 0.8 ? .ahead : forward < -0.7 ? .behind : right > 0 ? .right : .left
        }
        return Tip(isWindow: door.isWindow, side: side, tooNear: side == .ahead && Self.isFacing(door, camera) && near(n) < 1.6 && !Self.holds(door, camera))
    }
    /// Nothing but its own wall stands between here and there.
    private func isInSight(_ door: Door, from camera: Camera) -> Bool {
        let from = SIMD2(camera.place.x, camera.place.z), to = SIMD2(door.middle.x, door.middle.z), way = to - from
        return !walls.contains { wall in
            let along = wall.b - wall.a, across = way.x * along.y - way.y * along.x
            guard abs(across) > 0.0001 else { return false }
            let start = wall.a - from, s = (start.x * along.y - start.y * along.x) / across, t = (start.x * way.y - start.y * way.x) / across
            // Where the way ends is the door itself, in the wall that it belongs to.
            return s > 0 && s * simd_length(way) < simd_length(way) - 0.3 && t > 0 && t < 1
        }
    }
}
