import MetalKit
import SceneKit
import simd
#if canImport(UIKit)
import UIKit
#else          // the Mac's tool is built from this file too (tools/surfaces.sh)
import AppKit
typealias UIColor = NSColor
typealias UIImage = NSImage
#endif

/// The room in three dimensions, as the shared shapes file lays it out (see roomprint-shapes.js).
struct RoomShape: Decodable {
    /// What a part is made of.
    struct Stuff: Decodable, Hashable {
        var c: String
        var r: Double?
        var m: Double?
        var e: String?
        var ei: Double?
        var two: Bool?
        var plain: Bool?
    }
    struct Part: Decodable {
        var t: String
        var s: [Float]?
        var r: Float?
        var r0: Float?
        var r1: Float?
        var h: Float?
        var n: Int?
        var up: Int?
        var open: Bool?
        var k: [Float]?
        var o: [Float]?
        var e: [Float]?
        var yxz: Bool?
        var p: [Float]
        var m: Stuff
    }
    struct Hole: Decodable {
        var id: String
        var fill: String?
        var x0: Float
        var x1: Float
        var y0: Float
        var y1: Float
    }
    struct Wall: Decodable {
        var id: String
        var at: [Float]
        var yaw: Float
        var c: String
        var sign: Float
        var out: [Float]
        var grow: [Float]
        var x0: Float
        var x1: Float
        var y0: Float
        var y1: Float
        var holes: [Hole]
        /// A design gave it its colour, so no photo is put on it.
        var own: Bool?
    }
    struct Thing: Decodable {
        var id: String
        var at: [Float]
        var yaw: Float
        var size: [Float]
        var parts: [Part]
        var own: Bool?
        /// The scanned thing this one is a copy of, which it looks like.
        var like: String?
    }
    struct Floor: Decodable {
        var outline: [[Double]]
        var c: String
        var own: Bool?
    }
    var bounds: [Float]
    var top: Float
    var thick: Float
    var floor: Floor
    var walls: [Wall]
    var things: [Thing]

    /// The middle of the room on the floor, and how far it reaches.
    var middle: SIMD3<Float> { SIMD3((bounds[0] + bounds[2]) / 2, 0, (bounds[1] + bounds[3]) / 2) }
    var width: Float { max(0.5, bounds[2] - bounds[0]) }
    var depth: Float { max(0.5, bounds[3] - bounds[1]) }
}

/// Triangles for one node: every vertex once, and a list of triangles for each material, so a
/// whole sofa is drawn in two or three strokes.
private struct Mesh {
    private var points: [SIMD3<Float>] = []
    private var normals: [SIMD3<Float>] = []
    private var spots: [SIMD2<Float>] = []          // where on its picture a vertex is, 0...1 from the top left
    private var shades: [Float] = []          // how much of the light gets there: less in a corner
    private var faces: [[UInt32]] = []
    /// Tells how much light gets to a place, 0...1. Nothing is darker than elsewhere when it is not set.
    var light: ((SIMD3<Float>) -> Float)?

    /// One side of something in another material than the rest: a part of a picture (left, top, right, bottom), or a colour.
    struct Print { var stuff: Int; var rect = SIMD4<Float>.zero }

