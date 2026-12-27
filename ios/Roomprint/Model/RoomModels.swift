import CoreGraphics
import Foundation
import SwiftUI

/// The parts of room.json the screens show. The file holds more; see FORMAT.md.
struct RoomDoc: Decodable {
    struct Thing: Decodable, Identifiable {
        var id: String
        var kind: String
        var label: String?
        var size: [Double]
        var center: [Double]
        var added: Bool?
        var confidence: String?
    }
    struct Photo: Decodable, Identifiable {
        var id: String
        var file: String
        var looking: String?
        var sees: [String]?
        var depth: Depth?
        struct Depth: Decodable { var file: String? }
        // Where its camera was, and how it saw.
        var cameraToRoom: [Double]?
        var intrinsics: [Double]?
        var imageSize: [Double]?
        var rotation: Double?
        var unplaced: Bool?
    }
    struct Ceiling: Decodable {
        var height: Double
        var places: Int?
    }
    var name: String
    var capturedAt: String?
    var objects: [Thing]
    var photos: [Photo]
    var ceiling: Ceiling?
}

struct RoomSummary: Decodable {
    /// How many sizes are known how well (see `measures` in the core).
    struct Sizes: Decodable {
        var checked: Int
        var lidar: Int
        var agrees: Int
        var differs: Int
        var rough: Int
        var backed: Int { lidar + agrees }
    }
    /// The name somebody gave the room, or what is in it: "Dining room", "Home".
    var title: String?
    var floorArea: Double
    var width: Double
    var depth: Double
    var ceilingHeight: Double?
    var walls: Int
    var doors: Int
    var windows: Int
    var openings: Int
    var objects: Int
    var photos: Int
    var sizes: Sizes?
}

/// The floor plan as a picture for a language model, laid out by the shared core (in pixels).
struct Plan: Decodable {
    struct Prim: Decodable {
        var t: String
        var pts: [[Double]]?
        var closed: Bool?
        var fill: String?
        var stroke: String?
        var sw: Double?
        var dash: [Double]?
        var x: Double?
        var y: Double?
        var s: String?
        var size: Double?
        var anchor: String?
        var bold: Bool?
    }
    var width: Double
    var height: Double
    var prims: [Prim]
}

/// The floor plan for a person, as the shared core lays it out: metres, a role for each
/// item in place of a colour, and an id on everything that can be tapped. See `drawing`
/// in roomprint-core.js.
struct Drawing: Decodable {
    struct Item: Decodable {
        var t: String
        var role: String?
        var id: String?
        var of: String?
        var key: String?
        var pts: [[Double]]?
        var closed: Bool?
        var kind: String?
        var fill: String?
        var added: Bool?
        var unsure: Bool?
        var x: Double?
        var z: Double?
        var s: String?
        var hide: Bool?
        var lines: [String]?
        var ft: String?
        var sub: String?
        var subFt: String?
        var area: String?
        var areaFt: String?
        var box: [Double]?
        var closer: [[Double]]?
        var w: Double?
        var h: Double?
        var a: [Double]?
        var b: [Double]?
        var out: [Double]?
        var sure: String?
        var deg: Double?
        var at: [Double]?
        var yaw: Double?
        var own: Bool?
        var face: [[Double]]?
        var look: [PlanStroke]?
        var turned: Lettering?
    }
    /// Where a room's name goes on a plan that stands on its side.
    struct Lettering: Decodable { var x: Double; var z: Double; var closer: [[Double]]? }
    var name: String
    var design: String?
    var bounds: [Double]
    /// How thick the walls are drawn.
    var thick: Double?
    /// How many points a metre takes on a phone that shows the whole plan, upright and on its side.
    var whole: [Double]?
    var items: [Item]
}

/// One stroke of a thing as it is drawn on a plan, in metres from the thing's own middle: x
/// across its width, z toward its front. See `symbol` in roomprint-core.js.
struct PlanStroke: Decodable, Equatable {
    enum Kind: String, Decodable { case box, oval, line, area }
    enum Tone: String, Decodable { case base, light, deep, dark }
    var s: Kind
    var p: [Double]
    var r: Double?
    var f: Tone?
    var thin: Bool?
    var dash: Bool?