    /// How a part is stretched, moved, turned and put in place.
    struct Place {
        var k = SIMD3<Float>(repeating: 1), o = SIMD3<Float>.zero, turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), p = SIMD3<Float>.zero
        init() {}
        init(_ part: RoomShape.Part) {
            func three(_ v: [Float]?, _ other: SIMD3<Float>) -> SIMD3<Float> { v.map { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : other } ?? other }
            k = three(part.k, SIMD3(repeating: 1))
            o = three(part.o, .zero)
            p = three(part.p, .zero)
            if let e = part.e, e.count == 3 {
                let x = simd_quatf(angle: e[0], axis: [1, 0, 0]), y = simd_quatf(angle: e[1], axis: [0, 1, 0]), z = simd_quatf(angle: e[2], axis: [0, 0, 1])
                turn = part.yxz == true ? y * x * z : x * y * z
            }
        }
    }

    private mutating func vertex(_ point: SIMD3<Float>, _ normal: SIMD3<Float>, _ place: Place, _ spot: SIMD2<Float> = .zero) -> UInt32 {
        points.append(place.p + place.turn.act(place.o + place.k * point))
        shades.append(light?(points[points.count - 1]) ?? 1)
        normals.append(simd_normalize(place.turn.act(normal / place.k)))
        spots.append(spot)
        return UInt32(points.count - 1)
    }
    private mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ stuff: Int) {
        while faces.count <= stuff { faces.append([]) }
        faces[stuff].append(contentsOf: [a, b, c])
    }
    /// A flat piece with four corners. Whichever way round they are given, it faces along `normal`.
    mutating func quad(_ corners: [SIMD3<Float>], _ normal: SIMD3<Float>, _ stuff: Int, _ place: Place = Place(), on spots: [SIMD2<Float>]? = nil) {
        let i = corners.indices.map { vertex(corners[$0], normal, place, spots?[$0] ?? .zero) }
        if simd_dot(simd_cross(corners[1] - corners[0], corners[2] - corners[0]), normal) >= 0 { triangle(i[0], i[1], i[2], stuff); triangle(i[0], i[2], i[3], stuff) }
        else { triangle(i[0], i[2], i[1], stuff); triangle(i[0], i[3], i[2], stuff) }
    }

    /// A box. Its edges are a little rounded, as those of real things are, so that they catch the light.
    mutating func box(_ s: SIMD3<Float>, _ stuff: Int, _ place: Place) { soft(s, min(0.007, s.min() * 0.2), stuff, place, fine: false) }

    /// An outline without its first corner told twice, and going round so that its area comes out positive.
    private static func ring(_ outline: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var ring = outline
        if ring.count > 1, simd_distance(ring[0], ring[ring.count - 1]) < 1e-4 { ring.removeLast() }
        guard ring.count > 2 else { return [] }
        var area: Float = 0
        for (a, b) in zip(ring, ring.dropFirst() + ring.prefix(1)) { area += a.x * b.y - b.x * a.y }
        return area < 0 ? ring.reversed() : ring
    }
    /// A flat piece with any outline (x, z) at the height `y`, seen only from below.
    mutating func lid(_ outline: [SIMD2<Float>], y: Float, _ stuff: Int, spot: (SIMD2<Float>) -> SIMD2<Float>) {
        let ring = Self.ring(outline)
        guard !ring.isEmpty else { return }
        let low = ring.map { vertex(SIMD3($0.x, y, $0.y), [0, -1, 0], Place(), spot($0)) }
        for t in Self.triangles(ring) { triangle(low[t.0], low[t.1], low[t.2], stuff) }
    }
    /// A flat piece with any outline (x, z), facing up at `y` and down at `y - thick`, with its rim.
    mutating func slab(_ outline: [SIMD2<Float>], y: Float, thick: Float, _ top: Int, _ rest: Int, spot: (SIMD2<Float>) -> SIMD2<Float>) {
        let ring = Self.ring(outline)
        guard !ring.isEmpty else { return }
        let high = ring.map { vertex(SIMD3($0.x, y, $0.y), [0, 1, 0], Place(), spot($0)) }, low = ring.map { vertex(SIMD3($0.x, y - thick, $0.y), [0, -1, 0], Place()) }
        for t in Self.triangles(ring) { triangle(high[t.0], high[t.2], high[t.1], top); triangle(low[t.0], low[t.1], low[t.2], rest) }
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count], d = b - a
            guard simd_length(d) > 1e-5 else { continue }
            quad([SIMD3(a.x, y, a.y), SIMD3(b.x, y, b.y), SIMD3(b.x, y - thick, b.y), SIMD3(a.x, y - thick, a.y)], simd_normalize(SIMD3(d.y, 0, -d.x)), rest)
        }
    }
    /// Cuts an outline into triangles, one ear after the other. The outline goes round so that its area comes out positive.
    private static func triangles(_ p: [SIMD2<Float>]) -> [(Int, Int, Int)] {
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var left = Array(p.indices), out: [(Int, Int, Int)] = []
        while left.count > 3 {
            var cut: Int?
            for i in left.indices {
                let a = left[(i + left.count - 1) % left.count], b = left[i], c = left[(i + 1) % left.count]
                guard cross(p[a], p[b], p[c]) > 1e-9 else { if abs(cross(p[a], p[b], p[c])) <= 1e-9 { cut = i; break }; continue }
                if !left.contains(where: { q in q != a && q != b && q != c && cross(p[a], p[b], p[q]) > 0 && cross(p[b], p[c], p[q]) > 0 && cross(p[c], p[a], p[q]) > 0 }) { cut = i; break }
            }
            let i = cut ?? 0, a = left[(i + left.count - 1) % left.count], b = left[i], c = left[(i + 1) % left.count]
            if cross(p[a], p[b], p[c]) > 1e-9 { out.append((a, b, c)) }
            left.remove(at: i)
        }
        out.append((left[0], left[1], left[2]))
        return out
    }

    /// A box with rounded edges: each side is a grid whose outer rows are bent round the edge.
    /// `prints` lays a part of a picture over a side, seen from straight in front of it: 0 right, 1 left, 2 top, 3 bottom, 4 front, 5 back.
    mutating func soft(_ s: SIMD3<Float>, _ radius: Float, _ stuff: Int, _ place: Place, prints: [Int: Print] = [:], fine: Bool = true) {
        let h = s / 2, r = max(0.0002, min(radius, s.min() / 2.01)), inner = simd_max(h - r, .zero), n = fine ? 6 : 3
        func steps(_ half: Float) -> [Float] { fine ? [-half, -half + r * 0.35, -half + r, 0, half - r, half - r * 0.35, half] : [-half, -half + r, half - r, half] }
        for a in 0..<3 {
            let u = (a + 1) % 3, v = (a + 2) % 3, su = steps(h[u]), sv = steps(h[v])
            for side in [Float(1), -1] {
                var rows: [[UInt32]] = []
                let print = prints[a * 2 + (side > 0 ? 0 : 1)], stuff = print?.stuff ?? stuff
                /// To the right and down, as someone who looks at this side has it.
                func spot(_ p: SIMD3<Float>) -> SIMD2<Float> {
                    guard let r = print?.rect else { return .zero }
                    let q = SIMD3(p.x / s.x, p.y / s.y, p.z / s.z) + 0.5
                    let u: Float, w: Float
                    switch a {
                    case 0: u = side > 0 ? 1 - q.z : q.z; w = 1 - q.y
                    case 1: u = q.x; w = side > 0 ? q.z : 1 - q.z
                    default: u = side > 0 ? q.x : 1 - q.x; w = 1 - q.y
                    }
                    return SIMD2(r.x + (r.z - r.x) * u, r.y + (r.w - r.y) * w)
                }
                for j in 0...n {
                    rows.append((0...n).map { i in
                        var p = SIMD3<Float>.zero
                        p[a] = side * h[a]; p[u] = su[i]; p[v] = sv[j]
                        let c = simd_clamp(p, -inner, inner)
                        var d = p - c
                        if simd_length_squared(d) < 1e-12 { d = .zero; d[a] = side }
                        d = simd_normalize(d)
                        return vertex(c + d * r, d, place, spot(c + d * r))
                    })
                }
                for j in 0..<n { for i in 0..<n {
                    let q = [rows[j][i], rows[j][i + 1], rows[j + 1][i + 1], rows[j + 1][i]]
                    if side > 0 { triangle(q[0], q[1], q[2], stuff); triangle(q[0], q[2], q[3], stuff) }
                    else { triangle(q[0], q[2], q[1], stuff); triangle(q[0], q[3], q[2], stuff) }
                } }
            }
        }
    }

    /// A cylinder, or a cone when its two ends are not as wide as each other.
    mutating func tube(bottom r0: Float, top r1: Float, height h: Float, sides n: Int, open: Bool, _ stuff: Int, _ place: Place) {
        let slope = (r0 - r1) / max(h, 1e-5)
        var low: [UInt32] = [], high: [UInt32] = []
        let ring = (0...n).map { i -> SIMD2<Float> in let a = Float(i) / Float(n) * 2 * .pi; return SIMD2(sin(a), cos(a)) }
        for d in ring {
            let normal = simd_normalize(SIMD3(d.x, slope, d.y))
            low.append(vertex(SIMD3(d.x * r0, -h / 2, d.y * r0), normal, place))
            high.append(vertex(SIMD3(d.x * r1, h / 2, d.y * r1), normal, place))
        }
        for i in 0..<n { triangle(low[i], low[i + 1], high[i + 1], stuff); if r1 > 0 { triangle(low[i], high[i + 1], high[i], stuff) } }
        guard !open else { return }
        for (r, y, up) in [(r0, -h / 2, Float(-1)), (r1, h / 2, Float(1))] where r > 0 {
            let normal = SIMD3<Float>(0, up, 0), middle = vertex(SIMD3(0, y, 0), normal, place), rim = ring.map { vertex(SIMD3($0.x * r, y, $0.y * r), normal, place) }
            for i in 0..<n { if up > 0 { triangle(middle, rim[i], rim[i + 1], stuff) } else { triangle(middle, rim[i + 1], rim[i], stuff) } }
        }
    }

    mutating func ball(_ r: Float, around n: Int, up m: Int, _ stuff: Int, _ place: Place) {
        var rows: [[UInt32]] = []
        for j in 0...m {
            let f = Float(j) / Float(m) * .pi
            rows.append((0...n).map { i in
                let a = Float(i) / Float(n) * 2 * .pi, d = SIMD3<Float>(sin(f) * sin(a), cos(f), sin(f) * cos(a))
                return vertex(d * r, d, place)
            })
        }
        for j in 0..<m { for i in 0..<n {
            triangle(rows[j + 1][i], rows[j + 1][i + 1], rows[j][i + 1], stuff)
            triangle(rows[j + 1][i], rows[j][i + 1], rows[j][i], stuff)
        } }
    }

    mutating func add(_ part: RoomShape.Part, _ stuff: Int) {
        let place = Place(part)
        switch part.t {
        case "box": if let s = part.s, s.count == 3 { box(SIMD3(s[0], s[1], s[2]), stuff, place) }
        case "soft": if let s = part.s, s.count == 3 { soft(simd_max(SIMD3(s[0], s[1], s[2]), SIMD3(repeating: 0.004)), part.r ?? 0.02, stuff, place) }
        case "tube": tube(bottom: part.r0 ?? 0, top: part.r1 ?? 0, height: part.h ?? 0, sides: max(3, part.n ?? 24), open: part.open == true, stuff, place)
        case "ball": ball(part.r ?? 0, around: max(3, part.n ?? 16), up: max(2, part.up ?? 10), stuff, place)
        default: break
        }
    }

    func geometry(_ materials: [SCNMaterial]) -> SCNGeometry {
        func source(_ list: [SIMD3<Float>], _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data: list.withUnsafeBytes { Data($0) }, semantic: semantic, vectorCount: list.count, usesFloatComponents: true,
                              componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
        }
        let used = faces.indices.filter { !faces[$0].isEmpty }
        let where_ = SCNGeometrySource(data: spots.withUnsafeBytes { Data($0) }, semantic: .texcoord, vectorCount: spots.count, usesFloatComponents: true,
                                       componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD2<Float>>.stride)
        var sources = [source(points, .vertex), source(normals, .normal), where_]
        if light != nil { sources.append(source(shades.map { SIMD3(repeating: $0) }, .color)) }
        let geometry = SCNGeometry(sources: sources, elements: used.map { i in
            SCNGeometryElement(data: faces[i].withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: faces[i].count / 3, bytesPerIndex: 4)
        })
        geometry.materials = used.map { materials[$0] }
        return geometry
    }
}

/// The pictures of a scan's real surfaces, as `Surfaces` made them (see surfaces.json in
/// FORMAT.md): read once, away from the main thread, and then shared by every model of the room.
final class RoomSurfaces: @unchecked Sendable {
    private struct File: Decodable {
        struct Sheet: Decodable { var id: String?; var side: String?; var file: String?; var at: [Float]?; var size: [Float]; var seen: Float; var color: String? }
        struct Opening: Decodable { var id: String; var side: String?; var seen: Float; var covered: Bool?; var color: String? }
        struct Thing: Decodable { struct Face: Decodable { var at: [Float]; var size: [Float] }; var id: String; var color: String?; var top: String?; var faces: [String: Face]? }
        struct Fronts: Decodable { var file: String; var pixels: [Float] }
        struct Usual: Decodable { var wall: String?; var door: String?; var floor: String? }
        var format: String
        var photos: Int?          // how many they were made from; 0 when none showed anything
        var floor: Sheet?
        var walls: [Sheet]
        var openings: [Opening]
        var things: [Thing]
        var fronts: Fronts?
        var usual: Usual?
    }
    struct Sheet { var picture: Any?; var at: SIMD2<Float>; var size: SIMD2<Float>; var color: String? }
    struct Opening { var seen: Float; var covered: Bool; var color: String? }

    /// The colours the photos show, by id, as the shapes file takes them.
    let seen: String
    let floor: Sheet?
    fileprivate let walls: [String: Sheet], openings: [String: Opening], things: [String: [String: SIMD4<Float>]], fronts: Any?, tops: [String: String], usual: (wall: String?, door: String?)

    /// What a wall looks like. A picture of another size is of another wall: the plan has been worked out anew, and its pictures are still to come.
    fileprivate func picture(of wall: RoomShape.Wall, back: Bool = false) -> Any? {
        guard let sheet = walls[wall.id + (back ? ".back" : "")], abs(sheet.size.x - (wall.x1 - wall.x0)) < 0.05, abs(sheet.size.y - (wall.y1 - wall.y0)) < 0.05 else { return nil }
        return sheet.picture
    }

    private struct Kept { weak var it: RoomSurfaces?; let made: Date }
    nonisolated(unsafe) private static var kept: [String: Kept] = [:]
    private static let gate = NSLock()

    /// When the pictures in a scan's folder were made. Nil when there are none.
    static func made(in folder: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("surfaces.json").path))?[.modificationDate] as? Date
    }
    /// The pictures of a scan, read once for as long as any model of the room is using them. Nil
    /// when none have been made. Takes a moment the first time: not for the main thread.
    static func of(_ folder: URL) -> RoomSurfaces? {
        guard let made = made(in: folder) else { return nil }
        gate.lock(); defer { gate.unlock() }
        if let have = kept[folder.path], have.made == made, let it = have.it { return it }
        let it = RoomSurfaces(folder)
        kept = kept.filter { $0.value.it != nil }
        if let it { kept[folder.path] = Kept(it: it, made: made) }
        return it
    }

    /// Reads the pictures in a scan's folder. `files`: they stay files, for a model that is written
    /// into a file itself; it is slower to draw from them.
    init?(_ folder: URL, files: Bool = false) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("surfaces.json")), let file = try? JSONDecoder().decode(File.self, from: data), file.format == "roomprint-surfaces", file.photos != 0 else { return nil }
        // They go to the graphics chip here and now, so the first picture of the room does not wait for them.
        let loader = files ? nil : MTLCreateSystemDefaultDevice().map(MTKTextureLoader.init), lock = NSLock()
        var ready: [String: Any] = [:]
        let names = Array(Set([file.floor?.file, file.fronts?.file].compactMap { $0 } + file.walls.compactMap(\.file)))
        if files { for name in names where Whole.picture(folder.appendingPathComponent(name)) { ready[name] = folder.appendingPathComponent(name) } } else { DispatchQueue.concurrentPerform(iterations: names.count) { i in
            let file = folder.appendingPathComponent(names[i])
            guard Whole.picture(file), let made = try? loader?.newTexture(URL: file, options: [.generateMipmaps: true, .SRGB: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue]) else { return }
            lock.lock(); ready[names[i]] = made; lock.unlock()
        } }
        func sheet(_ s: File.Sheet) -> Sheet? { s.size.count == 2 ? Sheet(picture: s.file.flatMap { ready[$0] }, at: s.at.flatMap { $0.count == 2 ? SIMD2($0[0], $0[1]) : nil } ?? .zero, size: SIMD2(s.size[0], s.size[1]), color: s.color) : nil }
        floor = file.floor.flatMap(sheet)
        walls = Dictionary(file.walls.compactMap { w in sheet(w).map { ((w.id ?? "") + (w.side == "back" ? ".back" : ""), $0) } }, uniquingKeysWith: { a, _ in a })
        openings = Dictionary(file.openings.map { ($0.id + ($0.side == "back" ? ".back" : ""), Opening(seen: $0.seen, covered: $0.covered == true, color: $0.color)) }, uniquingKeysWith: { a, _ in a })
        let wide = file.fronts?.pixels.first ?? 1, high = file.fronts?.pixels.last ?? 1
        // Half a dot in from the edge, so that nothing of the picture beside it shows.
        things = Dictionary(file.things.map { t in (t.id, (t.faces ?? [:]).compactMapValues { f in f.at.count == 2 && f.size.count == 2 ? SIMD4((f.at[0] + 0.5) / wide, (f.at[1] + 0.5) / high, (f.at[0] + f.size[0] - 0.5) / wide, (f.at[1] + f.size[1] - 0.5) / high) : nil }) }, uniquingKeysWith: { a, _ in a })
        fronts = file.fronts.flatMap { ready[$0.file] }
        tops = Dictionary(file.things.compactMap { t in t.top.map { (t.id, $0) } }, uniquingKeysWith: { a, _ in a })
        usual = (file.usual?.wall, file.usual?.door)
        var colours: [String: String] = [:]
        if let c = file.floor?.color { colours["floor"] = c }
        for w in file.walls where w.side != "back" { if let id = w.id { colours[id] = w.color } }
        for t in file.things { colours[t.id] = t.color }
        seen = (try? JSONSerialization.data(withJSONObject: colours)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    /// Empty pictures on everything that can have one: for a room that is only drawn so that the phone learns how.
    init(blankFor shape: RoomShape) {
        let kind = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: 4, height: 4, mipmapped: true)
        kind.usage = .shaderRead
        let picture = MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: kind), glass = shape.walls.flatMap(\.holes).first { $0.fill == "glass" }?.id
        floor = Sheet(picture: picture, at: SIMD2(shape.bounds[0], shape.bounds[1]), size: SIMD2(shape.width, shape.depth))
        walls = Dictionary(shape.walls.flatMap { w in ["", ".back"].map { (w.id + $0, Sheet(picture: picture, at: .zero, size: SIMD2(w.x1 - w.x0, w.y1 - w.y0))) } }, uniquingKeysWith: { a, _ in a })
        // One window has a curtain, the others can be looked through.
        openings = Dictionary(shape.walls.flatMap(\.holes).flatMap { h in ["", ".back"].map { (h.id + $0, Opening(seen: 1, covered: h.id == glass)) } }, uniquingKeysWith: { a, _ in a })
        things = Dictionary(shape.things.map { ($0.id, ["front": SIMD4(0, 0, 1, 1)]) }, uniquingKeysWith: { a, _ in a })
        fronts = picture
        tops = [:]
        usual = (nil, nil)
        seen = "{}"
    }
}