    /// The stroke as a path, still in the thing's own metres.
    var path: Path {
        Path { path in
            switch s {
            case .box, .oval:
                guard p.count == 4 else { return }
                let rect = CGRect(x: p[0], y: p[1], width: max(0, p[2] - p[0]), height: max(0, p[3] - p[1]))
                if s == .oval { path.addEllipse(in: rect) } else if let r, r > 0 { path.addRoundedRect(in: rect, cornerSize: CGSize(width: r, height: r)) } else { path.addRect(rect) }
            case .line, .area:
                guard p.count >= 4 else { return }
                path.move(to: CGPoint(x: p[0], y: p[1]))
                for i in stride(from: 2, to: p.count - 1, by: 2) { path.addLine(to: CGPoint(x: p[i], y: p[i + 1])) }
                if s == .area { path.closeSubpath() }
            }
        }
    }
}

/// The same plan sorted into what is drawn in which order, with its points ready to use.
struct PlanScene {
    struct Shape: Equatable {
        var id: String?
        var points: [CGPoint]
        var closed: Bool
        var kind: String?
        var fill: UInt32?
        var added = false
        var unsure = false
        /// A thing also knows its middle, how it is turned, and the strokes it is drawn with.
        var at = CGPoint.zero
        var yaw = 0.0
        var look: [PlanStroke] = []
        /// Its fill is a colour a design gave it, not the usual one for its kind.
        var own = false
        /// Of a wall, a door or a window: its two ends on the side that was measured. How thick a wall is drawn is only a usual figure.
        var face: [CGPoint] = []

        /// From the thing's own metres (x across, z toward its front) to the room's.
        var placing: CGAffineTransform {
            let a = yaw * .pi / 180, c = cos(a), s = sin(a)
            return CGAffineTransform(a: c, b: -s, c: s, d: c, tx: at.x, ty: at.y)
        }
    }
    struct Name { var id: String; var at: CGPoint; var text: String; var room: CGSize; var hidden = false }
    struct Place {
        var id: String; var at: CGPoint; var name: String; var lines: [String]; var size: String; var sizeFt: String; var area: String; var areaFt: String; var box: CGRect
        typealias Closer = (zoom: CGFloat, at: CGPoint)
        /// Better places for the name once the plan is zoomed in this far, the nearest zoom first.
        var closer: [Closer] = []
        /// The same for a plan that stands on its side.
        var side: (at: CGPoint, closer: [Closer])?

        /// The zooms at which a name may change place, the same for every room.
        static let steps: [CGFloat] = [1.6, 2.5, 4]
        /// How many of those a zoom has passed. Coming back out, a step is given up a little
        /// later than it was taken, so a finger resting near one does not make names hop.
        static func level(zoom: CGFloat, was: Int) -> Int {
            var level = 0
            for (index, step) in steps.enumerated() where zoom >= (index < was ? step * 0.93 : step) { level = index + 1 }
            return level
        }
        /// Where the name is lettered, and how strongly. `level` runs from 0 (the whole plan)
        /// to 3 and moves smoothly from one whole number to the next, so on the way the name
        /// fades out of its old place while it comes up in the new one.
        func spots(level: CGFloat, turned: Bool = false) -> [(at: CGPoint, strength: Double)] {
            var first = at, better = closer
            if turned, let side { first = side.at; better = side.closer }
            var found: [(at: CGPoint, strength: Double)] = [(first, 1)]
            for stop in better {
                guard let index = Place.steps.firstIndex(where: { abs($0 - stop.zoom) < 0.01 }) else { continue }
                let share = Double(min(1, max(0, level - CGFloat(index))))
                guard share > 0 else { break }
                found = found.map { ($0.at, $0.strength * (1 - share)) }.filter { $0.strength > 0.01 }
                found.append((stop.at, share))
            }
            return found
        }
    }
    /// On paper the plan is larger against its lettering than on a phone, so a room's name may have a better place there:
    /// which of its places that is, as in `Place.spots(level:)`.
    func names(pointsPerMetre: CGFloat, lettering: CGFloat, turned: Bool) -> CGFloat {
        guard whole.count == 2, whole.allSatisfy({ $0 > 0 }) else { return 0 }
        return CGFloat(Place.level(zoom: pointsPerMetre / lettering / whole[turned ? 1 : 0], was: 0))
    }
    struct Dimension { var of: String?; var key: String; var a: CGPoint; var b: CGPoint; var out: CGVector; var metres: String; var feet: String; var sure: String }
    struct Spot { var id: String; var at: CGPoint; var degrees: Double
        /// For reading the plan aloud, as for the things on it.
        var part: Part { Part(id: id, name: "Photo \(id.drop { !$0.isNumber }), taken here", box: CGRect(x: at.x - 0.15, y: at.y - 0.15, width: 0.3, height: 0.3)) }
    }