/// The room as something to look at: on a page of its own, or small on a table. Building it
/// takes no screen, so it is done off the main thread; once it is in a picture it is only
/// touched by whoever draws that picture.
final class RoomModel: @unchecked Sendable {
    let shape: RoomShape
    /// The photos on it; nil when it is drawn in plain colours.
    let surfaces: RoomSurfaces?
    /// The two ways a room can look.
    enum Look: String, CaseIterable { case plain, real }
    var look: Look { surfaces == nil ? .plain : .real }
    let node = SCNNode()
    private var walls: [(node: SCNNode, middle: SIMD3<Float>, out: SIMD3<Float>)] = []
    private(set) var things: [String: SCNNode] = [:]
    private var marked: String?
    private var frame: SCNNode?

    /// With `surfaces` the floor, the walls and the fronts of the furniture look as they do in the photos.
    init(_ shape: RoomShape, surfaces: RoomSurfaces? = nil) {
        self.shape = shape
        self.surfaces = surfaces
        node.addChildNode(Self.floor(shape, surfaces))
        for wall in shape.walls {
            let made = Self.wall(wall, thick: shape.thick, surfaces)
            walls.append((made, SIMD3(wall.at[0], (wall.y0 + wall.y1) / 2, wall.at[1]), SIMD3(wall.out[0], 0, wall.out[1])))
            node.addChildNode(made)
        }
        let floor = shape.floor.outline.filter { $0.count >= 2 }.map { SIMD2(Float($0[0]), Float($0[1])) }
        for thing in shape.things {
            let made = Self.thing(thing, surfaces, on: floor)
            things[thing.id] = made
            node.addChildNode(made)
        }
    }

    /// Takes the place of another version of the same room: what is in both goes over from where it was,
    /// what is new grows, and what is gone sinks away.
    func take(over old: RoomModel) {
        for (id, node) in things {
            let place = node.simdPosition, turn = node.simdOrientation
            if let was = old.things[id] { node.simdPosition = was.simdPosition; node.simdOrientation = was.simdOrientation } else { node.simdScale = SIMD3(repeating: 0.02) }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.7
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.1, 1)
            node.simdPosition = place
            node.simdOrientation = turn
            node.simdScale = SIMD3(repeating: 1)
            SCNTransaction.commit()
        }
        for (id, thing) in old.things where things[id] == nil {
            thing.removeFromParentNode()
            node.addChildNode(thing)
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.35
            SCNTransaction.completionBlock = { thing.removeFromParentNode() }
            thing.opacity = 0
            thing.simdScale = SIMD3(repeating: 0.02)
            SCNTransaction.commit()
        }
    }

    // MARK: Building

    /// How thick the floor is drawn.
    static let slab: Float = 0.08

    private static func material(_ stuff: RoomShape.Stuff) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(css: stuff.c)
        if stuff.plain == true { material.lightingModel = .constant } else {
            material.lightingModel = .physicallyBased
            material.roughness.contents = stuff.r ?? 0.8
            material.metalness.contents = stuff.m ?? 0
        }
        // A lamp's shade glows by itself, and is left as it is when the lamp is picked.
        if let glow = stuff.e { material.emission.contents = UIColor(css: glow); material.emission.intensity = stuff.ei ?? 1; material.name = "lamp" }
        material.isDoubleSided = stuff.two == true
        return material
    }

    /// A photo of a surface, lit by the same light as everything else.
    private static func photo(_ picture: Any, r: Double = 0.95) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = picture
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.roughness.contents = r
        material.metalness.contents = 0
        return material
    }

    private static func floor(_ shape: RoomShape, _ surfaces: RoomSurfaces?) -> SCNNode {
        var mesh = Mesh()
        let sheet = shape.floor.own == true ? nil : surfaces?.floor, plain = material(RoomShape.Stuff(c: shape.floor.c, r: 0.75, m: 0)), picture = sheet?.picture
        let corner = sheet?.at ?? SIMD2(shape.bounds[0], shape.bounds[1]), size = sheet?.size ?? SIMD2(shape.width, shape.depth)
        mesh.slab(shape.floor.outline.filter { $0.count >= 2 }.map { SIMD2(Float($0[0]), Float($0[1])) }, y: 0, thick: slab, 1, 0) { ($0 - corner) / size }
        let top = picture.map { photo($0, r: 0.85) } ?? material(RoomShape.Stuff(c: shape.floor.c, r: 0.75, m: 0))
        // Along the walls less light gets to the floor.
        top.multiply.contents = corners(shape, corner, size)
        top.multiply.wrapS = .clamp
        top.multiply.wrapT = .clamp
        let node = SCNNode(geometry: mesh.geometry([plain, top]))
        node.castsShadow = false
        // A picture may have clear dots, so SceneKit draws it together with the glass, by distance; what is behind a faded wall has to be there first.
        node.renderingOrder = -3
        node.name = "floor"
        return node
    }

    static let lid = "ceiling"
    /// The ceiling, for somebody who stands under it. From above there is nothing there.
    func ceiling() -> SCNNode {
        var mesh = Mesh()
        let corner = SIMD2(shape.bounds[0], shape.bounds[1]), size = SIMD2(shape.width, shape.depth), paint = SCNMaterial()
        mesh.lid(shape.floor.outline.filter { $0.count >= 2 }.map { SIMD2(Float($0[0]), Float($0[1])) }, y: shape.top, 0) { ($0 - corner) / size }
        paint.lightingModel = .constant
        paint.diffuse.contents = UIColor(css: "#f1efeb")
        paint.multiply.contents = Self.corners(shape, corner, size, up: true)
        paint.multiply.wrapS = .clamp
        paint.multiply.wrapT = .clamp
        let node = SCNNode(geometry: mesh.geometry([paint]))
        node.name = Self.lid
        node.castsShadow = false
        return node
    }

    /// The floor from above, white, and darker toward the foot of the walls; or the ceiling (`up`), darker toward their top.
    private static func corners(_ shape: RoomShape, _ corner: SIMD2<Float>, _ size: SIMD2<Float>, up: Bool = false) -> CGImage? {
        let k = min(40, 512 / max(size.x, size.y)), wide = Int((size.x * k).rounded(.up)), high = Int((size.y * k).rounded(.up))
        return drawn(wide, high) { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
            let path = CGMutablePath(), away: CGFloat = 4000
            for w in shape.walls where up ? w.y1 > shape.top - 0.12 : w.y0 < 0.01 {
                let a = w.yaw * .pi / 180, along = SIMD2(cos(a), -sin(a)), middle = SIMD2(w.at[0], w.at[1])
                // Where one walks through, it is as light as in the room.
                var from = w.x0
                for h in w.holes.filter({ $0.fill == nil && (up ? $0.y1 > shape.top - 0.12 : $0.y0 < 0.01) }).sorted(by: { $0.x0 < $1.x0 }) + [nil] {
                    let to = h?.x0 ?? w.x1
                    if to - from > 0.02 {
                        let p = (middle + along * from - corner) * k, q = (middle + along * to - corner) * k
                        path.move(to: CGPoint(x: CGFloat(p.x) - away, y: CGFloat(p.y))); path.addLine(to: CGPoint(x: CGFloat(q.x) - away, y: CGFloat(q.y)))
                    }
                    from = h?.x1 ?? from
                }
            }
            context.setLineCap(.butt)
            context.setStrokeColor(gray: 0, alpha: 1)
            for (blur, line, dark) in up ? [(Float(1.1), Float(0.4), CGFloat(0.3)), (0.12, 0.05, 0.2)] : [(0.75, 0.3, 0.42), (0.14, 0.07, 0.4)] {
                context.setShadow(offset: CGSize(width: away, height: 0), blur: CGFloat(blur * k), color: CGColor(gray: 0, alpha: dark))
                context.setLineWidth(CGFloat(line * k))
                context.addPath(path); context.strokePath()
            }
        }
    }

    /// A small picture, drawn with the first row at the top.
    fileprivate static func drawn(_ wide: Int, _ high: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: nil, width: max(1, wide), height: max(1, high), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(max(1, high))); context.scaleBy(x: 1, y: -1)
        draw(context)
        return context.makeImage()
    }

    /// The soft dark edge under a small model of the room, on whatever it stands on. It is a
    /// picture, drawn once: a shadow caught by an unseen surface is up to the graphics chip, and
    /// where that goes wrong the whole table turns black.
    static func shadow(under shape: RoomShape) -> SCNNode {
        let spread: Float = max(shape.width, shape.depth) * 0.09, pad: Float = spread * 1.8          // in the room's own metres
        let wide = CGFloat(shape.width + 2 * pad), deep = CGFloat(shape.depth + 2 * pad)
        let k: CGFloat = 384 / max(wide, deep)          // dots to a metre
        let left = CGFloat(shape.bounds[0] - pad), front = CGFloat(shape.bounds[1] - pad)
        let picture = drawn(Int(wide * k), Int(deep * k)) { context in
            let path = CGMutablePath(), away: CGFloat = 4000
            for (i, p) in shape.floor.outline.enumerated() where p.count >= 2 {
                let x: CGFloat = (CGFloat(p[0]) - left) * k, y: CGFloat = (CGFloat(p[1]) - front) * k
                let q = CGPoint(x: x - away, y: y)
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            path.closeSubpath()
            // The shape itself is drawn far outside the picture; only its blurred shadow falls inside.
            context.setShadow(offset: CGSize(width: away, height: 0), blur: CGFloat(spread) * k, color: CGColor(gray: 0, alpha: 0.55))
            context.setFillColor(gray: 0, alpha: 1)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(CGFloat(shape.thick) * 2 * k)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(path); context.fillPath()
            context.addPath(path); context.strokePath()
            context.endTransparencyLayer()
        }
        let plane = SCNPlane(width: wide, height: deep), material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.writesToDepthBuffer = false
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.castsShadow = false
        node.renderingOrder = -4
        let holder = SCNNode()          // laid on the ground, round the room's own middle
        node.simdPosition = SIMD3(shape.middle.x, 0.002, shape.middle.z)
        holder.addChildNode(node)
        return holder
    }

    /// The dark that gathers where a thing stands on the floor: a picture of a soft square, whose middle is stretched to the thing's size.
    private static let contact: CGImage? = drawn(64, 64) { context in
        for y in 0..<64 { for x in 0..<64 {
            // From 0 at the thing's edge to 1 where the shadow ends.
            let u = max(0, abs(CGFloat(x) - 31.5) - 7.5) / 24, v = max(0, abs(CGFloat(y) - 31.5) - 7.5) / 24, d = min(1, (u * u + v * v).squareRoot())
            context.setFillColor(gray: 0, alpha: pow(1 - d, 2.4))
            context.fill(CGRect(x: x, y: y, width: 1, height: 1))
        } }
    }
    private static func ground(under thing: RoomShape.Thing, legs: Bool, on floor: [SIMD2<Float>]) -> SCNNode {
        let size = SIMD3(thing.size[0], thing.size[1], thing.size[2]), full: Float = min(0.3, 0.1 + size.y * 0.2), x = size.x / 2, z = size.z / 2, inset: Float = legs ? 0.1 : 0.02
        var mesh = Mesh()
        // It ends where the floor does.
        let a = thing.yaw * .pi / 180, at = SIMD2(thing.at[0], thing.at[2]), right = SIMD2(cos(a), -sin(a)), front = SIMD2(sin(a), cos(a))
        func reach(_ out: SIMD2<Float>, _ half: Float, _ along: SIMD2<Float>, _ wide: Float) -> Float {
            let free = stride(from: Float(0.02), through: full, by: 0.02).prefix { r in [-0.8, 0, 0.8].allSatisfy { Self.inside(at + out * (half + r) + along * (wide * $0), floor) } }
            return free.last ?? 0
        }
        let xs = [-x - reach(-right, x, front, z), -x + inset, x - inset, x + reach(right, x, front, z)], zs = [-z - reach(-front, z, right, x), -z + inset, z - inset, z + reach(front, z, right, x)]
        func share(_ r: Float) -> Float { 0.375 * (1 - r / full) }          // of the picture's border, what is left out
        let us = [share(-x - xs[0]), 0.375, 0.625, 1 - share(xs[3] - x)], vs = [share(-z - zs[0]), 0.375, 0.625, 1 - share(zs[3] - z)]
        for j in 0..<3 { for i in 0..<3 {
            mesh.quad([[xs[i], 0, zs[j]], [xs[i + 1], 0, zs[j]], [xs[i + 1], 0, zs[j + 1]], [xs[i], 0, zs[j + 1]]], [0, 1, 0], 0, on: [[us[i], vs[j]], [us[i + 1], vs[j]], [us[i + 1], vs[j + 1]], [us[i], vs[j + 1]]])
        } }
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = contact
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.transparency = legs ? 0.36 : 0.62
        material.writesToDepthBuffer = false
        let node = SCNNode(geometry: mesh.geometry([material]))
        node.name = dark
        node.simdPosition.y = 0.003
        node.castsShadow = false
        node.renderingOrder = -2
        return node
    }

    private static func inside(_ p: SIMD2<Float>, _ ring: [SIMD2<Float>]) -> Bool {
        var odd = false
        for (a, b) in zip(ring, ring.dropFirst() + ring.prefix(1)) where (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { odd.toggle() }
        return odd
    }

    /// The room's side of a wall stands on the measured surface; its thickness goes outward.
    private static func wall(_ w: RoomShape.Wall, thick: Float, _ surfaces: RoomSurfaces?) -> SCNNode {
        let node = SCNNode()
        node.name = w.id
        node.simdPosition = SIMD3(w.at[0], 0, w.at[1])
        node.simdOrientation = simd_quatf(angle: w.yaw * .pi / 180, axis: [0, 1, 0])
        let x0 = w.x0 - w.grow[0], x1 = w.x1 + w.grow[1], back = w.sign * thick
        // A wall that stands on the floor goes down past its edge, so no light shows between the two.
        let foot = w.y0 < 0.01 ? -slab : w.y0
        let own = w.own == true, inner = own ? nil : surfaces?.picture(of: w), outer = own ? nil : surfaces?.picture(of: w, back: true)
        var materials = [material(RoomShape.Stuff(c: w.c, r: 0.95, m: 0))]
        let innerStuff = inner.map { materials.append(photo($0)); return materials.count - 1 } ?? 0, outerStuff = outer.map { materials.append(photo($0)); return materials.count - 1 } ?? 0
        /// Where on the picture of the room's side, or of the other one, a place on the wall is.
        func spot(_ x: Float, _ y: Float, outside: Bool) -> SIMD2<Float> {
            let along = (x - w.x0) / max(0.01, w.x1 - w.x0), right = (w.sign > 0) == outside
            return SIMD2(right ? along : 1 - along, (w.y1 - y) / max(0.01, w.y1 - w.y0))
        }
        // A window behind a curtain is not a hole that can be seen: the wall's picture has the curtain.
        let covered = Set(own ? [] : w.holes.filter { $0.fill == "glass" && inner != nil && surfaces?.openings[$0.id]?.covered == true }.map(\.id))
        let holes = w.holes.filter { !covered.contains($0.id) }
        var mesh = Mesh()
        // Toward the floor, and toward a corner of the room, less light gets to it.
        let atFloor = w.y0 < 0.01, corners = [w.grow[0] > 0.01, w.grow[1] > 0.01]
        mesh.light = { p in
            guard (p.z - 0.001) * w.sign < 0 || abs(p.z) < 0.001 else { return 1 }
            var l: Float = 1
            if atFloor { l -= 0.30 * exp(-max(0, p.y) / 0.16) }
            if corners[0] { l -= 0.24 * exp(-max(0, p.x - w.x0) / 0.2) }
            if corners[1] { l -= 0.24 * exp(-max(0, w.x1 - p.x) / 0.2) }
            return max(0.5, l)
        }
        func face(_ a: Float, _ b: Float, _ c: Float, _ d: Float) {        // a...b along the wall, c...d up it, on both of its sides
            for (z, n, stuff, outside) in [(Float(0), -w.sign, innerStuff, false), (back, w.sign, outerStuff, true)] {
                mesh.quad([[a, c, z], [b, c, z], [b, d, z], [a, d, z]], [0, 0, n], stuff, on: [spot(a, c, outside: outside), spot(b, c, outside: outside), spot(b, d, outside: outside), spot(a, d, outside: outside)])
            }
        }
        func edge(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ normal: SIMD2<Float>) {
            mesh.quad([[a.x, a.y, 0], [b.x, b.y, 0], [b.x, b.y, back], [a.x, a.y, back]], [normal.x, normal.y, 0], 0)
        }
        // Between one hole's edge and the next, the wall is what the holes leave of its height.
        let near: [Float] = [0.06, 0.16, 0.32, 0.65], ends = (corners[0] ? near.map { w.x0 + $0 } : []) + (corners[1] ? near.map { w.x1 - $0 } : []), up = atFloor ? near : []
        let cuts = Set([x0, x1] + holes.flatMap { [$0.x0, $0.x1] } + ends.filter { $0 > x0 && $0 < x1 }).sorted()
        func column(_ a: Float, _ b: Float, _ c: Float, _ d: Float) { let ys = [c] + up.filter { $0 > c + 1e-4 && $0 < d - 1e-4 } + [d]; for (e, f) in zip(ys, ys.dropFirst()) { face(a, b, e, f) } }
        for (a, b) in zip(cuts, cuts.dropFirst()) where b - a > 1e-5 {
            var y = foot
            for hole in holes.filter({ $0.x0 < (a + b) / 2 && $0.x1 > (a + b) / 2 }).sorted(by: { $0.y0 < $1.y0 }) {
                if hole.y0 > y + 1e-5 { column(a, b, y, hole.y0) }
                y = max(y, hole.y1)
            }
            if w.y1 > y + 1e-5 { column(a, b, y, w.y1) }
        }
        edge([x0, w.y1], [x1, w.y1], [0, 1]); edge([x0, w.y0], [x0, w.y1], [-1, 0]); edge([x1, w.y0], [x1, w.y1], [1, 0])
        for h in holes {
            edge([h.x0, h.y0], [h.x0, h.y1], [1, 0]); edge([h.x1, h.y0], [h.x1, h.y1], [-1, 0])
            edge([h.x0, h.y1], [h.x1, h.y1], [0, -1]); edge([h.x0, h.y0], [h.x1, h.y0], [0, 1])
        }
        node.geometry = mesh.geometry(materials)
        node.castsShadow = false
        for h in w.holes {
            guard let fill = h.fill else { continue }
            /// The part of a wall's picture that shows this door or window.
            func print(outside: Bool, _ stuff: Int) -> Mesh.Print {
                let a = spot(h.x0, h.y1, outside: outside), b = spot(h.x1, h.y0, outside: outside)
                return Mesh.Print(stuff: stuff, rect: SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y)))
            }
            var part = Mesh(), kinds: [SCNMaterial]
            let known = surfaces?.openings[h.id], shown = inner != nil && (known?.seen ?? 0) > 0.35, size = SIMD3(h.x1 - h.x0, h.y1 - h.y0, Float(0.035))
            let front = w.sign < 0 ? 4 : 5, middle = SIMD3((h.x0 + h.x1) / 2, (h.y0 + h.y1) / 2, back / 2)
            if covered.contains(h.id) {
                // Nothing to draw; it can still be picked, and lights up when it is.
                kinds = [photo(inner!)]
                let z = -w.sign * 0.001, r = print(outside: false, 0).rect, left = w.sign < 0 ? h.x0 : h.x1, right = w.sign < 0 ? h.x1 : h.x0
                part.quad([[left, h.y1, z], [right, h.y1, z], [right, h.y0, z], [left, h.y0, z]].map { $0 - SIMD3(middle.x, middle.y, middle.z) }, [0, 0, -w.sign], 0, on: [SIMD2(r.x, r.y), SIMD2(r.z, r.y), SIMD2(r.z, r.w), SIMD2(r.x, r.w)])
            } else if fill == "glass" {
                let glass = SCNMaterial()
                glass.lightingModel = .constant
                glass.isDoubleSided = true
                if shown, let inner {
                    // What was seen through it, as bright as it was.
                    let outside = photo(inner)
                    outside.lightingModel = .constant
                    outside.isDoubleSided = true
                    kinds = [outside]
                } else {
                    glass.diffuse.contents = UIColor(css: "#9fd0f0")
                    glass.transparency = 0.34
                    glass.writesToDepthBuffer = false
                    kinds = [glass]
                }
                let r = print(outside: false, 0).rect, left = w.sign < 0 ? h.x0 : h.x1, right = w.sign < 0 ? h.x1 : h.x0
                part.quad([[left, h.y1, 0], [right, h.y1, 0], [right, h.y0, 0], [left, h.y0, 0]].map { $0 - SIMD3(middle.x, middle.y, 0) }, [0, 0, -w.sign], 0, on: [SIMD2(r.x, r.y), SIMD2(r.z, r.y), SIMD2(r.z, r.w), SIMD2(r.x, r.w)])
            } else {
                kinds = [material(RoomShape.Stuff(c: own || surfaces == nil ? "#8a6a4a" : known?.color ?? surfaces?.usual.door ?? "#8a6a4a", r: 0.7, m: 0))]
                var prints: [Int: Mesh.Print] = [:]
                if shown, let inner { kinds.append(photo(inner)); prints[front] = print(outside: false, kinds.count - 1) }
                if let outer, (surfaces?.openings[h.id + ".back"]?.seen ?? 0) > 0.35 { kinds.append(photo(outer)); prints[9 - front] = print(outside: true, kinds.count - 1) }
                part.soft(size, 0.004, 0, Mesh.Place(), prints: prints)
            }
            let pane = SCNNode(geometry: part.geometry(kinds))
            pane.name = h.id
            pane.castsShadow = false
            pane.simdPosition = middle
            node.addChildNode(pane)
        }
        return node
    }

    private static let sides = ["right": 0, "left": 1, "top": 2, "bottom": 3, "front": 4, "back": 5]

    private static func thing(_ thing: RoomShape.Thing, _ surfaces: RoomSurfaces?, on floor: [SIMD2<Float>]) -> SCNNode {
        var mesh = Mesh(), kinds: [RoomShape.Stuff] = [], prints: [Int: Mesh.Print] = [:]
        let real = thing.own == true ? nil : surfaces, known = thing.like ?? thing.id, faces = real?.fronts == nil ? [:] : real?.things[known] ?? [:]
        func number(_ m: RoomShape.Stuff) -> Int { kinds.firstIndex(of: m) ?? { kinds.append(m); return kinds.count - 1 }() }
        for part in thing.parts { _ = number(part.m) }
        // Its top has a colour of its own: a counter, a tabletop.
        if let c = real?.tops[known], let main = thing.parts.first { prints[2] = Mesh.Print(stuff: number(RoomShape.Stuff(c: c, r: main.m.r, m: main.m.m))) }
        // The photos come after all plain colours.
        for (name, rect) in faces { if let side = sides[name] { prints[side] = Mesh.Print(stuff: kinds.count, rect: rect) } }
        let size = SIMD3(thing.size[0], thing.size[1], thing.size[2]), onFloor = thing.at[1] < 0.05
        // Open shelves are no box: they are drawn as shelves unless there is a photo of what stands in them.
        let closed = thing.parts.first?.s.map { $0.count == 3 && $0[0] > size.x * 0.8 && $0[1] > size.y * 0.7 && $0[2] > size.z * 0.7 } ?? false
        let standing = faces["front"] != nil || closed && faces.keys.contains { $0 != "top" }
        // Toward the floor less light gets to it.
        if onFloor { mesh.light = { 1 - 0.28 * exp(-max(0, $0.y) / 0.14) } }
        if standing, let main = thing.parts.first {
            // A cabinet, a refrigerator, an oven: a box with its own photos round it.
            var place = Mesh.Place(); place.p = SIMD3(0, size.y / 2, 0)
            mesh.soft(size, 0.008, number(main.m), place, prints: prints)
        } else {
            for part in thing.parts {
                // The top of a table is the widest part up there.
                if let print = prints[2], let s = part.s, s.count == 3, part.t == "box" || part.t == "soft", part.p[1] + s[1] / 2 > size.y - 0.02, s[0] > size.x * 0.85, s[2] > size.z * 0.85, part.e == nil {
                    mesh.soft(SIMD3(s[0], s[1], s[2]), part.t == "soft" ? part.r ?? 0.02 : 0.006, number(part.m), Mesh.Place(part), prints: [2: print])
                } else { mesh.add(part, number(part.m)) }
            }
        }
        var materials = kinds.map(material)
        if let fronts = real?.fronts { materials.append(photo(fronts, r: 0.8)) }
        let node = SCNNode(geometry: mesh.geometry(materials))
        node.name = thing.id
        node.renderingOrder = -1
        node.simdPosition = SIMD3(thing.at[0], thing.at[1], thing.at[2])
        node.simdOrientation = simd_quatf(angle: thing.yaw * .pi / 180, axis: [0, 1, 0])
        if onFloor, size.y > 0.12 {
            // On legs when nothing broad of it is near the floor.
            let legs = !standing && !thing.parts.contains { p in guard let s = p.s, s.count == 3 else { return false }; return p.p[1] - s[1] / 2 < 0.13 && s[0] * s[2] > size.x * size.z * 0.4 }
            node.addChildNode(ground(under: thing, legs: legs, on: floor))
        }
        return node
    }

    /// Takes away the soft dark under the furniture, which is made for a screen, before the model is written into a file.
    func withoutShadows() {
        for thing in things.values { thing.childNodes.filter { $0.name == Self.dark }.forEach { $0.removeFromParentNode() } }
        node.childNode(withName: "floor", recursively: false)?.geometry?.materials.forEach { $0.multiply.contents = UIColor.white }
    }
    private static let dark = "dark"

    // MARK: Looking at it

    /// Walls between the eye and the room fade away, so the inside can be seen. `eye` is in
    /// the room's own metres. Returns whether any wall is still on its way.
    @discardableResult
    func see(from eye: SIMD3<Float>, after seconds: Float) -> Bool {
        var moving = false
        let step = CGFloat(1 - exp(-seconds * 11))
        for wall in walls {
            let goal: CGFloat = simd_dot(eye - wall.middle, wall.out) > 0 ? 0.07 : 1, now = wall.node.opacity
            if (goal < 1) != (wall.node.renderingOrder > 0) { wall.node.renderingOrder = goal < 1 ? 1 : 0; for pane in wall.node.childNodes { pane.renderingOrder = goal < 1 ? 2 : 0 } }
            guard abs(goal - now) > 0.004 else { if now != goal { wall.node.opacity = goal }; continue }
            wall.node.opacity = now + (goal - now) * step
            moving = true
        }
        return moving
    }

    /// Lights up what was picked, and lets go of what was picked before.
    func mark(_ id: String?) {
        guard id != marked else { return }
        frame?.removeFromParentNode()
        frame = id.flatMap(framed)
        for (which, on) in [(marked, false), (id, true)] {
            guard let which, let part = node.childNode(withName: which, recursively: true) else { continue }
            for material in part.geometry?.materials ?? [] where material.name != "lamp" {
                // The view in a window shines by itself.
                if material.lightingModel == .constant { material.multiply.contents = on ? UIColor(css: "#6fd8c4") : UIColor.white } else { material.emission.contents = on ? Self.glow : UIColor.black }
            }
        }
        marked = id
    }
    private static let glow = UIColor(red: 0.02, green: 0.30, blue: 0.27, alpha: 1)

    /// A bright line round a thing's place on the floor, or round the face of one that hangs on a wall: what is
    /// picked can be told at a glance, from any side.
    private func framed(_ id: String) -> SCNNode? {
        guard let thing = shape.things.first(where: { $0.id == id }), let part = things[id], thing.size.count == 3 else { return nil }
        let size = SIMD3(thing.size[0], thing.size[1], thing.size[2]), hangs = thing.at[1] > 0.4 && size.z < 0.2
        let made = SCNNode(geometry: Self.ring(size.x + 0.1, (hangs ? size.y : size.z) + 0.1, line: 0.03, corner: 0.06))
        made.castsShadow = false
        if hangs { made.simdPosition = SIMD3(0, size.y / 2, size.z / 2 + 0.012) } else {
            made.simdPosition = SIMD3(0, 0.018, 0)          // above a rug it may stand on
            made.simdOrientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        }
        made.opacity = 0
        made.runAction(.fadeIn(duration: 0.18))
        part.addChildNode(made)
        return made
    }
    /// A flat line round a rectangle with round corners, in metres, standing up and facing +z.
    static func ring(_ wide: Float, _ high: Float, line: Float, corner: Float) -> SCNGeometry {
        let steps = 6, r = min(corner, wide / 2, high / 2)
        var points: [SCNVector3] = [], indices: [UInt16] = []
        for (k, turn) in [(1, 1), (-1, 1), (-1, -1), (1, -1)].enumerated() {
            let middle = SIMD2(Float(turn.0) * (wide / 2 - r), Float(turn.1) * (high / 2 - r))
            for i in 0...steps {
                let a = (Float(k) + Float(i) / Float(steps)) * .pi / 2, d = SIMD2(cos(a), sin(a))
                for p in [middle + d * r, middle + d * max(0.002, r - line)] { points.append(SCNVector3(p.x, p.y, 0)) }
            }
        }
        let n = points.count / 2
        for i in 0..<n {
            let a = UInt16(i * 2), b = UInt16((i + 1) % n * 2)
            indices += [a, b, a + 1, b, b + 1, a + 1]
        }
        let flat = SCNGeometry(sources: [SCNGeometrySource(vertices: points)], elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]), material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor(css: "#14c3af")
        material.isDoubleSided = true
        flat.materials = [material]
        return flat
    }

    /// What a ray meets first: a thing (anywhere in its box, so a table can be picked by the air
    /// under it), else the wall, door or window that `hits` found. All in the room's own metres.
    func pick(from: SIMD3<Float>, toward: SIMD3<Float>, hits: [SCNHitTestResult]) -> String? {
        var best: (id: String, far: Float)?
        for thing in shape.things {
            let turn = simd_quatf(angle: -thing.yaw * .pi / 180, axis: [0, 1, 0]), half = SIMD3(thing.size[0], thing.size[1], thing.size[2]) / 2 + 0.02
            let middle = SIMD3(thing.at[0], thing.at[1] + thing.size[1] / 2, thing.at[2])
            let p = turn.act(from - middle), d = turn.act(toward)
            var near: Float = 0, far = Float.greatestFiniteMagnitude, met = true
            for a in 0..<3 {
                if abs(d[a]) < 1e-6 { if abs(p[a]) > half[a] { met = false; break }; continue }
                let t0 = (-half[a] - p[a]) / d[a], t1 = (half[a] - p[a]) / d[a]
                near = max(near, min(t0, t1)); far = min(far, max(t0, t1))
                if near > far { met = false; break }
            }
            if met, best.map({ near < $0.far }) ?? true { best = (thing.id, near) }
        }
        // A wall, door or window that stands in front of it was the one meant, unless it has faded away.
        for hit in hits {
            var part: SCNNode? = hit.node, name: String?, faded = false
            while let n = part, n !== node { if name == nil, let own = n.name, own != Self.dark { name = own }; if n.opacity < 0.5 { faded = true }; part = n.parent }
            guard let name, name != "floor", !faded, things[name] == nil else { continue }
            let far = simd_distance(from, node.simdConvertPosition(hit.simdWorldCoordinates, from: nil))
            if best.map({ far < $0.far }) ?? true { return name }
            break
        }
        return best?.id
    }
}