    var bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// How thick the walls are drawn, in metres.
    var thick: CGFloat = 0.11
    /// How many points a metre takes on a phone that shows the whole plan, upright and on its side: the rooms' names are placed for that.
    var whole: [CGFloat] = []
    var floor: [Shape] = []
    var things: [Shape] = []
    var walls: [Shape] = []
    var gaps: [Shape] = []
    var doors: [Shape] = []
    var swings: [Shape] = []
    var windows: [Shape] = []
    var openings: [Shape] = []
    var names: [Name] = []
    var places: [Place] = []
    var dims: [Dimension] = []
    var spots: [Spot] = []

    init(_ drawing: Drawing) {
        if drawing.bounds.count == 4 {
            bounds = CGRect(x: drawing.bounds[0], y: drawing.bounds[1], width: drawing.bounds[2] - drawing.bounds[0], height: drawing.bounds[3] - drawing.bounds[1])
        }
        if let t = drawing.thick { thick = t }
        whole = (drawing.whole ?? []).map { CGFloat($0) }
        func point(_ p: [Double]?) -> CGPoint { p.map { $0.count > 1 ? CGPoint(x: $0[0], y: $0[1]) : .zero } ?? .zero }
        func closer(_ list: [[Double]]?) -> [Place.Closer] { (list ?? []).filter { $0.count == 3 }.map { (CGFloat($0[0]), CGPoint(x: $0[1], y: $0[2])) } }
        for item in drawing.items {
            switch item.t {
            case "poly":
                let hex = item.fill.flatMap { $0.hasPrefix("#") && $0.count == 7 ? UInt32($0.dropFirst(), radix: 16) : nil }
                let shape = Shape(id: item.id, points: (item.pts ?? []).map { point($0) }, closed: item.closed ?? true, kind: item.kind,
                                  fill: hex, added: item.added ?? false, unsure: item.unsure ?? false, at: point(item.at), yaw: item.yaw ?? 0, look: item.look ?? [], own: item.own ?? false,
                                  face: (item.face ?? []).map { point($0) })
                switch item.role {
                case "floor": floor.append(shape)
                case "thing": things.append(shape)
                case "wall": walls.append(shape)
                case "gap": gaps.append(shape)
                case "door": doors.append(shape)
                case "swing": swings.append(shape)
                case "window": windows.append(shape)
                case "opening": openings.append(shape)
                default: break
                }
            case "text":
                guard let id = item.id, let x = item.x, let z = item.z, let text = item.s else { continue }
                if item.role == "room" {
                    let b = item.box ?? [x, z, x, z]
                    places.append(Place(id: id, at: CGPoint(x: x, y: z), name: text, lines: item.lines ?? [text], size: item.sub ?? "", sizeFt: item.subFt ?? "",
                                        area: item.area ?? "", areaFt: item.areaFt ?? "", box: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]),
                                        closer: closer(item.closer), side: item.turned.map { (CGPoint(x: $0.x, y: $0.z), closer($0.closer)) }))
                } else {
                    names.append(Name(id: id, at: CGPoint(x: x, y: z), text: text, room: CGSize(width: item.w ?? 0, height: item.h ?? 0), hidden: item.hide ?? false))
                }
            case "dim":
                let out = item.out ?? [0, 0]
                dims.append(Dimension(of: item.of, key: item.key ?? "", a: point(item.a), b: point(item.b), out: CGVector(dx: out[0], dy: out.count > 1 ? out[1] : 0),
                                      metres: item.s ?? "", feet: item.ft ?? "", sure: item.sure ?? "scan"))
            case "spot":
                if let id = item.id, let x = item.x, let z = item.z { spots.append(Spot(id: id, at: CGPoint(x: x, y: z), degrees: item.deg ?? 0)) }
            default: break
            }
        }
        // Where two names would touch, the bigger thing keeps its name.
        names.sort { $0.room.width * $0.room.height > $1.room.width * $1.room.height }
    }

    /// One thing a finger can pick, with what to call it and the box it fills, in metres.
    struct Part: Identifiable { var id: String; var name: String; var box: CGRect }
    /// Everything that can be picked, the biggest first, so that small things lie on top of
    /// the rooms they stand in. For reading the plan aloud and for telling a test where to tap.
    var parts: [Part] { parts(with: things, names: Dictionary(names.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })) }
    /// The same with other things in the room, or the same ones elsewhere, while it is being arranged.
    func parts(with things: [Shape], names called: [String: String]) -> [Part] {
        func box(_ points: [CGPoint]) -> CGRect {
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .zero }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        func number(_ id: String) -> String { id.split(separator: "-").last.map(String.init) ?? "" }
        var all = places.map { Part(id: $0.id, name: $0.name, box: $0.box) }
        all += walls.compactMap { wall in wall.id.map { Part(id: $0, name: "Wall " + number($0), box: box(wall.points)) } }
        all += gaps.compactMap { gap in
            gap.id.map { Part(id: $0, name: (gap.kind == "opening" ? "Open doorway " : gap.kind == "window" ? "Window " : "Door ") + number($0), box: box(gap.points)) }
        }
        all += things.compactMap { thing in thing.id.map { Part(id: $0, name: called[$0] ?? "Thing", box: box(thing.points)) } }
        return all
    }

    /// How a door, a window or an open doorway is marked on paper: "window-2" is W2.
    static func mark(_ id: String) -> String? {
        let parts = id.split(separator: "-")
        guard parts.count == 2, let sign = ["window": "W", "door": "D", "opening": "O"][String(parts[0])] else { return nil }
        return sign + parts[1]
    }

    /// What is under a finger at `p` (in metres), reaching `reach` metres around it: a photo
    /// spot, a door or window, a thing, a wall, or the room itself. Nil on bare paper.
    /// While a room is being arranged only its things can be picked, and they are where `moved` says.
    func hit(_ p: CGPoint, reach: CGFloat, spots shown: [Spot], things moved: [Shape]? = nil) -> String? {
        if let moved { return (moved.reversed().first { Self.inside(p, $0.points) } ?? moved.reversed().first { Self.near(p, $0.points, reach) })?.id }
        if let spot = shown.min(by: { Self.distance($0.at, p) < Self.distance($1.at, p) }), Self.distance(spot.at, p) <= reach { return spot.id }
        if let gap = gaps.first(where: { Self.near(p, $0.points, reach * 0.7) }) { return gap.id }
        if let thing = things.reversed().first(where: { Self.inside(p, $0.points) }) { return thing.id }
        if let wall = walls.first(where: { Self.near(p, $0.points, reach * 0.55) }) { return wall.id }
        if let thing = things.reversed().first(where: { Self.near(p, $0.points, reach * 0.5) }) { return thing.id }
        return places.filter { $0.box.contains(p) }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }?.id
    }

    /// The photo spots that are far enough apart to be told apart when a metre is `scale`
    /// points long. A walk round a room leaves a spot every few steps; zooming in brings
    /// out the ones in between.
    func spots(apart gap: CGFloat, scale: CGFloat) -> [Spot] {
        let least = gap / max(scale, 0.001)
        var kept: [Spot] = []
        for spot in spots where !kept.contains(where: { Self.distance($0.at, spot.at) < least }) { kept.append(spot) }
        return kept
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    static func inside(_ p: CGPoint, _ poly: [CGPoint]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
        let t = l2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
    static func near(_ p: CGPoint, _ poly: [CGPoint], _ reach: CGFloat) -> Bool {
        guard poly.count > 1 else { return false }
        if inside(p, poly) { return true }
        for i in poly.indices where distance(p, toSegment: poly[i], poly[(i + 1) % poly.count]) <= reach { return true }
        return false
    }
}

/// One line of "what happened" after a list of changes was applied.
struct EditLogLine: Decodable, Identifiable {
    var ok: Bool
    var message: String
    /// The same for a person: names in place of ids, lengths in metres (`say`) or in feet.
    var say: String
    var sayFt: String
    var id: String { message + (ok ? "" : "!") }

    func text(_ units: Units) -> String {
        let words = units == .m ? say : sayFt
        return ok ? words : "Not done: " + words.prefix(1).lowercased() + words.dropFirst()
    }
}
struct EditWarning: Decodable, Identifiable {
    var message: String
    var say: String
    var sayFt: String
    var id: String { message }
    func text(_ units: Units) -> String { units == .m ? say : sayFt }
}