extension UIColor {
    /// "#8a6242", the way the shared files write a colour.
    convenience init(css: String) { self.init(hex: UInt32(css.dropFirst(), radix: 16) ?? 0xCCCCCC) }
}

/// Light for a room: a soft white sky all round, and a sun that throws gentle shadows.
enum RoomLight {
    /// A sky for reflections and for the light that comes from everywhere: white above, warm grey below.
    static let sky: CGImage? = RoomModel.drawn(64, 32) { context in
        let colours: [[CGFloat]] = [[1, 1, 1, 1], [0.93, 0.93, 0.93, 1], [0.80, 0.78, 0.74, 1], [0.62, 0.60, 0.56, 1]], space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let gradient = CGGradient(colorSpace: space, colorComponents: colours.flatMap { $0 }, locations: [0, 0.45, 0.6, 1], count: 4) else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 32), options: [])
    }

    /// The sun for something `reach` metres across, standing round `middle`.
    static func sun(reach: Float, middle: SIMD3<Float>) -> SCNNode {
        let light = SCNLight()
        light.type = .directional
        light.intensity = 560
        light.castsShadow = true
        light.shadowMode = .forward          // the sun is taken away where it cannot reach; the sky's light stays
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.shadowSampleCount = 16
        light.shadowRadius = 5
        light.shadowColor = UIColor.black.withAlphaComponent(0.8)
        light.automaticallyAdjustsShadowProjection = false
        light.orthographicScale = CGFloat(reach * 0.75)
        light.zNear = CGFloat(reach * 0.05)
        light.zFar = CGFloat(reach * 4)
        let node = SCNNode()
        node.light = light
        node.simdPosition = middle + SIMD3(-0.55, 1.15, 0.8) * reach
        node.simdLook(at: middle)
        return node
    }
}
