import CoreGraphics
import Foundation
import ImageIO
import simd

/// The room's real surfaces, put together from the photos of a scan: the floor as it looks from
/// straight above with the rug on it, every wall as it looks from straight in front, the doors,
/// what was seen in each window, and the fronts of the cabinets.
///
/// Every point of a surface is looked up in the photos that saw it. The depth maps say whether a
/// photo saw that very point or something in front of it. In this order:
///
///   1. each photo's depth map is held against the plan: where does the photo think a surface is?
///   2. a coarse picture of every surface is taken from every photo, 2 cm to a dot
///   3. from what the photos share: how bright each one is, and how far its camera is off
///   4. the broad colours of a surface are what most photos agree on, and the light in the room is
///      taken out of them, so that a wall is as bright in the corner as under the lamp
///   5. every place gets the one photo that saw it best, with the borders between two photos
///      laid where they look the same. So nothing is seen twice, and no seam shows
///   6. what no photo saw goes on as its surroundings do, and farther away it is left plain
///
/// The pictures go into the folder `surfaces` beside the scan, with `surfaces.json` to say what is
/// what (see FORMAT.md). Nothing the scanner wrote is changed. The file uses nothing of the app, so
/// the Mac's tools are built from the same one.
enum Surfaces {
    /// Goes up whenever the pictures would come out differently, so that older ones are made again.
    static let version = 2

    enum Problem: LocalizedError {
        case unreadable, nothingSeen, unwritable, stopped
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The room could not be read."
            case .nothingSeen: return "No photo shows a surface of the room."
            case .unwritable: return "The pictures could not be written."
            case .stopped: return "Stopped."
            }
        }
    }

    // MARK: What is read

    struct RoomFile: Decodable {
        struct Floor: Decodable { var outline: [[Double]] }
        struct Wall: Decodable { var id: String; var width: Double; var height: Double; var center: [Double]; var yaw: Double }
        struct Opening: Decodable { var id: String; var kind: String; var width: Double; var height: Double; var center: [Double]; var wall: String?; var isOpen: Bool? }
        struct Thing: Decodable { var id: String; var kind: String; var label: String?; var size: [Double]; var center: [Double]; var yaw: Double }
        struct Photo: Decodable {
            struct Depth: Decodable { var file: String?; var confidenceFile: String?; var size: [Int]; var offset: [Double]? }
            var file: String; var cameraToRoom: [Double]; var intrinsics: [Double]; var imageSize: [Double]
            var rotation: Double?; var time: Double?; var turning: Double?; var depth: Depth?; var unplaced: Bool?
        }
        var floor: Floor; var walls: [Wall]; var openings: [Opening]; var objects: [Thing]; var photos: [Photo]
    }

    /// The room without what cannot be: a wall or a thing of no size or as long as a street, a point nowhere near. No scan should have any; one that does must not bring the app down.
    static func sound(_ room: RoomFile) -> RoomFile {
        func near(_ p: [Double], _ n: Int) -> Bool { p.count >= n && p.allSatisfy { abs($0) < 200 } }
        var r = room
        r.floor.outline = room.floor.outline.filter { near($0, 2) }
        let xs = r.floor.outline.map { $0[0] }, zs = r.floor.outline.map { $0[1] }
        if let x0 = xs.min(), let x1 = xs.max(), let z0 = zs.min(), let z1 = zs.max(), x1 - x0 > 60 || z1 - z0 > 60 || (x1 - x0) * (z1 - z0) > 1200 { r.floor.outline = [] }
        r.walls = room.walls.filter { near($0.center, 3) && (0.12...60).contains($0.width) && (0.3...8).contains($0.height) && abs($0.yaw) < 3600 }
        // More than a very large home has: the short ones go without a picture.
        if r.walls.count > 160 { let least = r.walls.map { $0.width * $0.height }.sorted(by: >)[159]; r.walls = Array(r.walls.filter { $0.width * $0.height >= least }.prefix(160)) }
        r.openings = room.openings.filter { near($0.center, 3) && (0.1...12).contains($0.width) && (0.1...6).contains($0.height) }
        r.objects = Array(room.objects.filter { near($0.center, 3) && $0.size.count == 3 && $0.size.allSatisfy { (0.01...12).contains($0) } && abs($0.yaw) < 3600 }.prefix(400))
        return r
    }

    /// Numbers in rows, without Swift's bookkeeping in the way.
    final class Grid<T> {
        let w: Int, h: Int
        let at: UnsafeMutablePointer<T>
        private let room: Room
        init(_ w: Int, _ h: Int, _ value: T) {
            self.w = w; self.h = h
            let n = max(1, w * h)
            room = Room(n * MemoryLayout<T>.stride)
            at = room.at.bindMemory(to: T.self, capacity: n)
            // What the system hands out is empty already, and takes no memory where it stays so.
            if !room.isEmpty || withUnsafeBytes(of: value, { $0.contains { $0 != 0 } }) { at.initialize(repeating: value, count: n) }
        }
        var count: Int { w * h }
    }
    /// Memory for a picture. A larger piece comes straight from the system, so that it is given back the moment it is no longer needed.
    final class Room {
        let at: UnsafeMutableRawPointer
        /// Whether there is nothing but noughts in it.
        let isEmpty: Bool
        private let bytes: Int
        init(_ bytes: Int) {
            self.bytes = bytes
            if bytes >= 32_768, let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED { at = p; isEmpty = true }
            else { at = .allocate(byteCount: bytes, alignment: 16); isEmpty = false }
        }
        deinit { if isEmpty { munmap(at, bytes) } else { at.deallocate() } }
    }

    /// Where a photo was taken from, and how its camera sees.
    struct Eye {
        let index: Int, file: String, depthFile: String, sureFile: String?
        var at: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>
        let fx: Float, fy: Float, cx: Float, cy: Float, wide: Float, high: Float
        let turned: Int
        let dw: Int, dh: Int, ox: Float, oy: Float
        let turning: Float?

        init?(_ index: Int, _ p: RoomFile.Photo) {
            guard p.unplaced != true, let depth = p.depth, let file = depth.file, depth.size.count == 2, depth.size[0] > 16, depth.size[1] > 16, p.cameraToRoom.count == 16, p.intrinsics.count == 4, p.imageSize.count == 2, p.cameraToRoom.allSatisfy(\.isFinite), p.intrinsics[0] > 1, p.intrinsics[1] > 1 else { return nil }
            let m = p.cameraToRoom.map { Float($0) }
            self.index = index; self.file = p.file; depthFile = file; sureFile = depth.confidenceFile
            right = SIMD3(m[0], m[1], m[2]); up = SIMD3(m[4], m[5], m[6]); back = SIMD3(m[8], m[9], m[10]); at = SIMD3(m[12], m[13], m[14])
            // A camera has three sides at right angles, stands somewhere near, and sees neither through a straw nor all round.
            guard [right, up, back].allSatisfy({ abs(simd_length($0) - 1) < 0.05 }), abs(simd_dot(simd_cross(right, up), back) - 1) < 0.05, simd_length(at) < 200 else { return nil }
            guard p.imageSize.allSatisfy({ (64...20_000).contains($0) }), (0.3...8).contains(p.intrinsics[0] / p.imageSize[0]), (0.3...8).contains(p.intrinsics[1] / p.imageSize[1]), p.intrinsics.allSatisfy({ abs($0) < 100_000 }), depth.size.allSatisfy({ $0 < 4096 }), (depth.offset ?? []).allSatisfy({ abs($0) < 100 }) else { return nil }
            fx = Float(p.intrinsics[0]); fy = Float(p.intrinsics[1]); cx = Float(p.intrinsics[2]); cy = Float(p.intrinsics[3])
            wide = Float(p.imageSize[0]); high = Float(p.imageSize[1])
            turned = ((Int(max(-3600, min(3600, p.rotation ?? 0)).rounded()) % 360) + 360) % 360
            dw = depth.size[0]; dh = depth.size[1]
            ox = Float(depth.offset?.first ?? 0); oy = Float(depth.offset?.last ?? 0)
            turning = p.turning.map { Float($0) }
        }
        /// The way a dot of the depth map looks, one metre deep.
        @inline(__always) func ray(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let x = ((u + 0.5 + ox) * wide / Float(dw) - cx) / fx, y = -((v + 0.5 + oy) * high / Float(dh) - cy) / fy
            return right * x + up * y - back
        }
        /// Where a dot of the depth map is in the saved photo, 0...1 from its top left.
        @inline(__always) func saved(_ u: Float, _ v: Float) -> SIMD2<Float> {
            let x = (u + 0.5 + ox) / Float(dw), y = (v + 0.5 + oy) / Float(dh)
            switch turned { case 90: return SIMD2(1 - y, x); case 180: return SIMD2(1 - x, 1 - y); case 270: return SIMD2(y, 1 - x); default: return SIMD2(x, y) }
        }
        /// The same photo from a little elsewhere: moved by `t`, turned by `r` (radians about each axis) on the spot.
        func nudged(_ t: SIMD3<Float>, _ r: SIMD3<Float>) -> Eye {
            let a = simd_length(r)
            guard a > 1e-7 else { var e = self; e.at += t; return e }
            let q = simd_quatf(angle: a, axis: r / a)
            var e = self
            e.at += t; e.right = q.act(right); e.up = q.act(up); e.back = q.act(back)
            return e
        }
    }

    /// The distances one photo measured. A dot nobody can trust is nought.
    struct Depth {
        let w: Int, h: Int
        let d: [Float], sure: [UInt8]?
        init?(_ eye: Eye, _ folder: URL) {
            let n = eye.dw * eye.dh
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(eye.depthFile)), data.count >= n * 4 else { return nil }
            w = eye.dw; h = eye.dh
            d = data.withUnsafeBytes { raw in (0..<n).map { let v = raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self); return v > 0.1 && v < 12 ? v : 0 } }
            sure = eye.sureFile.flatMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }.flatMap { $0.count >= n ? [UInt8]($0) : nil }
        }
    }

    typealias Dot = SIMD4<UInt8>

    /// A photo as plain dots, four bytes each.
    final class Bitmap {
        let w: Int, h: Int
        let dots: UnsafeMutablePointer<Dot>
        private let room: Room
        init(_ w: Int, _ h: Int) { self.w = w; self.h = h; room = Room(max(1, w * h) * 4); dots = room.at.bindMemory(to: Dot.self, capacity: max(1, w * h)) }
        /// `every` 4 gives a photo a quarter as wide, which is much quicker to read.
        static func read(_ url: URL, every: Int = 1) -> Bitmap? {
            guard Whole.picture(url), let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            var how: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if every > 1 { how[kCGImageSourceSubsampleFactor] = every }
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, how as CFDictionary), image.width > 3, image.height > 3 else { return nil }
            let made = Bitmap(image.width, image.height)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: made.dots, width: made.w, height: made.h, bitsPerComponent: 8, bytesPerRow: made.w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: made.w, height: made.h))
            return made
        }
        /// Half as large, each dot the mean of four.
        func half() -> Bitmap {
            let made = Bitmap(max(1, w / 2), max(1, h / 2)), row = w, nw = made.w
            for y in 0..<made.h {
                let a = dots + y * 2 * row, b = a + row, out = made.dots + y * nw
                for x in 0..<nw {
                    let s = SIMD4<UInt16>(truncatingIfNeeded: a[x * 2]) &+ SIMD4<UInt16>(truncatingIfNeeded: a[x * 2 + 1]) &+ SIMD4<UInt16>(truncatingIfNeeded: b[x * 2]) &+ SIMD4<UInt16>(truncatingIfNeeded: b[x * 2 + 1])
                    out[x] = Dot(truncatingIfNeeded: (s &+ 2) &>> 2)
                }
            }
            return made
        }
        @inline(__always) func sample(_ x: Float, _ y: Float) -> SIMD4<Float> {
            let fx = max(0, min(Float(w) - 1.001, x)), fy = max(0, min(Float(h) - 1.001, y)), i = Int(fx), j = Int(fy), a = fx - Float(i), c = fy - Float(j)
            let p = dots + j * w + i
            let top = SIMD4<Float>(p[0]) * (1 - a) + SIMD4<Float>(p[1]) * a, low = SIMD4<Float>(p[w]) * (1 - a) + SIMD4<Float>(p[w + 1]) * a
            return top * (1 - c) + low * c
        }
    }

    /// How many pieces of work go on at once. On a phone two cores are left to what is on the screen; a Mac
    /// uses all it has, unless ROOMPRINT_THREADS says fewer because it is busy with something else.
    static let threads: Int? = {
        if let said = ProcessInfo.processInfo.environment["ROOMPRINT_THREADS"].flatMap({ Int($0) }) { return max(1, said) }
        #if os(iOS)
        return max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        #else
        return nil
        #endif
    }()
    /// Does `n` pieces of work on all the processor's cores.
    static func each(_ n: Int, atOnce: Int = 1, _ work: (Int) -> Void) {
        guard n > 0 else { return }
        let parts = (n + atOnce - 1) / atOnce
        func part(_ p: Int) { for i in (p * atOnce)..<min(n, (p + 1) * atOnce) { work(i) } }
        guard let threads, threads < parts else { return DispatchQueue.concurrentPerform(iterations: parts, execute: part) }
        let lock = NSLock(); var next = 0
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            while true { lock.lock(); let p = next; next += 1; lock.unlock(); if p < parts { part(p) } else { return } }
        }
    }
    /// The same, with an answer for each.
    static func gather<T>(_ n: Int, _ work: (Int) -> T) -> [T] {
        var out = [T?](repeating: nil, count: n)
        out.withUnsafeMutableBufferPointer { b in let b = UncheckedBox(b.baseAddress); each(n) { b.value?[$0] = work($0) } }
        return out.map { $0! }
    }
    struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }

    @inline(__always) static func smooth(_ x: Float) -> Float { let t = max(0, min(1, x)); return t * t * (3 - 2 * t) }
    @inline(__always) static func light(_ c: SIMD4<Float>) -> Float { c.x * 0.3 + c.y * 0.59 + c.z * 0.11 }
    @inline(__always) static func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v + 0.5))) }
}
extension Surfaces {
    // MARK: The surfaces

    /// A piece of furniture as a box, in its own frame: width to the right, up, front toward us.
    struct Box {
        let id: String, kind: String, middle: SIMD3<Float>, half: SIMD3<Float>
        let right: SIMD3<Float>, front: SIMD3<Float>
        /// Open shelves: what one sees in them from the front are other things.
        let open: Bool
        init?(_ o: RoomFile.Thing) {
            guard o.center.count == 3, o.size.count == 3 else { return nil }
            id = o.id; kind = o.kind
            let words = (o.kind + " " + (o.label ?? "")).lowercased(); open = words.contains("shel") || words.contains("bookcase")
            middle = SIMD3(Float(o.center[0]), Float(o.center[1]), Float(o.center[2])); half = SIMD3(Float(o.size[0]), Float(o.size[1]), Float(o.size[2])) / 2
            let a = Float(o.yaw * .pi / 180)
            right = SIMD3(cos(a), 0, -sin(a)); front = SIMD3(sin(a), 0, cos(a))
        }
        /// A point in the thing's own frame, from its middle.
        @inline(__always) func own(_ p: SIMD3<Float>) -> SIMD3<Float> { let d = p - middle; return SIMD3(simd_dot(d, right), d.y, simd_dot(d, front)) }
        @inline(__always) func holds(_ p: SIMD3<Float>, _ m: Float) -> Bool { let o = simd_abs(own(p)); return o.x < half.x + m && o.y < half.y + m && o.z < half.z + m }
        /// Things with legs that stand on the floor with little of themselves.
        var isTable: Bool { kind == "table" }
        var isSeat: Bool { kind == "chair" || kind == "stool" }
        /// Things whose sides are flat enough to carry a photo.
        var isFlat: Bool { ["storage", "fridge", "oven", "dishwasher", "washer", "tv", "fireplace"].contains(kind) }
        /// It is flush with the wall and part of it, so what stands on it may be seen on the wall.
        var isPartOfWall: Bool { kind == "fireplace" || kind == "tv" }
    }

    /// One flat surface as it is looked at: `across` to the right, `down` downward, `normal` toward the one who looks.
    final class Sheet {
        enum Kind { case floor, wall, opening, face }
        let id: String, kind: Kind, index: Int
        let corner: SIMD3<Float>, across: SIMD3<Float>, down: SIMD3<Float>, normal: SIMD3<Float>
        let wide: Float, high: Float
        /// The doors and windows in a wall: the sheets that show them, and where their corner is on this one.
        var openings: [(sheet: Int, s: Float, t: Float)] = []
        var openingKind = ""
        /// The box this is a side of.
        var box: Box?
        /// So far in front of the plan's place the real surface was found.
        var base: Float = 0
        /// The coarse picture, 2 cm to a dot, and the fine one.
        let cw: Int, ch: Int, texel: Float, w: Int, h: Int
        /// Coarse dots that are never taken from a photo, because a thing stands there.
        var barred: Grid<Bool>?
        init(id: String, kind: Kind, index: Int, corner: SIMD3<Float>, across: SIMD3<Float>, down: SIMD3<Float>, normal: SIMD3<Float>, wide: Float, high: Float, finest: Float) {
            self.id = id; self.kind = kind; self.index = index; self.corner = corner; self.across = across; self.down = down; self.normal = normal; self.wide = wide; self.high = high
            cw = max(2, Int((wide / Surfaces.step).rounded(.up))); ch = max(2, Int((high / Surfaces.step).rounded(.up)))
            texel = max(finest, max(wide, high) / 2048)
            w = max(2, Int((wide / texel).rounded())); h = max(2, Int((high / texel).rounded()))
        }
        @inline(__always) func place(_ s: Float, _ t: Float) -> SIMD3<Float> { corner + across * s + down * t + normal * base }
    }
    static let step: Float = 0.02

    static func inside(_ x: Double, _ y: Double, _ poly: [[Double]]) -> Bool {
        var inside = false, j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a[1] > y) != (b[1] > y), x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0] { inside.toggle() }
            j = i
        }
        return inside
    }

    static func sheets(_ room: RoomFile, _ boxes: [Box]) -> [Sheet] {
        let outline = room.floor.outline.filter { $0.count >= 2 }
        var all: [Sheet] = []
        guard let x0 = outline.map({ $0[0] }).min(), let x1 = outline.map({ $0[0] }).max(), let z0 = outline.map({ $0[1] }).min(), let z1 = outline.map({ $0[1] }).max(), x1 - x0 > 0.3, z1 - z0 > 0.3 else { return [] }
        let floor = Sheet(id: "floor", kind: .floor, index: 0, corner: SIMD3(Float(x0), 0, Float(z0)), across: [1, 0, 0], down: [0, 0, 1], normal: [0, 1, 0], wide: Float(x1 - x0), high: Float(z1 - z0), finest: 0.005)
        all.append(floor)
        // Where a cabinet or a chair stands there is no floor to see: what looks like it is its foot.
        let barred = Grid<Bool>(floor.cw, floor.ch, false)
        for b in boxes where !b.isTable && b.middle.y - b.half.y < 0.3 {
            let grow: Float = b.isSeat ? 0.05 : 0.01, reach = simd_length(SIMD2(b.half.x, b.half.z)) + grow
            // It may stand beyond the floor's edge, in part or altogether.
            func span(_ middle: Float, _ n: Int) -> Range<Int> { let from = max(0, min(n, Int((middle - reach) / step))); return from..<max(from, min(n, Int((middle + reach) / step) + 1)) }
            for y in span(b.middle.z - floor.corner.z, floor.ch) {
                for x in span(b.middle.x - floor.corner.x, floor.cw) {
                    let o = b.own(floor.corner + SIMD3((Float(x) + 0.5) * step, 0, (Float(y) + 0.5) * step))
                    if abs(o.x) < b.half.x + grow, abs(o.z) < b.half.z + grow { barred.at[y * floor.cw + x] = true }
                }
            }
        }
        floor.barred = barred
        // A whole home has more wall than a room, so its dots are larger: about five million for all of them.
        let area = room.walls.reduce(0) { $0 + $1.width * $1.height }, finest = Float(max(0.005, min(0.008, 0.005 * (area / 120).squareRoot())))
        let midX = (x0 + x1) / 2, midZ = (z0 + z1) / 2
        for w in room.walls where w.width > 0.12 && w.height > 0.3 && w.center.count == 3 {
            let a = w.yaw * .pi / 180, n = SIMD2(sin(a), cos(a)), c = SIMD2(w.center[0], w.center[2])
            let front = inside(c.x + n.x * 0.2, c.y + n.y * 0.2, outline), behind = inside(c.x - n.x * 0.2, c.y - n.y * 0.2, outline)
            // The same rule as `wallPlan` in roomprint-shapes.js: the side with floor is the room's; with floor on both or on none, the middle of the plan decides.
            let outward: Double = front != behind ? (front ? -1 : 1) : ((c.x - midX) * n.x + (c.y - midZ) * n.y >= 0 ? 1 : -1)
            for (side, name) in [(-outward, w.id), (outward, w.id + "-back")] {
                if name != w.id, !(front && behind) { continue }
                let normal = SIMD3(Float(n.x * side), 0, Float(n.y * side)), across = simd_cross(SIMD3<Float>(0, 1, 0), normal)
                let top = Float(w.center[1] + w.height / 2)
                let sheet = Sheet(id: name, kind: .wall, index: all.count, corner: SIMD3(Float(c.x), top, Float(c.y)) - across * Float(w.width / 2), across: across, down: [0, -1, 0], normal: normal, wide: Float(w.width), high: Float(w.height), finest: finest)
                all.append(sheet)
                for o in room.openings where o.wall == w.id && o.center.count == 3 && o.kind != "opening" && o.width > 0.1 && o.height > 0.1 {
                    let s = simd_dot(SIMD3(Float(o.center[0]), 0, Float(o.center[2])) - SIMD3(sheet.corner.x, 0, sheet.corner.z), across) - Float(o.width / 2), t = top - Float(o.center[1]) - Float(o.height / 2)
                    let hole = Sheet(id: o.id + (name == w.id ? "" : "-back"), kind: .opening, index: all.count, corner: sheet.corner + across * s + sheet.down * t, across: across, down: sheet.down, normal: normal, wide: Float(o.width), high: Float(o.height), finest: sheet.texel)
                    hole.openingKind = o.kind
                    sheet.openings.append((all.count, s, t))
                    all.append(hole)
                }
                // Inside a door or window, but for its rim, the wall itself has nothing to show.
                if !sheet.openings.isEmpty {
                    let taken = Grid<Bool>(sheet.cw, sheet.ch, false)
                    for o in sheet.openings { for y in 0..<sheet.ch { for x in 0..<sheet.cw {
                        let s = (Float(x) + 0.5) * step - o.s, t = (Float(y) + 0.5) * step - o.t, rim = step * 1.2
                        if s > rim, t > rim, s < all[o.sheet].wide - rim, t < all[o.sheet].high - rim { taken.at[y * sheet.cw + x] = true }
                    } } }
                    sheet.barred = taken
                }
            }
        }
        for b in boxes {
            func face(_ name: String, _ n: SIMD3<Float>, _ out: Float, _ halfWide: Float) {
                let across = simd_cross(SIMD3<Float>(0, 1, 0), n)
                guard halfWide > 0.05, b.half.y > 0.05 else { return }
                let s = Sheet(id: b.id + "." + name, kind: .face, index: all.count, corner: b.middle + n * out - across * halfWide + SIMD3(0, b.half.y, 0), across: across, down: [0, -1, 0], normal: n, wide: halfWide * 2, high: b.half.y * 2, finest: 0.0045)
                s.box = b; all.append(s)
            }
            if b.isFlat {
                face("front", b.front, b.half.z, b.half.x)
                if b.kind != "tv" {
                    face("back", -b.front, b.half.z, b.half.x); face("right", b.right, b.half.x, b.half.z); face("left", -b.right, b.half.x, b.half.z)
                }
            }
            if b.isFlat && b.kind != "tv" || b.isTable, b.middle.y + b.half.y < 1.7, b.half.x > 0.1, b.half.z > 0.1 {
                let s = Sheet(id: b.id + ".top", kind: .face, index: all.count, corner: b.middle - b.right * b.half.x - b.front * b.half.z + SIMD3(0, b.half.y, 0), across: b.right, down: b.front, normal: [0, 1, 0], wide: b.half.x * 2, high: b.half.z * 2, finest: 0.0045)
                s.box = b; all.append(s)
            }
        }
        return all
    }

    // MARK: 1. Each photo against the plan

    /// Where a photo thinks a surface is: a + b s + c t in front of the plan's place.
    struct Fit { var a: Float = 0, b: Float = 0, c: Float = 0; var n = 0; var s: Float = 0, t: Float = 0; @inline(__always) func off(_ s: Float, _ t: Float) -> Float { a + b * s + c * t } }

    /// The points a photo measured with certainty, every third of them, and which way each faces.
    static func measured(_ eye: Eye, _ depth: Depth) -> [(p: SIMD3<Float>, n: SIMD3<Float>)] {
        var out: [(SIMD3<Float>, SIMD3<Float>)] = []; out.reserveCapacity(depth.w * depth.h / 9)
        let gap = 3
        depth.d.withUnsafeBufferPointer { d in
            func point(_ u: Int, _ v: Int) -> SIMD3<Float>? {
                let i = v * depth.w + u, m = d[i]
                guard m > 0.2, m < 5.5, depth.sure.map({ $0[i] == 2 }) ?? true else { return nil }
                return eye.at + eye.ray(Float(u), Float(v)) * m
            }
            for v in stride(from: 4, to: depth.h - 4, by: 3) { for u in stride(from: 4, to: depth.w - 4, by: 3) {
                guard let p = point(u, v), let l = point(u - gap, v), let r = point(u + gap, v), let a = point(u, v - gap), let b = point(u, v + gap) else { continue }
                let n = simd_cross(b - a, r - l), long = simd_length(n)
                if long > 0 { out.append((p, n / long)) }
            } }
        }
        return out
    }

    static func fit(_ points: [(p: SIMD3<Float>, n: SIMD3<Float>)], _ eye: Eye, _ sheet: Sheet, _ all: [Sheet]) -> Fit? {
        let reach: Float = sheet.kind == .floor ? 0.12 : sheet.kind == .face ? 0.09 : 0.22
        guard simd_dot(eye.at - sheet.corner, sheet.normal) > 0.15 else { return nil }
        var mine: [SIMD3<Float>] = []
        let holes = sheet.openings.map { ($0.s - 0.03, $0.s + all[$0.sheet].wide + 0.03, $0.t - 0.03, $0.t + all[$0.sheet].high + 0.03) }
        for (p, n) in points where abs(simd_dot(n, sheet.normal)) > 0.95 {
            let rel = p - sheet.corner, off = simd_dot(rel, sheet.normal)
            guard abs(off) < reach else { continue }
            let s = simd_dot(rel, sheet.across), t = simd_dot(rel, sheet.down)
            guard s > 0.02, s < sheet.wide - 0.02, t > 0.02, t < sheet.high - 0.02 else { continue }
            if holes.contains(where: { s > $0.0 && s < $0.1 && t > $0.2 && t < $0.3 }) { continue }
            mine.append(SIMD3(s, t, off))
        }
        guard mine.count >= 30 else { return nil }
        // Several levels: on the floor and at the walls things stand in front of the surface, never behind it, so the farthest is the one.
        let size: Float = 0.005, bins = Int(2 * reach / size) + 1
        var count = [Int](repeating: 0, count: bins + 2)
        for p in mine { count[min(bins, max(1, Int((p.z + reach) / size) + 1))] += 1 }
        var run = [Int](repeating: 0, count: bins + 2)          // a nought at either end
        for i in 1...bins { let beside: Int = count[i - 1] + count[i + 1]; run[i] = count[i] + beside }
        let part = sheet.kind == .floor || sheet.kind == .wall ? 4 : 1, enough = max(12, ((run.max() ?? 0) + part - 1) / part)
        func isTop(_ i: Int) -> Bool { let n = run[i]; if n < enough { return false }; return n >= run[i - 1] && n >= run[i + 1] }
        guard let top = (1...bins).first(where: isTop) else { return nil }
        let first = top - 1
        var f = Fit(a: (Float(first) + 0.5) * size - reach)
        for pass in 0..<4 {
            let tol: Float = pass < 2 ? 0.03 : 0.018
            var n = 0, sm: Float = 0, tm: Float = 0, om: Float = 0
            for p in mine where abs(p.z - f.off(p.x, p.y)) < tol { sm += p.x; tm += p.y; om += p.z; n += 1 }
            guard n >= 20 else { return nil }
            sm /= Float(n); tm /= Float(n); om /= Float(n)
            // It is taken to lie as the plan says unless many points, far apart, say that it leans.
            var ss: Float = 60, tt: Float = 60, st: Float = 0, so: Float = 0, to: Float = 0
            for p in mine where abs(p.z - f.off(p.x, p.y)) < tol { let s = p.x - sm, t = p.y - tm, o = p.z - om; ss += s * s; tt += t * t; st += s * t; so += s * o; to += t * o }
            let det = ss * tt - st * st, b = max(-0.05, min(0.05, (so * tt - to * st) / det)), c = max(-0.05, min(0.05, (to * ss - so * st) / det))
            f = Fit(a: om - b * sm - c * tm, b: b, c: c, n: n, s: sm, t: tm)
        }
        return f
    }

    // MARK: 2. Which part of a surface a photo shows

    /// One surface in one photo.
    final class Look {
        let eye: Int, sheet: Int
        /// The number this surface has in the photo's mask; doors and windows have their wall's.
        let mark: UInt8
        let fit: Fit
        var s0: Float, s1: Float, t0: Float, t1: Float
        let seen: Int
        /// The coarse picture of it: colour, and in the last byte how well it is seen (0: not at all).
        var x0 = 0, y0 = 0
        var patch: Grid<Dot>?
        /// Where the photo has what belongs at a place of the surface: m (x, y) + b, metres.
        var m = matrix_identity_float2x2, b = SIMD2<Float>.zero
        init(eye: Int, sheet: Int, mark: UInt8, fit: Fit, box: SIMD4<Float>, seen: Int) { self.eye = eye; self.sheet = sheet; self.mark = mark; self.fit = fit; s0 = box.x; s1 = box.y; t0 = box.z; t1 = box.w; self.seen = seen }
        @inline(__always) func found(_ s: Float, _ t: Float) -> SIMD2<Float> { m * SIMD2(s, t) + b }
    }

    /// Goes over the depth map and says of each dot which surface it shows. The mask holds the number
    /// of the look (1, 2, ...), nought where it is furniture, too near to an edge, or nothing known.
    static func looks(_ eye: Eye, _ depth: Depth, _ sheets: [Sheet], _ fits: [Fit?], _ boxes: [Box]) -> (mask: Grid<UInt8>, looks: [Look], covered: [Int: (Int, Int)]) {
        struct Plane { let sheet: Sheet; let fit: Fit; let n: SIMD3<Float>; let above: Float; let near: Float; let far: Float; let margin: Float; let mark: UInt8 }
        let w = depth.w, h = depth.h
        var planes: [Plane] = []
        // A byte tells them apart. In a home with more surfaces than that turned toward the camera, those farthest from it are left out.
        var reach = Float.infinity
        if sheets.count > 250 {
            let far = sheets.map { s -> Float in
                let d = eye.at - s.corner, a = max(0, min(s.wide, simd_dot(d, s.across))), b = max(0, min(s.high, simd_dot(d, s.down)))
                return simd_dot(d, s.normal) > 0.15 ? simd_distance(eye.at, s.corner + s.across * a + s.down * b) : .infinity
            }.sorted()
            reach = far[249]
        }
        for (k, sheet) in sheets.enumerated() {
            guard simd_dot(eye.at - sheet.corner, sheet.normal) > 0.15, planes.count < 250 else { continue }
            if reach < .infinity {
                let d = eye.at - sheet.corner, a = max(0, min(sheet.wide, simd_dot(d, sheet.across))), b = max(0, min(sheet.high, simd_dot(d, sheet.down)))
                guard simd_distance(eye.at, sheet.corner + sheet.across * a + sheet.down * b) <= reach else { continue }
            }
            // Is any of it in front of the camera?
            var ahead = false
            for (s, t) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1), (0.5, 0.5)] where simd_dot(sheet.corner + sheet.across * (sheet.wide * s) + sheet.down * (sheet.high * t) - eye.at, eye.back) < -0.1 { ahead = true }
            guard ahead else { continue }
            let f = fits[k] ?? Fit(a: sheet.base), n = sheet.normal - sheet.across * f.b - sheet.down * f.c, above = simd_dot(eye.at - sheet.corner, n) - f.a
            guard above > 0.1 else { continue }
            let near: Float, far: Float, margin: Float
            switch sheet.kind {
            case .floor: near = 0.035; far = 0.06; margin = 0.1
            case .wall: near = 0.05; far = 0.1; margin = 0.1
            case .opening: near = 0.07; far = 99; margin = 0
            case .face: near = 0.05; far = 0.05; margin = 0.015
            }
            planes.append(Plane(sheet: sheet, fit: f, n: n, above: above, near: near, far: far, margin: margin, mark: UInt8(planes.count + 1)))
        }
        let raw = Grid<UInt8>(w, h, 0), mask = Grid<UInt8>(w, h, 0)
        var box = [SIMD4<Float>](repeating: SIMD4(.infinity, -.infinity, .infinity, -.infinity), count: planes.count), seen = [Int](repeating: 0, count: planes.count), covered: [Int: (Int, Int)] = [:]
        var over = [(Int, Int)](repeating: (0, 0), count: planes.count)
        depth.d.withUnsafeBufferPointer { d in
            // Things on the wall that belong to furniture: inside its box, or standing on it.
            func isThings(_ q: SIMD3<Float>) -> Bool { boxes.contains { b in if b.isPartOfWall { return false }; let o = b.own(q); return abs(o.x) < b.half.x + 0.03 && abs(o.z) < b.half.z + 0.03 && o.y > -b.half.y - 0.03 && o.y < b.half.y + 0.45 } }
            for v in 0..<h { for u in 0..<w {
                let i = v * w + u, dir = eye.ray(Float(u), Float(v)), m = d[i], known = m > 0, sure = depth.sure.map { $0[i] } ?? 2
                var best: Float = .infinity, mark: UInt8 = 0
                for p in planes {
                    let toward = -simd_dot(dir, p.n)
                    guard toward > 0.09 else { continue }
                    let there = p.above / toward
                    guard there < 7.5 else { continue }
                    let q = eye.at + dir * there - p.sheet.corner, s = simd_dot(q, p.sheet.across), t = simd_dot(q, p.sheet.down)
                    guard s > -p.margin, s < p.sheet.wide + p.margin, t > -p.margin, t < p.sheet.high + p.margin else { continue }
                    let opening = p.sheet.kind == .opening
                    if opening { over[Int(p.mark) - 1].1 += 1 }
                    if !known { if opening, best > 0.5 { best = 0.5; mark = p.mark }; continue }
                    let off = p.above - m * toward            // so far in front of the surface the measured point lies
                    var near = p.near
                    if p.sheet.kind == .wall || opening, off > near, off < 0.22, u > 2, v > 2, u < w - 3, v < h - 3, d[i + 2] > 0, d[i - 2] > 0, d[i + 2 * w] > 0, d[i - 2 * w] > 0 {
                        // A curtain or a frame hangs a hand's breadth in front and faces the same way.
                        let a = eye.ray(Float(u + 2), Float(v)) * d[i + 2] - eye.ray(Float(u - 2), Float(v)) * d[i - 2], b = eye.ray(Float(u), Float(v + 2)) * d[i + 2 * w] - eye.ray(Float(u), Float(v - 2)) * d[i - 2 * w]
                        let c = simd_cross(a, b), l = simd_length(c)
                        if l > 0, abs(simd_dot(c, p.sheet.normal)) / l > 0.7 { near = 0.2 }
                    }
                    if off >= near || off < -p.far { continue }
                    if p.sheet.kind == .wall, off > 0.03, isThings(eye.at + dir * m) { continue }
                    if sure == 0, !opening, abs(off) > 0.03 { continue }
                    if opening, off > 0.03 { over[Int(p.mark) - 1].0 += 1 }
                    // Doors and windows come before the wall they are in; else the nearest surface has it.
                    let how = opening ? -1 : abs(off)
                    if how < best { best = how; mark = p.mark }
                }
                raw.at[i] = mark
            } }
            // A depth map lets the edge of a thing run out over two or three dots: they are left out.
            let r = 2
            for v in 0..<h { for u in 0..<w {
                let i = v * w + u, mark = raw.at[i]
                guard mark > 0 else { continue }
                let p = planes[Int(mark) - 1]
                var free = true
                search: for y in max(0, v - r)...min(h - 1, v + r) { for x in max(0, u - r)...min(w - 1, u + r) {
                    let j = y * w + x
                    if raw.at[j] == mark || d[j] == 0 { continue }
                    let toward = -simd_dot(eye.ray(Float(x), Float(y)), p.n)
                    if p.above - d[j] * toward > p.near + 0.03 { free = false; break search }
                } }
                guard free else { continue }
                mask.at[i] = mark
                let dir = eye.ray(Float(u), Float(v)), q = eye.at + dir * (p.above / -simd_dot(dir, p.n)) - p.sheet.corner, s = simd_dot(q, p.sheet.across), t = simd_dot(q, p.sheet.down), k = Int(mark) - 1
                if s > 0, s < p.sheet.wide, t > 0, t < p.sheet.high { box[k] = SIMD4(min(box[k].x, s), max(box[k].y, s), min(box[k].z, t), max(box[k].w, t)); seen[k] += 1 }
            } }
        }
        // Where a door and its wall meet, what the photo shows belongs to both.
        var group = [UInt8](0...255), numberOf: [Int: UInt8] = [:]
        for p in planes { numberOf[p.sheet.index] = p.mark }
        for p in planes { for o in p.sheet.openings { if let m = numberOf[o.sheet] { group[Int(m)] = p.mark } } }
        for i in 0..<mask.count { mask.at[i] = group[Int(mask.at[i])] }
        var out: [Look] = []
        for (k, p) in planes.enumerated() {
            if over[k].1 > 200 { covered[p.sheet.index] = over[k] }
            guard seen[k] >= (p.sheet.kind == .face || p.sheet.kind == .opening ? 60 : 120) else { continue }
            let b = box[k]
            out.append(Look(eye: eye.index, sheet: p.sheet.index, mark: group[Int(p.mark)], fit: p.fit, box: SIMD4(max(0, b.x - 0.03), min(p.sheet.wide, b.y + 0.03), max(0, b.z - 0.03), min(p.sheet.high, b.w + 0.03)), seen: seen[k]))
        }
        return (mask, out, covered)
    }

    /// A dot of a photo that shows a piece of furniture.
    struct Speck { var box: Int32; var top: Bool; var c: Dot }

    /// Some dots of every thing a photo shows, as the depth map tells them: at most a few dozen of each, spread over it.
    static func specks(_ eye: Eye, _ depth: Depth, _ mask: Grid<UInt8>, _ looks: [Look], _ sheets: [Sheet], _ boxes: [Box], _ photo: Bitmap) -> [Speck] {
        var walls = Set<UInt8>(); for l in looks where sheets[l.sheet].kind != .face { walls.insert(l.mark) }
        let near = boxes.indices.filter { simd_distance(boxes[$0].middle, eye.at) < 6 && simd_dot(boxes[$0].middle - eye.at, eye.back) < 0.3 }
        guard !near.isEmpty else { return [] }
        var found = [[Speck]](repeating: [], count: boxes.count)
        depth.d.withUnsafeBufferPointer { d in
            for v in stride(from: 3, to: depth.h - 3, by: 2) { for u in stride(from: 3, to: depth.w - 3, by: 2) {
                let i = v * depth.w + u, m = d[i]
                guard m > 0, depth.sure.map({ $0[i] == 2 }) ?? true, !walls.contains(mask.at[i]) else { continue }
                let p = eye.at + eye.ray(Float(u), Float(v)) * m
                for k in near {
                    let b = boxes[k], o = b.own(p)
                    guard abs(o.x) < b.half.x + 0.01, abs(o.z) < b.half.z + 0.01, o.y < b.half.y + 0.02, o.y > -b.half.y + min(0.06, b.half.y * 0.3) else { continue }
                    let q = eye.saved(Float(u), Float(v)), x = Int(q.x * Float(photo.w)), y = Int(q.y * Float(photo.h))
                    guard x >= 0, y >= 0, x < photo.w, y < photo.h else { break }
                    let c = photo.dots[y * photo.w + x]
                    if b.open, abs(o.x) < b.half.x - 0.03, o.y < b.half.y - 0.05 { break }
                    // Before a fireplace all sorts of things stand on the floor; its mantel is above them.
                    if b.kind == "fireplace", o.y < 0 { break }
                    if max(c.x, c.y, c.z) < 250 { found[k].append(Speck(box: Int32(k), top: o.y > b.half.y - 0.05, c: c)) }
                    break
                }
            } }
        }
        return found.flatMap { f in f.count <= 60 ? f : stride(from: 0, to: 60, by: 1).map { f[$0 * f.count / 60] } }
    }

    /// A finger at the edge of the lens: dark red, without any detail, along the photo's border. The depth sensor looks past it,
    /// so nothing else would tell. Given a photo a quarter as wide as it was, says where it is, 16 dots to one, or nil.
    static func finger(_ photo: Bitmap) -> Grid<Bool>? {
        let small = photo.half().half(), w = small.w, h = small.h
        func red(_ i: Int) -> Bool { let c = small.dots[i], r = Int(c.x), g = Int(c.y), b = Int(c.z); return r > 30 && r * 10 > g * 18 && r > b * 2 && r + g + b < 330 }
        let (of, sizes) = pieces(w, h) { red($0) ? 1 : 0 }
        var found = Set<Int32>()
        for n in 1..<max(1, sizes.count) where sizes[n] > w * h / 80 {
            var rim = 0, rough: Float = 0, count: Float = 0
            for y in 0..<h { for x in 0..<w where of.at[y * w + x] == Int32(n) {
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { rim += 1; continue }
                let i = y * w + x
                guard of.at[i - 1] == Int32(n), of.at[i + 1] == Int32(n), of.at[i - w] == Int32(n), of.at[i + w] == Int32(n) else { continue }
                // How much each dot of the larger photo differs from the four beside it.
                for v in 0..<4 { for u in 0..<4 {
                    let p = photo.dots + (y * 4 + v) * photo.w + x * 4 + u, beside = light(SIMD4<Float>(p[-1])) + light(SIMD4<Float>(p[1])) + light(SIMD4<Float>(p[-photo.w])) + light(SIMD4<Float>(p[photo.w]))
                    rough += abs(light(SIMD4<Float>(p[0])) * 4 - beside); count += 1
                } }
            } }
            if Float(rim) > 1.4 * Float(sizes[n]).squareRoot(), count > 0, rough / count < 2.6 { found.insert(Int32(n)) }
        }
        guard !found.isEmpty else { return nil }
        // It runs out softly; what shows through its edge is no good either.
        let far = away(w, h) { found.contains(of.at[$0]) }, out = Grid<Bool>(w, h, false)
        for i in 0..<out.count { out.at[i] = far.at[i] < Float(w) * 0.13 }
        return out
    }

    // MARK: Taking a picture of a surface from a photo

    /// Everything needed to walk over a surface in one photo: along a row of dots every quantity
    /// changes by the same step, so there is one division for each dot and no more.
    struct Walk {
        let start: SIMD3<Float>, ds: SIMD3<Float>, dt: SIMD3<Float>        // camera coordinates of s = t = 0, and of a metre along each
        let fx: Float, fy: Float, cx: Float, cy: Float
        let kx: SIMD3<Float>, ky: SIMD3<Float>                    // on the sensor (u, v, 1) -> in the saved picture, 0...1
        let du: Float, dv: Float, ou: Float, ov: Float                // on the sensor -> in the depth map
        let away: Float                  // from the camera to the plane
        let sharp: Float                  // dots of a photo 1440 high to a radian
        init(_ eye: Eye, _ sheet: Sheet, _ fit: Fit) {
            func camera(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(simd_dot(p, eye.right), simd_dot(p, eye.up), -simd_dot(p, eye.back)) }
            start = camera(sheet.corner + sheet.normal * fit.a - eye.at)
            ds = camera(sheet.across + sheet.normal * fit.b); dt = camera(sheet.down + sheet.normal * fit.c)
            fx = eye.fx; fy = eye.fy; cx = eye.cx; cy = eye.cy
            let W = eye.wide, H = eye.high
            switch eye.turned {
            case 90: kx = [0, -1 / H, 1]; ky = [1 / W, 0, 0]
            case 180: kx = [-1 / W, 0, 1]; ky = [0, -1 / H, 1]
            case 270: kx = [0, 1 / H, 0]; ky = [-1 / W, 0, 1]
            default: kx = [1 / W, 0, 0]; ky = [0, 1 / H, 0]
            }
            du = Float(eye.dw) / W; dv = Float(eye.dh) / H; ou = -0.5 - eye.ox; ov = -0.5 - eye.oy
            let n = sheet.normal - sheet.across * fit.b - sheet.down * fit.c
            away = (simd_dot(eye.at - sheet.corner, n) - fit.a) / simd_length(n)
            sharp = eye.fx * 1440 / W
        }
        /// Where a point in camera coordinates is on the sensor.
        @inline(__always) func sensor(_ c: SIMD3<Float>) -> SIMD2<Float> { let z = 1 / c.z; return SIMD2(fx * c.x * z + cx, cy - fy * c.y * z) }
        @inline(__always) func picture(_ q: SIMD2<Float>) -> SIMD2<Float> { SIMD2(kx.x * q.x + kx.y * q.y + kx.z, ky.x * q.x + ky.y * q.y + ky.z) }
        /// How much of what lies round this dot of the depth map shows the surface, 0...1.
        @inline(__always) func shown(_ q: SIMD2<Float>, _ mask: Grid<UInt8>, _ mark: UInt8) -> Float {
            let i = q.x * du + ou, j = q.y * dv + ov, x = Int(i.rounded(.down)), y = Int(j.rounded(.down))
            guard x >= 0, y >= 0, x < mask.w - 1, y < mask.h - 1 else { return 0 }
            let a = i - Float(x), b = j - Float(y), m = mask.at + y * mask.w + x
            return ((m[0] == mark ? 1 - a : 0) + (m[1] == mark ? a : 0)) * (1 - b) + ((m[mask.w] == mark ? 1 - a : 0) + (m[mask.w + 1] == mark ? a : 0)) * b
        }
        /// So many dots of the photo fall on a metre of the surface, the short way.
        @inline(__always) func dense(_ c: SIMD3<Float>) -> Float { sharp * away / simd_length_squared(c) }
    }

    /// The coarse picture of a surface in one photo.
    static func coarse(_ look: Look, _ eye: Eye, _ sheet: Sheet, _ mask: Grid<UInt8>, _ photo: Bitmap) {
        let x0 = max(0, Int(look.s0 / step)), x1 = min(sheet.cw, Int((look.s1 / step).rounded(.up))), y0 = max(0, Int(look.t0 / step)), y1 = min(sheet.ch, Int((look.t1 / step).rounded(.up)))
        guard x1 - x0 > 2, y1 - y0 > 2 else { return }
        let barred = sheet.kind == .wall ? sheet.barred : nil
        let patch = Grid<Dot>(x1 - x0, y1 - y0, .zero), k = Walk(eye, sheet, look.fit), pw = Float(photo.w), ph = Float(photo.h), dc = k.ds * step
        for y in y0..<y1 {
            var c = k.start + k.dt * ((Float(y) + 0.5) * step) + k.ds * ((Float(x0) + 0.5) * step)
            for x in x0..<x1 {
                defer { c += dc }
                guard c.z > 0.15, barred?.at[y * sheet.cw + x] != true else { continue }
                let q = k.sensor(c), p = k.picture(q), rim = min(p.x, 1 - p.x, p.y, 1 - p.y)
                guard rim > 0.004 else { continue }
                let shown = k.shown(q, mask, look.mark)
                guard shown > 0.55 else { continue }
                let worth = min(1, k.dense(c) / 700) * smooth(rim / 0.08 + 0.05)
                guard worth > 0.012 else { continue }
                let v = photo.sample(p.x * pw - 0.5, p.y * ph - 0.5)
                patch.at[(y - y0) * patch.w + x - x0] = Dot(byte(v.x), byte(v.y), byte(v.z), max(1, byte(worth * 255)))
            }
        }
        look.x0 = x0; look.y0 = y0; look.patch = patch
    }
}
extension Surfaces {
    // MARK: 3. How bright each photo is

    /// The same wall has another colour in every photo, because the camera chose its light anew for each.
    /// What the photos share settles by how much each has to be made brighter: red, green and blue apart, as logarithms.
    ///
    /// The floor shines and has the daylight of the windows on it, now more, now less: it would give a
    /// white wall a tint, so for what stands upright the answer is worked out without it.
    static func gains(_ looks: [Look], _ sheets: [Sheet], _ photos: Int, floor: Bool) -> [SIMD3<Float>] {
        struct Entry { var cell: Int32; var photo: Int32; var w: Float; var m: SIMD3<Float> }
        let n = photos
        let block = 8
        var first: [Int] = [], total = 0
        for s in sheets { first.append(total); total += (s.cw / block + 1) * (s.ch / block + 1) }
        let all = gather(looks.count) { n -> [Entry] in
            let look = looks[n], across = sheets[look.sheet].cw / block + 1
            guard let p = look.patch, sheets[look.sheet].kind != .opening, floor || sheets[look.sheet].kind != .floor else { return [] }
            var list: [Entry] = []
            for by in (look.y0 / block)...((look.y0 + p.h - 1) / block) { for bx in (look.x0 / block)...((look.x0 + p.w - 1) / block) {
                var sum = SIMD3<Float>.zero, weight: Float = 0, count = 0
                for y in max(look.y0, by * block)..<min(look.y0 + p.h, (by + 1) * block) { for x in max(look.x0, bx * block)..<min(look.x0 + p.w, (bx + 1) * block) {
                    let q = p.at[(y - look.y0) * p.w + x - look.x0]
                    guard q.w > 0 else { continue }
                    let w = Float(q.w), c = SIMD3(Float(q.x), Float(q.y), Float(q.z))
                    // Burnt out and black dots say nothing about the light.
                    guard c.max() < 248, c.max() > 14 else { continue }
                    sum += c * w; weight += w; count += 1
                } }
                if count >= 20 { let m = sum / weight; list.append(Entry(cell: Int32(first[look.sheet] + by * across + bx), photo: Int32(look.eye), w: weight / Float(count) / 255, m: SIMD3(log(max(1, m.x)), log(max(1, m.y)), log(max(1, m.z))))) }
            } }
            return list
        }.flatMap { $0 }.sorted { $0.cell < $1.cell }
        var g = [SIMD3<Float>](repeating: .zero, count: n)
        guard !all.isEmpty else { return g }
        for round in 0..<5 {
            var m = [Double](repeating: 0, count: n * n), r = [[Double]](repeating: [Double](repeating: 0, count: n), count: 3), sum = 0.0
            var i = 0
            while i < all.count {
                var j = i; while j < all.count, all[j].cell == all[i].cell { j += 1 }
                defer { i = j }
                guard j - i > 1 else { continue }
                // How far each photo's colour is from what the others say here; one that is far off had a glare or a shadow there.
                let vs = (i..<j).map { all[$0].m + g[Int(all[$0].photo)] }
                var trust = [Float](repeating: 1, count: j - i)
                if round > 0 {
                    let mid = SIMD3(vs.map(\.x).sorted()[vs.count / 2], vs.map(\.y).sorted()[vs.count / 2], vs.map(\.z).sorted()[vs.count / 2])
                    for k in vs.indices { let e = simd_length(vs[k] - mid) / 0.16; trust[k] = 1 / (1 + e * e) }
                }
                var whole = 0.0, mean = SIMD3<Double>.zero
                for k in i..<j { let w = Double(all[k].w * trust[k - i]); whole += w; mean += SIMD3<Double>(all[k].m) * w }
                guard whole > 0 else { continue }
                mean /= whole
                for k in i..<j {
                    let p = Int(all[k].photo), w = Double(all[k].w * trust[k - i]), e = (mean - SIMD3<Double>(all[k].m)) * w
                    m[p * n + p] += w; sum += w
                    r[0][p] += e.x; r[1][p] += e.y; r[2][p] += e.z
                    for l in i..<j { m[p * n + Int(all[l].photo)] -= w * Double(all[l].w * trust[l - i]) / whole }
                }
            }
            let hold = max(1e-3, sum / Double(photos) * 0.02)
            for p in 0..<n { m[p * n + p] += hold }
            factor(&m, n)
            let x = (0..<3).map { back(m, r[$0], n) }
            for p in 0..<n { g[p] = SIMD3(Float(x[0][p]), Float(x[1][p]), Float(x[2][p])) }
        }
        return g
    }

    /// m = l lᵀ for a symmetric matrix, in place; then m x = r.
    static func factor(_ m: inout [Double], _ n: Int) {
        m.withUnsafeMutableBufferPointer { m in
            for j in 0..<n {
                let rj = m.baseAddress! + j * n
                var d = rj[j]; for k in 0..<j { d -= rj[k] * rj[k] }
                let l = max(d, 1e-12).squareRoot(); rj[j] = l
                for i in stride(from: j + 1, to: n, by: 1) { let ri = m.baseAddress! + i * n; var s = ri[j]; for k in 0..<j { s -= ri[k] * rj[k] }; ri[j] = s / l }
            }
        }
    }
    static func back(_ m: [Double], _ right: [Double], _ n: Int) -> [Double] {
        var r = right
        for i in 0..<n { var s = r[i]; for k in 0..<i { s -= m[i * n + k] * r[k] }; r[i] = s / m[i * n + i] }
        for i in stride(from: n - 1, through: 0, by: -1) { var s = r[i]; for k in stride(from: i + 1, to: n, by: 1) { s -= m[k * n + i] * r[k] }; r[i] = s / m[i * n + i] }
        return r
    }

    // MARK: 3. How far each camera is off

    static func kernel(_ sigma: Float) -> [Float] {
        let r = max(1, Int((sigma * 2.6).rounded(.up))), k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }, s = k.reduce(0, +)
        return k.map { $0 / s }
    }
    /// Softens a picture whose last number is its weight, colours already multiplied by it: what has no weight is not mixed in.
    static func blur<V: SIMD>(_ g: Grid<V>, _ sigma: Float) -> Grid<V> where V.Scalar == Float {
        let k = kernel(sigma), r = k.count / 2, w = g.w, h = g.h, a = Grid<V>(w, h, V(repeating: 0)), b = Grid<V>(w, h, V(repeating: 0)), big = w * h > 30_000
        k.withUnsafeBufferPointer { kp in
            let k = UncheckedBox(kp.baseAddress!)
            func along(_ y: Int) { let row = g.at + y * w, out = a.at + y * w
                for x in 0..<w { var s = V(repeating: 0); for i in max(-r, -x)...min(r, w - 1 - x) { s += row[x + i] * k.value[i + r] }; out[x] = s }
            }
            func down(_ y: Int) { let out = b.at + y * w
                for i in max(-r, -y)...min(r, h - 1 - y) { let row = a.at + (y + i) * w, f = k.value[i + r]; for x in 0..<w { out[x] += row[x] * f } }
            }
            if big { each(h, atOnce: 32, along); each(h, atOnce: 32, down) } else { for y in 0..<h { along(y) }; for y in 0..<h { down(y) } }
        }
        return b
    }

    /// What is fine in a patch: its light, less the light round about. The second number is 1 where it is known.
    static func detail(_ p: Grid<Dot>, _ gain: SIMD3<Float>) -> Grid<SIMD2<Float>> {
        let g = SIMD3(exp(gain.x) * 0.3, exp(gain.y) * 0.59, exp(gain.z) * 0.11), raw = Grid<SIMD2<Float>>(p.w, p.h, .zero)
        for i in 0..<p.count where p.at[i].w > 0 { let q = p.at[i]; raw.at[i] = SIMD2(Float(q.x) * g.x + Float(q.y) * g.y + Float(q.z) * g.z, 1) }
        let fine = blur(raw, 0.8), broad = blur(raw, 4), out = Grid<SIMD2<Float>>(p.w, p.h, .zero)
        for i in 0..<p.count where raw.at[i].y > 0 && broad.at[i].y > 0.35 { out.at[i] = SIMD2(fine.at[i].x / fine.at[i].y - broad.at[i].x / broad.at[i].y, 1) }
        return out
    }

    /// A patch with the place of its corner on the surface.
    struct Placed { var x0: Int; var y0: Int; var g: Grid<SIMD2<Float>> }

    /// How far b lies from a, in dots, from what is fine in both; and how sure that is, each way. Nil when they have too little in common to tell.
    static func match(_ a: Placed, _ b: Placed, reach: Int) -> (d: SIMD2<Float>, sure: simd_float2x2, alike: Float, at: SIMD2<Float>)? {
        let da = a.g, db = b.g, x0 = max(a.x0, b.x0), y0 = max(a.y0, b.y0), x1 = min(a.x0 + da.w, b.x0 + db.w), y1 = min(a.y0 + da.h, b.y0 + db.h)
        guard x1 - x0 > 8, y1 - y0 > 8 else { return nil }
        let skip = max(1, Int((Float((x1 - x0) * (y1 - y0)) / 7000).squareRoot().rounded()))
        func alike(_ dx: Int, _ dy: Int) -> Float {
            var ab: Float = 0, aa: Float = 0, bb: Float = 0, n = 0
            var y = max(y0, b.y0 - dy, a.y0)
            let ye = min(y1, b.y0 + db.h - dy), xs = max(x0, b.x0 - dx), xe = min(x1, b.x0 + db.w - dx)
            while y < ye {
                let ra = da.at + (y - a.y0) * da.w - a.x0, rb = db.at + (y + dy - b.y0) * db.w - b.x0 + dx
                var x = xs
                while x < xe { let p = ra[x], q = rb[x]; if p.y * q.y > 0 { ab += p.x * q.x; aa += p.x * p.x; bb += q.x * q.x; n += 1 }; x += skip }
                y += skip
            }
            return n * skip * skip > 260 && aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : -1
        }
        var best: Float = -2, at = (0, 0)
        for dy in -reach...reach { for dx in -reach...reach { let held = alike(dx, dy) - 0.006 * Float(dx * dx + dy * dy).squareRoot(); if held > best { best = held; at = (dx, dy) } } }
        guard best > 0.3, abs(at.0) < reach, abs(at.1) < reach else { return nil }
        // From whole dots to parts of one.
        var d = SIMD2(Float(at.0), Float(at.1)), sure = simd_float2x2(), middle = SIMD2<Float>.zero
        for _ in 0..<4 {
            var xx: Float = 0, xy: Float = 0, yy: Float = 0, rx: Float = 0, ry: Float = 0, n: Float = 0, rest: Float = 0, sx: Float = 0, sy: Float = 0
            let i0 = Int(d.x.rounded(.down)), j0 = Int(d.y.rounded(.down)), fx = d.x - Float(i0), fy = d.y - Float(j0)
            let ya = max(y0, a.y0 + 1, b.y0 + 1 - j0), yb = min(y1, a.y0 + da.h - 1, b.y0 + db.h - 2 - j0), xa = max(x0, a.x0 + 1, b.x0 + 1 - i0), xb = min(x1, a.x0 + da.w - 1, b.x0 + db.w - 2 - i0)
            guard yb > ya, xb > xa else { return nil }
            for y in stride(from: ya, to: yb, by: skip) {
                let ra = da.at + (y - a.y0) * da.w - a.x0, rb = db.at + (y + j0 - b.y0) * db.w - b.x0 + i0
                for x in stride(from: xa, to: xb, by: skip) {
                    let p = ra + x, q = rb + x
                    guard p[0].y * p[1].y * p[-1].y * p[da.w].y * p[-da.w].y > 0, q[0].y * q[1].y * q[db.w].y * q[db.w + 1].y > 0 else { continue }
                    let v = (q[0].x * (1 - fx) + q[1].x * fx) * (1 - fy) + (q[db.w].x * (1 - fx) + q[db.w + 1].x * fx) * fy
                    let gx = (p[1].x - p[-1].x) / 2, gy = (p[da.w].x - p[-da.w].x) / 2, e = v - p[0].x, w: Float = abs(e) > 20 ? 20 / abs(e) : 1
                    xx += gx * gx * w; xy += gx * gy * w; yy += gy * gy * w; rx += gx * e * w; ry += gy * e * w; rest += e * e * w; n += 1; sx += Float(x); sy += Float(y)
                }
            }
            guard n > 60 else { return nil }
            let hold = (xx + yy) * 0.01 + 1e-3, det = (xx + hold) * (yy + hold) - xy * xy
            d -= SIMD2(max(-1, min(1, ((yy + hold) * rx - xy * ry) / det)), max(-1, min(1, ((xx + hold) * ry - xy * rx) / det)))
            let f = Float(skip * skip) / max(6, rest / n) / 40            // dots beside each other are not separate witnesses
            sure = simd_float2x2(SIMD2(xx * f, xy * f), SIMD2(xy * f, yy * f)); middle = SIMD2(sx / n, sy / n)
        }
        guard abs(d.x) < Float(reach), abs(d.y) < Float(reach) else { return nil }
        return (d, sure, best, middle)
    }

    /// Something known about where one or two cameras are: a · xi + b · xj = d, to within `about`.
    struct Clue { var i: Int; var j: Int; var a: (SIMD3<Double>, SIMD3<Double>); var b: (SIMD3<Double>, SIMD3<Double>); var d: Double; var w: Double; var most: Double }

    /// Finds the small move and turn of every camera that agrees best with all clues; a clue that
    /// cannot be brought together with the rest loses its say.
    static func solve(_ clues: [Clue], _ n: Int, _ from: [(SIMD3<Double>, SIMD3<Double>)]) -> [(SIMD3<Double>, SIMD3<Double>)] {
        typealias V = (SIMD3<Double>, SIMD3<Double>)
        var x = from
        var trust = [Double](repeating: 1, count: clues.count)
        @inline(__always) func dot(_ a: V, _ b: V) -> Double { simd_dot(a.0, b.0) + simd_dot(a.1, b.1) }
        for round in 0..<8 {
            for (k, c) in clues.enumerated() {
                let e = dot(c.a, x[c.i]) + (c.j >= 0 ? dot(c.b, x[c.j]) : 0) - c.d, q = e * e * c.w / (c.most * c.most)
                trust[k] = round == 0 ? 1 : 1 / ((1 + q) * (1 + q))
            }
            func times(_ p: [V]) -> [V] {
                var out = [V](repeating: (.zero, .zero), count: n)
                for (k, c) in clues.enumerated() {
                    let e = (dot(c.a, p[c.i]) + (c.j >= 0 ? dot(c.b, p[c.j]) : 0)) * c.w * trust[k]
                    out[c.i].0 += c.a.0 * e; out[c.i].1 += c.a.1 * e
                    if c.j >= 0 { out[c.j].0 += c.b.0 * e; out[c.j].1 += c.b.1 * e }
                }
                return out
            }
            var diag = [V](repeating: (SIMD3(repeating: 1e-9), SIMD3(repeating: 1e-9)), count: n), r = [V](repeating: (.zero, .zero), count: n)
            for (k, c) in clues.enumerated() {
                let w = c.w * trust[k], e = (c.d - dot(c.a, x[c.i]) - (c.j >= 0 ? dot(c.b, x[c.j]) : 0)) * w
                diag[c.i].0 += c.a.0 * c.a.0 * w; diag[c.i].1 += c.a.1 * c.a.1 * w; r[c.i].0 += c.a.0 * e; r[c.i].1 += c.a.1 * e
                if c.j >= 0 { diag[c.j].0 += c.b.0 * c.b.0 * w; diag[c.j].1 += c.b.1 * c.b.1 * w; r[c.j].0 += c.b.0 * e; r[c.j].1 += c.b.1 * e }
            }
            var z = (0..<n).map { (r[$0].0 / diag[$0].0, r[$0].1 / diag[$0].1) }, p: [V] = z, rz = 0.0
            for i in 0..<n { rz += dot(r[i], z[i]) }
            let first = rz
            for _ in 0..<120 where rz > first * 1e-9 && rz > 1e-14 {
                let q = times(p); var pq = 0.0
                for i in 0..<n { pq += dot(p[i], q[i]) }
                guard pq > 0 else { break }
                let a = rz / pq; var next = 0.0
                for i in 0..<n { x[i].0 += p[i].0 * a; x[i].1 += p[i].1 * a; r[i].0 -= q[i].0 * a; r[i].1 -= q[i].1 * a; z[i] = (r[i].0 / diag[i].0, r[i].1 / diag[i].1); next += dot(r[i], z[i]) }
                let b = next / rz; rz = next
                for i in 0..<n { p[i] = (z[i].0 + p[i].0 * b, z[i].1 + p[i].1 * b) }
            }
        }
        return x
    }

    /// Where a look has what belongs at a place, now that its camera stands elsewhere: the photo is the same, the surface moved in it.
    static func replace(_ look: Look, _ sheet: Sheet, from old: Eye, to new: Eye) {
        let was = Walk(old, sheet, look.fit), n = sheet.normal - sheet.across * look.fit.b - sheet.down * look.fit.c
        func found(_ s: Float, _ t: Float) -> SIMD2<Float>? {
            // The way this place lies from the new camera is the way the old one saw it.
            let d = sheet.place(s, t) - new.at, c = SIMD3(simd_dot(d, new.right), simd_dot(d, new.up), -simd_dot(d, new.back))
            guard c.z > 0.05 else { return nil }
            let way = old.right * c.x + old.up * c.y - old.back * c.z, down = -simd_dot(way, n)
            guard down > 1e-4 else { return nil }
            let far = (simd_dot(old.at - sheet.corner, n) - look.fit.a) / down, q = old.at + way * far - sheet.corner
            return SIMD2(simd_dot(q, sheet.across), simd_dot(q, sheet.down))
        }
        _ = was
        // Over the part that is seen this is as good as a plain linear map.
        let sm = (look.s0 + look.s1) / 2, tm = (look.t0 + look.t1) / 2, hs = max(0.05, (look.s1 - look.s0) / 2 * 0.7), ht = max(0.05, (look.t1 - look.t0) / 2 * 0.7)
        guard let a = found(sm - hs, tm - ht), let b = found(sm + hs, tm - ht), let c = found(sm - hs, tm + ht), let d = found(sm + hs, tm + ht) else { return }
        let ds = (b - a + d - c) / (4 * hs), dt = (c - a + d - b) / (4 * ht), mid = (a + b + c + d) / 4
        guard simd_length(ds - SIMD2(1, 0)) < 0.15, simd_length(dt - SIMD2(0, 1)) < 0.15, simd_length(mid - SIMD2(sm, tm)) < 0.4 else { return }
        look.m = simd_float2x2(ds, dt); look.b = mid - look.m * SIMD2(sm, tm)
    }

    /// The look's patch laid where it belongs.
    static func laid(_ look: Look, _ sheet: Sheet) -> (x0: Int, y0: Int, g: Grid<Dot>)? {
        guard let p = look.patch else { return nil }
        let back = look.m.inverse, corners = [SIMD2(Float(look.x0), Float(look.y0)), SIMD2(Float(look.x0 + p.w), Float(look.y0)), SIMD2(Float(look.x0), Float(look.y0 + p.h)), SIMD2(Float(look.x0 + p.w), Float(look.y0 + p.h))].map { back * ($0 * step - look.b) / step }
        let x0 = max(0, Int(corners.map(\.x).min()!.rounded(.down))), x1 = min(sheet.cw, Int(corners.map(\.x).max()!.rounded(.up))), y0 = max(0, Int(corners.map(\.y).min()!.rounded(.down))), y1 = min(sheet.ch, Int(corners.map(\.y).max()!.rounded(.up)))
        guard x1 - x0 > 2, y1 - y0 > 2 else { return nil }
        let out = Grid<Dot>(x1 - x0, y1 - y0, .zero), dx = look.m.columns.0
        for y in y0..<y1 {
            var q = (look.found((Float(x0) + 0.5) * step, (Float(y) + 0.5) * step)) / step - SIMD2(Float(look.x0) + 0.5, Float(look.y0) + 0.5)
            for x in x0..<x1 {
                defer { q += dx }
                let i = Int(q.x.rounded(.down)), j = Int(q.y.rounded(.down))
                guard i >= -1, j >= -1, i < p.w, j < p.h else { continue }
                let a = q.x - Float(i), b = q.y - Float(j)
                var sum = SIMD4<Float>.zero, whole: Float = 0
                for (di, dj, w) in [(0, 0, (1 - a) * (1 - b)), (1, 0, a * (1 - b)), (0, 1, (1 - a) * b), (1, 1, a * b)] where i + di >= 0 && j + dj >= 0 && i + di < p.w && j + dj < p.h {
                    let v = p.at[(j + dj) * p.w + i + di]
                    if v.w > 0 { sum += SIMD4<Float>(v) * w; whole += w }
                }
                guard whole > 0.6 else { continue }
                sum /= whole
                out.at[(y - y0) * out.w + x - x0] = Dot(byte(sum.x), byte(sum.y), byte(sum.z), max(1, byte(sum.w)))
            }
        }
        return (x0, y0, out)
    }

    /// Moves every camera a little, so that all photos agree with the plan and with each other.
    static func settle(_ eyes: inout [Eye], _ looks: [Look], _ sheets: [Sheet], _ gain: [SIMD3<Float>], times: [Double]) {
        let was = eyes, far = 2.0            // a turn counts as what it moves two metres away
        var slot = [Int: Int](); for (n, e) in eyes.enumerated() { slot[e.index] = n }
        var known: [Clue] = []
        // What the depth maps say: the floor and the walls are where they are.
        for l in looks where l.fit.n >= 40 {
            let sheet = sheets[l.sheet], i = slot[l.eye]!
            guard sheet.kind != .opening else { continue }
            let n = SIMD3<Double>(sheet.normal), hs = (l.s1 - l.s0) * 0.25, ht = (l.t1 - l.t0) * 0.25, about = sheet.kind == .face ? 0.03 : 0.012
            for (s, t) in [(l.fit.s - hs, l.fit.t - ht), (l.fit.s + hs, l.fit.t - ht), (l.fit.s, l.fit.t + ht)] {
                let q = SIMD3<Double>(sheet.corner + sheet.across * s + sheet.down * t - was[i].at)
                known.append(Clue(i: i, j: -1, a: (n, simd_cross(q, n) / far), b: (.zero, .zero), d: Double(sheet.base - l.fit.off(s, t)), w: 1 / (3 * about * about), most: 2))
            }
        }
        for i in eyes.indices {
            for k in 0..<3 {
                var a = SIMD3<Double>.zero; a[k] = 1
                known.append(Clue(i: i, j: -1, a: (a, .zero), b: (.zero, .zero), d: 0, w: 1 / (0.05 * 0.05), most: 3))
                known.append(Clue(i: i, j: -1, a: (.zero, a), b: (.zero, .zero), d: 0, w: 1 / (0.035 * 0.035), most: 3))
                // Two photos taken one after the other are off by nearly the same.
                if i > 0 {
                    let dt = max(0.5, min(20, times[was[i].index] - times[was[i - 1].index])), w = 1 / (0.008 * 0.008 * dt), v = 1 / (0.006 * 0.006 * dt)
                    known.append(Clue(i: i - 1, j: i, a: (a, .zero), b: (-a, .zero), d: 0, w: w, most: 2))
                    known.append(Clue(i: i - 1, j: i, a: (.zero, a), b: (.zero, -a), d: 0, w: v, most: 2))
                }
            }
        }
        // Which photos to hold against each other: those that share most, near in time and far.
        var of = [[Int]](repeating: [], count: sheets.count)
        for (n, l) in looks.enumerated() where l.patch != nil && sheets[l.sheet].kind != .opening { of[l.sheet].append(n) }
        var pairs = Set<Int>()
        for mine in of where mine.count > 1 {
            for i in mine {
                let a = looks[i]
                let near = mine.filter { $0 != i }.map { j -> (Int, Int) in
                    let b = looks[j], w = min(a.x0 + a.patch!.w, b.x0 + b.patch!.w) - max(a.x0, b.x0), h = min(a.y0 + a.patch!.h, b.y0 + b.patch!.h) - max(a.y0, b.y0)
                    return (j, w > 0 && h > 0 ? w * h : 0)
                }.filter { $0.1 > 300 }.sorted { $0.1 > $1.1 }
                for (j, _) in near.prefix(5) + near.filter({ abs(slot[looks[$0.0].eye]! - slot[a.eye]!) > 6 }).prefix(7) { pairs.insert(min(i, j) * looks.count + max(i, j)) }
            }
        }
        let list = pairs.sorted(), used = Set(list.flatMap { [$0 / looks.count, $0 % looks.count] })
        var x = [(SIMD3<Double>, SIMD3<Double>)](repeating: (.zero, .zero), count: eyes.count)
        x = solve(known, eyes.count, x)
        for round in 0..<3 {
            for i in eyes.indices { eyes[i] = was[i].nudged(SIMD3<Float>(x[i].0), SIMD3<Float>(x[i].1 / far)) }
            let now = eyes
            each(looks.count, atOnce: 8) { replace(looks[$0], sheets[looks[$0].sheet], from: was[slot[looks[$0].eye]!], to: now[slot[looks[$0].eye]!]) }
            let fine = gather(looks.count) { n -> Placed? in
                guard used.contains(n), let p = laid(looks[n], sheets[looks[n].sheet]) else { return nil }
                return Placed(x0: p.x0, y0: p.y0, g: detail(p.g, gain[looks[n].eye + (sheets[looks[n].sheet].kind == .floor ? gain.count / 2 : 0)]))
            }
            let found = gather(list.count) { n -> [Clue] in
                let i = list[n] / looks.count, j = list[n] % looks.count
                guard let a = fine[i], let b = fine[j], let m = match(a, b, reach: round == 0 ? 5 : 3) else { return [] }
                let sheet = sheets[looks[i].sheet], p = slot[looks[i].eye]!, q = slot[looks[j].eye]!, at = sheet.place((m.at.x + 0.5) * step, (m.at.y + 0.5) * step)
                // Two ways across each other: the one the match is surest of, and the other.
                let s = m.sure, half = (s[0][0] + s[1][1]) / 2, diff = ((s[0][0] - s[1][1]) * (s[0][0] - s[1][1]) / 4 + s[0][1] * s[0][1]).squareRoot(), angle = 0.5 * atan2(2 * s[0][1], s[0][0] - s[1][1])
                return [(SIMD2(cos(angle), sin(angle)), half + diff), (SIMD2(-sin(angle), cos(angle)), max(0, half - diff))].compactMap { (v, sure) in
                    guard sure > 0.05 else { return nil }
                    // Nothing is known better than to about 3 mm.
                    let about = Double(max(0.15, 1 / sure.squareRoot()) * step), axis = SIMD3<Double>(sheet.across * v.x + sheet.down * v.y), qa = SIMD3<Double>(at - was[p].at), qb = SIMD3<Double>(at - was[q].at)
                    let a = (axis, simd_cross(qa, axis) / far), b = (-axis, -simd_cross(qb, axis) / far)
                    let now = simd_dot(a.0, x[p].0) + simd_dot(a.1, x[p].1) + simd_dot(b.0, x[q].0) + simd_dot(b.1, x[q].1)
                    return Clue(i: p, j: q, a: a, b: b, d: now + Double(simd_dot(v, m.d) * step), w: 1 / (about * about), most: 2.5)
                }
            }.flatMap { $0 }
            x = solve(known + found, eyes.count, x)
            if talk {
                let off = found.map { c in abs(simd_dot(c.a.0, x[c.i].0) + simd_dot(c.a.1, x[c.i].1) + simd_dot(c.b.0, x[c.j].0) + simd_dot(c.b.1, x[c.j].1) - c.d) }.sorted(), before = found.map { c in abs(c.d) }.sorted()
                let turn = x.map { simd_length($0.1) / far * 180 / .pi }.sorted(), move = x.map { simd_length($0.0) }.sorted()
                if !off.isEmpty { say(String(format: "  %d pairs, %d clues: apart %.1f mm before, %.1f after (three in four within %.1f); cameras moved %.1f cm (most %.1f), turned %.2f° (most %.2f)", list.count, found.count, before[before.count / 2] * 1000, off[off.count / 2] * 1000, off[off.count * 3 / 4] * 1000, move[move.count / 2] * 100, move.last! * 100, turn[turn.count / 2], turn.last!)) }
            }
        }
        for i in eyes.indices { eyes[i] = was[i].nudged(SIMD3<Float>(x[i].0), SIMD3<Float>(x[i].1 / far)) }
        let now = eyes
        each(looks.count, atOnce: 8) { n in
            let l = looks[n]
            replace(l, sheets[l.sheet], from: was[slot[l.eye]!], to: now[slot[l.eye]!])
            if let p = laid(l, sheets[l.sheet]) { l.x0 = p.x0; l.y0 = p.y0; l.patch = p.g } else { l.patch = nil }
        }
    }
}
extension Surfaces {
    // MARK: 4. What most photos agree on

    /// The coarse picture of a surface: at each dot the colour in the middle of what the photos say, so
    /// that a glare on the floor or a passer-by in one of them does not count. The last number is 1 where any photo saw it, a half where all that saw it were burnt out.
    static func agreed(_ sheet: Sheet, _ mine: [Look], _ gain: [SIMD3<Float>]) -> Grid<SIMD4<Float>> {
        // A floor shines, now here, now there; the darker looks at it are the truer ones.
        let out = Grid<SIMD4<Float>>(sheet.cw, sheet.ch, .zero), most = 24, part: Float = sheet.kind == .floor ? 0.35 : 0.5
        let bright = mine.map { let g = gain[$0.eye + (sheet.kind == .floor ? gain.count / 2 : 0)]; return SIMD4<Float>(exp(g.x), exp(g.y), exp(g.z), 0) }
        each(sheet.ch, atOnce: 8) { y in
            var count = [Int](repeating: 0, count: sheet.cw), hold = [SIMD4<Float>](repeating: .zero, count: sheet.cw * most), hot = [Bool](repeating: false, count: sheet.cw * most)
            for (n, look) in mine.enumerated() {
                guard let p = look.patch, y >= look.y0, y < look.y0 + p.h else { continue }
                let row = p.at + (y - look.y0) * p.w - look.x0
                for x in look.x0..<(look.x0 + p.w) where row[x].w > 0 {
                    let q = SIMD4<Float>(row[x]), top = max(q.x, q.y, q.z)
                    var c = q * bright[n]
                    c.w = q.w / 255 * (top > 243 ? max(0.03, (255 - top) / 12) : 1)           // burnt out: it was at least so bright, no more is known
                    if count[x] < most { hold[x * most + count[x]] = c; hot[x * most + count[x]] = top > 243; count[x] += 1 } else {
                        // Full: the least one makes room.
                        var least = 0; for i in 1..<most where hold[x * most + i].w < hold[x * most + least].w { least = i }
                        if c.w > hold[x * most + least].w { hold[x * most + least] = c; hot[x * most + least] = top > 243 }
                    }
                }
            }
            var order = [(Float, Int)](); order.reserveCapacity(most)
            for x in 0..<sheet.cw where count[x] > 0 {
                let n = count[x], at = x * most
                if n == 1 { var c = hold[at]; c.w = hot[at] ? 0.5 : 1; out.at[y * sheet.cw + x] = c; continue }
                order.removeAll(keepingCapacity: true)
                var total: Float = 0
                for i in 0..<n { order.append((light(hold[at + i]), i)); total += hold[at + i].w }
                order.sort { $0.0 < $1.0 }
                var run: Float = 0, middle: Float = 0
                for (l, i) in order { run += hold[at + i].w; if run >= total * part { middle = l; break } }
                let near = max(9, middle * 0.09)
                var sum = SIMD4<Float>.zero, gone: Float = 0
                for i in 0..<n { let c = hold[at + i], e = (light(c) - middle) / near, w = c.w * c.w / (1 + e * e * e * e); sum += SIMD4(c.x * w, c.y * w, c.z * w, w); if hot[at + i] { gone += w } }
                out.at[y * sheet.cw + x] = SIMD4(sum.x / sum.w, sum.y / sum.w, sum.z / sum.w, gone > sum.w * 0.5 ? 0.5 : 1)
            }
        }
        return out
    }

    // MARK: 4. Taking the light out

    @inline(__always) static func ln(_ c: SIMD4<Float>) -> SIMD4<Float> { SIMD4(log(max(3, c.x)), log(max(3, c.y)), log(max(3, c.z)), 0) }
    @inline(__always) static func ex(_ c: SIMD4<Float>) -> SIMD4<Float> { SIMD4(exp(c.x), exp(c.y), exp(c.z), 1) }
    /// Between dots, from a picture whose dots are `r` times as wide.
    @inline(__always) static func soft(_ g: Grid<SIMD4<Float>>, _ x: Float, _ y: Float) -> SIMD4<Float> {
        let fx = max(0, min(Float(g.w) - 1.001, x)), fy = max(0, min(Float(g.h) - 1.001, y)), i = Int(fx), j = Int(fy), a = fx - Float(i), b = fy - Float(j), p = g.at + j * g.w + i
        // A strip one dot wide or high has nothing beside that dot.
        let r = g.w > 1 ? 1 : 0, d = g.h > 1 ? g.w : 0
        return (p[0] * (1 - a) + p[r] * a) * (1 - b) + (p[d] * (1 - a) + p[d + r] * a) * b
    }

    // How bright white paint is shown, and how much of the difference between a bright and a dark
    // corner is left (of its colour: a wall in lamplight stays a little warm). A floor keeps more of
    // both: what shines on it is no light on the paint, and is dealt with by itself (`level`).
    static let white = log(Float(232)), keep: (light: Float, tint: Float) = (0.15, 0.25), keepOnFloor: (light: Float, tint: Float) = (0.25, 0.45)

    /// Light in a home runs from bluish by the window to orange under a lamp, and is hardly ever green or pink.
    /// How far (0...1) the difference `d` between two colours (logarithms) can be put down to the light; the rest is paint.
    static func isLight(_ d: SIMD4<Float>) -> Float {
        let warm = abs(d.x - d.z) / 2, green = abs(d.y - (d.x + d.z) / 2)
        return 1 - smooth((max(warm / 0.22, green / 0.09) - 0.4) / 0.6)
    }
    /// What white paint looks like in most of these lights; where all is painted green, still no greener than a lamp may be.
    static func usualLight(_ lamps: [SIMD4<Float>]) -> SIMD4<Float>? {
        guard !lamps.isEmpty else { return nil }
        func middle(_ v: [Float]) -> Float { v.sorted()[v.count / 2] }
        let l = middle(lamps.map(light)), warm = middle(lamps.map { ($0.x - $0.z) / 2 }), green = middle(lamps.map { $0.y - ($0.x + $0.z) / 2 })
        let w = max(-0.2, min(0.2, warm)), g = max(-0.035, min(0.035, green)), t = SIMD4(w - g / 3, g * 2 / 3, -w - g / 3, 0)
        return SIMD4(repeating: l - light(t)) + t
    }

    /// What to add to a logarithmic colour where white paint looks like `lamp`.
    static func answer(_ lamp: SIMD4<Float>, _ keep: (light: Float, tint: Float) = keep) -> SIMD4<Float> {
        let l = light(lamp), tint = lamp - SIMD4(repeating: l)
        var a = SIMD4(repeating: (white - l) * (1 - keep.light)) - tint * (1 - keep.tint)
        a.w = 0
        return a
    }

    /// How bright and of what colour the light is, told from the brightest paint among these colours (logarithms): white walls, doors and frames.
    static func lamp(_ cells: [SIMD4<Float>]) -> SIMD4<Float>? {
        guard cells.count >= 40 else { return nil }
        let by = cells.map(light).sorted(), top = by[by.count * 82 / 100]
        var sum = SIMD4<Float>.zero, n: Float = 0
        for c in cells where abs(light(c) - top) < 0.09 { sum += c; n += 1 }
        return n > 0 ? sum / n : nil
    }

    /// The light along a wall: what the paint within a metre looks like, and where there is none, what the photos of that place say.
    static func lamps(_ g: Grid<SIMD4<Float>>, _ told: Grid<SIMD4<Float>>) -> Grid<SIMD4<Float>> {
        let block = 16, w = (g.w - 1) / block + 1, h = (g.h - 1) / block + 1, out = Grid<SIMD4<Float>>(w, h, .zero)
        for by in 0..<h { for bx in 0..<w {
            var cells: [SIMD4<Float>] = [], say = SIMD4<Float>.zero
            for y in stride(from: max(0, (by - 2) * block), to: min(g.h, (by + 3) * block), by: 3) { for x in stride(from: max(0, (bx - 2) * block), to: min(g.w, (bx + 3) * block), by: 3) {
                if g.at[y * g.w + x].w > 0 { cells.append(ln(g.at[y * g.w + x])) }
                say += told.at[y * g.w + x]
            } }
            var here = lamp(cells) ?? .zero
            if say.w > 0 { say /= say.w; if cells.count < 40 { here = say } else {
                // Only so much darker than the photos say, and only of a colour that light can have: the rest of the difference is paint.
                let d = here - say, l = light(d), t = d - SIMD4(repeating: l), trust = isLight(d)
                here = say + (SIMD4(repeating: max(-0.15, l)) + t) * trust
            } }
            if cells.count >= 40 || say.w > 0 { here.w = 1; out.at[by * w + bx] = here }
        } }
        let whole = fill(out)
        for i in 0..<whole.count { whole.at[i].w = 1 }
        let soft = blur(whole, 0.8)
        for i in 0..<soft.count { soft.at[i] /= soft.at[i].w }
        return soft
    }

    /// Light falls off slowly over a wall or a floor; paint, wood and rugs change from one hand's
    /// breadth to the next. So whatever changes slowly is taken to be light and is evened out, and
    /// what changes quickly stays. `aim` is what the light alone would ask for. The answer is what to
    /// add to the logarithm of each colour, 4 cm to a dot.
    static func evened(_ g: Grid<SIMD4<Float>>, keep: Float = keep.light, aim aimed: (Int, Int) -> SIMD4<Float>?) -> Grid<SIMD4<Float>> {
        // Two dots to one, as logarithms.
        let w = max(2, (g.w + 1) / 2), h = max(2, (g.h + 1) / 2), raw = Grid<SIMD4<Float>>(w, h, .zero)
        for y in 0..<g.h { for x in 0..<g.w { let c = g.at[y * g.w + x]; if c.w > 0 { raw.at[min(h - 1, y / 2) * w + min(w - 1, x / 2)] += SIMD4(c.x, c.y, c.z, 1) } } }
        for i in 0..<raw.count where raw.at[i].w > 0 { var l = ln(raw.at[i] / raw.at[i].w); l.w = 1; raw.at[i] = l }
        let u = blur(raw, 1.1)
        for i in 0..<u.count { u.at[i] = u.at[i].w > 0.15 ? SIMD4(u.at[i].x / u.at[i].w, u.at[i].y / u.at[i].w, u.at[i].z / u.at[i].w, 1) : .zero }
        /// From one dot to the next: how the light is to change. Nought across the edge of a rug.
        func change(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
            guard a.w > 0, b.w > 0 else { return .zero }
            var d = b - a; d.w = 0
            let l = light(d), c = d - SIMD4(repeating: l), size = abs(l) + 2.5 * max(abs(c.x), abs(c.y), abs(c.z)), edge = smooth((size - 0.05) / 0.09)
            return d * (-(1 - keep) * (1 - edge))
        }
        struct Level { let w: Int, h: Int; let gx: Grid<SIMD4<Float>>, gy: Grid<SIMD4<Float>>, aim: Grid<SIMD4<Float>> }
        let gx = Grid<SIMD4<Float>>(w, h, .zero), gy = Grid<SIMD4<Float>>(w, h, .zero), aim = Grid<SIMD4<Float>>(w, h, .zero)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            if x + 1 < w { gx.at[i] = change(u.at[i], u.at[i + 1]) }
            if y + 1 < h { gy.at[i] = change(u.at[i], u.at[i + w]) }
            if var a = aimed(x, y) { a.w = 1; aim.at[i] = a }
        } }
        var levels = [Level(w: w, h: h, gx: gx, gy: gy, aim: aim)]
        while levels.last!.w > 6 && levels.last!.h > 6 {
            let a = levels.last!, w = a.w / 2, h = a.h / 2, gx = Grid<SIMD4<Float>>(w, h, .zero), gy = Grid<SIMD4<Float>>(w, h, .zero), aim = Grid<SIMD4<Float>>(w, h, .zero)
            for y in 0..<h { for x in 0..<w {
                let i = y * 2 * a.w + x * 2
                gx.at[y * w + x] = ((a.gx.at[i] + a.gx.at[i + a.w]) * 0.5 + a.gx.at[i + 1] + a.gx.at[i + a.w + 1] + (x + 1 < w ? (a.gx.at[i + 2] + a.gx.at[i + a.w + 2]) * 0.5 : .zero)) * 0.5
                gy.at[y * w + x] = ((a.gy.at[i] + a.gy.at[i + 1]) * 0.5 + a.gy.at[i + a.w] + a.gy.at[i + a.w + 1] + (y + 1 < h ? (a.gy.at[i + 2 * a.w] + a.gy.at[i + 2 * a.w + 1]) * 0.5 : .zero)) * 0.5
                var s = SIMD4<Float>.zero; for j in [i, i + 1, i + a.w, i + a.w + 1] { let c = a.aim.at[j]; s += SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w) }
                aim.at[y * w + x] = s.w > 0 ? SIMD4(s.x / s.w, s.y / s.w, s.z / s.w, s.w / 4) : .zero
            } }
            levels.append(Level(w: w, h: h, gx: gx, gy: gy, aim: aim))
        }
        var x = Grid<SIMD4<Float>>(levels.last!.w, levels.last!.h, .zero)
        for n in stride(from: levels.count - 1, through: 0, by: -1) {
            let l = levels[n], w = l.w, h = l.h
            if n < levels.count - 1 {
                let up = Grid<SIMD4<Float>>(w, h, .zero)
                for y in 0..<h { for i in 0..<w { up.at[y * w + i] = soft(x, (Float(i) + 0.5) / 2 - 0.5, (Float(y) + 0.5) / 2 - 0.5) } }
                x = up
            }
            // Over about a metre the aim has its way.
            let size = Float(1 << n) * step * 2, hold = size * size / (0.9 * 0.9)
            for _ in 0..<(n == levels.count - 1 ? 200 : 16) { for odd in 0..<2 {
                let v = x
                each(h, atOnce: 24) { y in
                    for i in stride(from: (y + odd) & 1, to: w, by: 2) {
                        let k = y * w + i
                        var s = SIMD4<Float>.zero, m: Float = 0
                        if i > 0 { s += v.at[k - 1] + l.gx.at[k - 1]; m += 1 }
                        if i + 1 < w { s += v.at[k + 1] - l.gx.at[k]; m += 1 }
                        if y > 0 { s += v.at[k - w] + l.gy.at[k - w]; m += 1 }
                        if y + 1 < h { s += v.at[k + w] - l.gy.at[k]; m += 1 }
                        let a = l.aim.at[k]; let q = hold * a.w
                        let next = (s + a * q) / (m + q)
                        v.at[k] += (next - v.at[k]) * 1.5
                    }
                }
            } }
        }
        for i in 0..<x.count { x.at[i].w = 1 }
        let out = blur(x, 2.5)
        for i in 0..<out.count { out.at[i] /= out.at[i].w; out.at[i].w = 0 }
        return out
    }

    // MARK: 5. Which photo has which place

    /// One photo's patch at one size.
    struct Tile { var x0: Int; var y0: Int; var g: Grid<Dot>
        @inline(__always) func at(_ x: Int, _ y: Int) -> Dot { x >= x0 && y >= y0 && x < x0 + g.w && y < y0 + g.h ? g.at[(y - y0) * g.w + x - x0] : .zero }
        func half() -> Tile {
            let nx = x0 >> 1, ny = y0 >> 1, w = ((x0 + g.w + 1) >> 1) - nx, h = ((y0 + g.h + 1) >> 1) - ny, out = Grid<Dot>(w, h, .zero)
            for y in 0..<h { for x in 0..<w {
                var s = SIMD4<UInt32>.zero, q: UInt32 = 0
                for (i, j) in [(0, 0), (1, 0), (0, 1), (1, 1)] { let v = at((nx + x) * 2 + i, (ny + y) * 2 + j); if v.w > 0 { s = s &+ SIMD4<UInt32>(truncatingIfNeeded: v); q += 1 } }
                if q > 0 { let c = s / q; out.at[y * w + x] = Dot(UInt8(c.x), UInt8(c.y), UInt8(c.z), UInt8(max(1, s.w / 4))) }
            } }
            return Tile(x0: nx, y0: ny, g: out)
        }
    }

    /// Gives every coarse dot the photo that saw it best, with as few and as quiet borders as
    /// possible: a border costs little where both photos look the same. Settled for large blocks first,
    /// then finer. 0 is none; n + 1 is the photo of `mine[n]`. The last byte of a tile says how good the photo is there.
    static func choose<Mark: FixedWidthInteger & UnsignedInteger>(_ w: Int, _ h: Int, _ tiles: [Tile], calmly: Float = 1) -> Grid<Mark> {
        let depth = 4
        var sizes = [tiles]; for _ in 1..<depth { let last = sizes.last!; sizes.append(gather(last.count) { last[$0].half() }) }
        var marks = Grid<Mark>(1, 1, 0)
        for n in stride(from: depth - 1, through: 0, by: -1) {
            let lw = ((w - 1) >> n) + 1, lh = ((h - 1) >> n) + 1, now = Grid<Mark>(lw, lh, 0), tiles = sizes[n]
            @inline(__always) func cost(_ d: Dot) -> Float { d.w == 0 ? 9 : -log(Float(d.w) / 255) }
            each(lh, atOnce: 4) { y in for x in 0..<lw {
                let from = n == depth - 1 ? 0 : marks.at[(y >> 1) * marks.w + (x >> 1)]
                if from > 0, tiles[Int(from) - 1].at(x, y).w > 0 { now.at[y * lw + x] = from; continue }
                var best: Mark = 0, most: UInt8 = 0
                for (k, t) in tiles.enumerated() { let q = t.at(x, y).w; if q > most { most = q; best = Mark(k + 1) } }
                now.at[y * lw + x] = best
            } }
            @inline(__always) func apart(_ a: Mark, _ b: Mark, _ x: Int, _ y: Int) -> Float {
                if a == 0 || b == 0 { return 0 }
                let p = tiles[Int(a) - 1].at(x, y), q = tiles[Int(b) - 1].at(x, y)
                guard p.w > 0, q.w > 0 else { return 0.9 }
                let d = simd_abs(SIMD4<Float>(p) - SIMD4<Float>(q))
                return min(1, (d.x + d.y + d.z) / 90)
            }
            for _ in 0..<(n == 0 ? 4 : 6) { for odd in 0..<2 { each(lh, atOnce: 4) { y in for x in stride(from: (y + odd) & 1, to: lw, by: 2) {
                let i = y * lw + x, mine = now.at[i]
                guard mine > 0 else { continue }
                let near = (x > 0 ? now.at[i - 1] : mine, x + 1 < lw ? now.at[i + 1] : mine, y > 0 ? now.at[i - lw] : mine, y + 1 < lh ? now.at[i + lw] : mine)
                if near.0 == mine, near.1 == mine, near.2 == mine, near.3 == mine { continue }
                func whole(_ m: Mark) -> Float {
                    let d = tiles[Int(m) - 1].at(x, y)
                    guard d.w > 0 else { return .infinity }
                    var c = cost(d)
                    for (o, ox, oy) in [(near.0, x - 1, y), (near.1, x + 1, y), (near.2, x, y - 1), (near.3, x, y + 1)] where o != m && o > 0 { c += calmly * (0.12 + 0.9 * (apart(m, o, x, y) + apart(m, o, ox, oy))) }
                    return c
                }
                var best = mine, least = whole(mine)
                for o in [near.0, near.1, near.2, near.3] where o > 0 && o != best { let c = whole(o); if c < least { least = c; best = o } }
                now.at[i] = best
            } } } }
            marks = now
        }
        return marks
    }
}
extension Surfaces {
    // MARK: 4. What the floor is made of

    /// A rug, or a part of the floor with tiles: a rectangle, in coarse dots, that may be turned.
    struct Rug {
        var mid: SIMD2<Float>, along: SIMD2<Float>, low: SIMD2<Float>, high: SIMD2<Float>
        @inline(__always) func own(_ x: Float, _ y: Float) -> SIMD2<Float> { let d = SIMD2(x, y) - mid; return SIMD2(simd_dot(d, along), along.x * d.y - along.y * d.x) }
        @inline(__always) func holds(_ x: Float, _ y: Float, _ more: Float = 0) -> Bool { let o = own(x, y); return o.x > low.x - more && o.x < high.x + more && o.y > low.y - more && o.y < high.y + more }
        var area: Float { (high.x - low.x) * (high.y - low.y) }
    }
    struct Ground {
        /// The piece each coarse dot belongs to: 0 not known, 255 a small thing that lies about.
        var pieces: Grid<UInt8>
        var rugs: [Rug]
        /// What each dot is of, whatever light it lies in and whether it was seen or not: first the rugs, from 1, then the floors, most of all `main`.
        var on: Grid<UInt8>
        var main: UInt8
    }

    /// How far two colours (logarithms) are from each other; the tint counts for more than the brightness.
    @inline(__always) static func apart(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float { let d = a - b, l = d.x * 0.3 + d.y * 0.59 + d.z * 0.11; return abs(l) + 1.5 * (abs(d.x - l) + abs(d.z - l)) }

    /// The same boards under another lamp are `k` times as bright, and where they shine the light itself lies over them
    /// like a haze, `s` in red, green and blue alike. `off` is how badly `c` can be told from `m` in this way.
    static func haze(_ c: SIMD4<Float>, over m: SIMD4<Float>) -> (k: Float, s: Float, off: Float) {
        let a = SIMD3(m.x, m.y, m.z), b = SIMD3(c.x, c.y, c.z), am = a.sum() / 3, bm = b.sum() / 3, da = a - am, db = b - bm, v = simd_length_squared(da)
        // Grey boards look the same with a haze over them as brighter ones without.
        guard v > am * am * 0.02 else { let k = bm / max(1, am); return (k, 0, simd_length(db - da * k) / 1.7) }
        let k = simd_dot(da, db) / v
        return (k, bm - k * am, simd_length(db - da * k) / 1.7)
    }

    /// Whether `c` can be the same boards as `b` (logarithms), darker or with more light upon them: shine makes brown boards
    /// white, never white ones brown. From 0 to 1; less than 1 where the shine would have to hide the half of them.
    static func can(_ c: SIMD4<Float>, be b: SIMD4<Float>) -> Float {
        let p = ex(c), h = haze(p, over: ex(b)), l = light(p)
        return h.off < 3 + l * 0.05 && h.s > -12 && h.k > 0.15 && h.k < 1.6 ? (h.s < l * 0.5 ? 1 : 0.6) : 0
    }
    /// The colour of the boards among these: the most usual one, unless that is only the shine on another.
    static func boards(_ cells: [SIMD4<Float>]) -> SIMD4<Float>? {
        guard let first = main(cells, within: 0.2) else { return nil }
        var all = [first], rest = cells
        while all.count < 4 {
            let last = all[all.count - 1]
            rest = rest.filter { let d = simd_abs($0 - last); return max(d.x, d.y, d.z) > 0.25 }
            guard rest.count > cells.count / 12, let next = main(rest, within: 0.2) else { break }
            all.append(next)
        }
        let some = stride(from: 0, to: cells.count, by: cells.count / 2000 + 1).map { cells[$0] }
        let much = all.map { b in some.reduce(Float(0)) { $0 + can($1, be: b) } }
        return all[much.firstIndex { $0 >= (much.max() ?? 0) * 0.6 } ?? 0]
    }

    /// How strange the light would have to be for `c` to be the boards or the rug `m`: 0 is the very same, and from 1 on it can
    /// hardly be. Shade costs little, a haze of light over it more, and another tint most of all. Neither is a logarithm.
    /// Without `shaded` it does not matter how dark or bright it is.
    static func strange(_ c: SIMD4<Float>, as m: SIMD4<Float>, shaded: Bool = true) -> Float {
        let h = haze(c, over: m), l = max(20, light(c)), k = log(max(0.01, h.k))
        let shade = shaded ? max(0, -k - 0.2) * 0.35 + max(0, k - 0.1) * 0.8 : 0
        // Grey and white are yellow under a lamp and blue by a window: that tint costs less than any other.
        if h.s == 0 { var d = ln(c) - ln(m); d -= SIMD4(repeating: (d.x + d.y + d.z) / 3); let q = (d.x - d.z) / 2; return simd_length(SIMD3(d.x - q, d.y, d.z + q)) * 10 + abs(q) * 2.6 + shade }
        return h.off / (4 + l * 0.05) + shade + max(0, h.s) / l * 0.6 + max(0, -h.s - 8) * 0.02
    }
    /// The rectangle of cells round (x, y) that is worth the most: the sum of `v` in it, and along its sides that of the lines
    /// there, `upright` to the left of each cell and `level` above it. All are looked at (Kadane, for each pair of rows).
    static func richest(_ v: [Float], upright: [Float], level: [Float], _ w: Int, _ h: Int, round x: Int, _ y: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int, sum: Float) {
        var best = (x0: 0, y0: 0, x1: 0, y1: 0, sum: Float(0))
        guard v.count >= w * h, upright.count >= (w + 1) * h, level.count >= w * (h + 1), (0..<w).contains(x), (0..<h).contains(y) else { return best }
        var cells = [Float](repeating: 0, count: w), lines = [Float](repeating: 0, count: w + 1), down = cells, along = lines
        v.withUnsafeBufferPointer { v in upright.withUnsafeBufferPointer { upright in level.withUnsafeBufferPointer { level in
            cells.withUnsafeMutableBufferPointer { cells in lines.withUnsafeMutableBufferPointer { lines in down.withUnsafeMutableBufferPointer { down in along.withUnsafeMutableBufferPointer { along in
                for top in stride(from: y, through: 0, by: -1) {
                    for i in 0..<w { cells[i] += v[top * w + i]; down[i] = cells[i] + level[top * w + i] }
                    for i in 0...w { lines[i] += upright[top * (w + 1) + i]; along[i] = lines[i] }
                    for bottom in y..<h {
                        if bottom > y {
                            for i in 0..<w { down[i] += v[bottom * w + i] }
                            for i in 0...w { along[i] += upright[bottom * (w + 1) + i] }
                        }
                        let under = (bottom + 1) * w
                        var sum = down[x] + level[under + x], left = sum + along[x], from = x
                        for i in stride(from: x - 1, through: 0, by: -1) { sum += down[i] + level[under + i]; if sum + along[i] > left { left = sum + along[i]; from = i } }
                        sum = 0; var right = along[x + 1], to = x
                        for i in x + 1..<max(x + 1, w) { sum += down[i] + level[under + i]; if sum + along[i + 1] > right { right = sum + along[i + 1]; to = i } }
                        if left + right > best.sum { best = (from, top, to + 1, bottom + 1, left + right) }
                    }
                }
            } } } }
        } } }
        return best
    }

    /// Boards, tiles and rugs, told apart by their colour. Dots of 4 cm hang together while the
    /// step from one to the next is no larger than what is usual inside a piece (Felzenszwalb and
    /// Huttenlocher, "Efficient graph-based image segmentation"). A piece with straight edges round it is a rug.
    /// `fixed` is where nobody walks: 1 under the cabinets, 2 outside the walls.
    static func ground(_ g: Grid<SIMD4<Float>>, fixed: Grid<UInt8>, _ even: (Int, Int) -> SIMD4<Float>) -> Ground {
        let w = (g.w + 1) / 2, h = (g.h + 1) / 2, raw = Grid<SIMD4<Float>>(w, h, .zero), out = Grid<UInt8>(g.w, g.h, 0)
        for y in 0..<g.h { for x in 0..<g.w { let c = g.at[y * g.w + x]; if c.w > 0 { var l = ln(c) + even(x, y); l.w = 1; raw.at[y / 2 * w + x / 2] += l } } }
        for i in 0..<raw.count where raw.at[i].w > 0 { raw.at[i] /= raw.at[i].w }
        let u = blur(raw, 0.9)
        for i in 0..<u.count { u.at[i] = raw.at[i].w > 0 && u.at[i].w > 0.1 ? SIMD4(u.at[i].x / u.at[i].w, u.at[i].y / u.at[i].w, u.at[i].z / u.at[i].w, 1) : .zero }
        // The steps, small ones first.
        var steps: [(Float, Int32, Int32)] = []; steps.reserveCapacity(u.count * 4)
        for y in 0..<h { for x in 0..<w { let i = y * w + x
            guard u.at[i].w > 0 else { continue }
            for (j, ok) in [(i + 1, x + 1 < w), (i + w, y + 1 < h), (i + w + 1, x + 1 < w && y + 1 < h), (i + w - 1, x > 0 && y + 1 < h)] where ok && u.at[j].w > 0 { steps.append((apart(u.at[i], u.at[j]), Int32(i), Int32(j))) }
        } }
        steps.sort { $0.0 < $1.0 }
        var up = (0..<Int32(u.count)).map { $0 }, size = [Int32](repeating: 1, count: u.count), rough = [Float](repeating: 0, count: u.count)
        func root(_ i: Int32) -> Int32 { var i = i; while up[Int(i)] != i { up[Int(i)] = up[Int(up[Int(i)])]; i = up[Int(i)] }; return i }
        let ease: Float = 5
        for (s, i, j) in steps {
            let p = root(i), q = root(j)
            guard p != q, s <= min(rough[Int(p)] + ease / Float(size[Int(p)]), rough[Int(q)] + ease / Float(size[Int(q)])) else { continue }
            let (a, b) = size[Int(p)] >= size[Int(q)] ? (p, q) : (q, p)
            up[Int(b)] = a; size[Int(a)] += size[Int(b)]; rough[Int(a)] = max(rough[Int(a)], rough[Int(b)], s)
        }
        var cells: [Int32: [Int32]] = [:]
        for i in 0..<u.count where u.at[i].w > 0 { let r = root(Int32(i)); if size[Int(r)] >= 40 { cells[r, default: []].append(Int32(i)) } }
        let list = cells.values.sorted { ($0.count, $0[0]) > ($1.count, $1[0]) }.prefix(250), of = Grid<UInt8>(w, h, 0)
        for i in 0..<u.count where u.at[i].w > 0 { of.at[i] = 255 }
        for (k, p) in list.enumerated() { for i in p { of.at[Int(i)] = UInt8(k + 1) } }
        for y in 0..<g.h { for x in 0..<g.w where g.at[y * g.w + x].w > 0 { out.at[y * g.w + x] = of.at[y / 2 * w + x / 2] } }
        let colour = list.map { p in p.reduce(SIMD4<Float>.zero) { $0 + u.at[Int($1)] } / Float(p.count) }

        // MARK: Rugs
        /// The smallest rectangle round these pieces, a few stray dots left out.
        func round(_ pieces: [Int], turned: SIMD2<Float>? = nil, stray: Int = 100) -> Rug {
            var p: [SIMD2<Float>] = []
            for k in pieces { for i in list[k] { p.append(SIMD2(Float(Int(i) % w) + 0.5, Float(Int(i) / w) + 0.5)) } }
            let mid = p.reduce(.zero, +) / Float(p.count)
            func box(_ e: SIMD2<Float>) -> Rug {
                let s = p.map { simd_dot($0 - mid, e) }.sorted(), t = p.map { e.x * ($0.y - mid.y) - e.y * ($0.x - mid.x) }.sorted(), n = p.count / stray
                return Rug(mid: mid, along: e, low: SIMD2(s[n], t[n]) - 0.5, high: SIMD2(s[p.count - 1 - n], t[p.count - 1 - n]) + 0.5)
            }
            if p.count > 1500 { let every = p.count / 1500 + 1; p = stride(from: 0, to: p.count, by: every).map { p[$0] } }
            if let turned { return box(turned) }
            // Most lie along the walls: another angle must be clearly better.
            var best = box([1, 0]), least = best.area * 0.94
            for d in stride(from: Float(-44), through: 45, by: 3) { let r = box(SIMD2(cos(d * .pi / 180), sin(d * .pi / 180))); if r.area < least { least = r.area; best = r } }
            return best
        }
        /// How much of what is seen inside a rectangle belongs to these pieces.
        func share(_ r: Rug, _ pieces: Set<UInt8>) -> Float {
            var mine: Float = 0, all: Float = 0
            for y in 0..<h { for x in 0..<w where of.at[y * w + x] > 0 && r.holds(Float(x) + 0.5, Float(y) + 0.5, -1.5) { if pieces.contains(of.at[y * w + x]) { mine += 1; all += 1 } else { all += of.at[y * w + x] == 255 ? 0.3 : 1 } } }
            return all > 0 ? mine / all : 0
        }
        // Its colours once more, 2 cm to a dot and not softened, for its edges.
        let fine = Grid<SIMD4<Float>>(g.w, g.h, .zero)
        each(g.h, atOnce: 8) { y in for x in 0..<g.w { let c = g.at[y * g.w + x]; if c.w > 0 { var l = ln(c) + even(x, y); l.w = 1; fine.at[y * g.w + x] = l } } }
        func mean(_ p: SIMD2<Float>, _ d: SIMD2<Float>, _ from: Float, _ to: Float) -> SIMD4<Float> {
            var s = SIMD4<Float>.zero
            for k in stride(from: from, through: to, by: 1) { let q = p + d * k, x = Int(q.x), y = Int(q.y); if q.x >= 0, q.y >= 0, x < g.w, y < g.h { s += fine.at[y * g.w + x] } }
            return s.w > 0 ? s / s.w : .zero
        }
        var rugs: [Rug] = [], used = Set<Int>(), found: [(rug: Rug, pieces: [Int], border: Float)] = []
        /// The same boards as `b` under other light: brighter or darker, and paler where they shine, but of the same tint.
        func other(_ c: SIMD4<Float>, than b: SIMD4<Float>) -> Bool {
            let lb = light(b), lc = light(c), tb = SIMD2(b.x - lb, b.z - lb), tc = SIMD2(c.x - lc, c.z - lc)
            let k = max(0.4, min(1.9, simd_dot(tb, tc) / max(1e-4, simd_length_squared(tb)))), off = simd_length(tc - tb * k)
            return off > (lc < lb - 0.4 ? 0.2 : 0.12) || lc - lb > 0.45
        }
        // The floor itself is not simply the largest piece, for that may be nothing but the shine of a window. It is what most of the others can be too.
        // What is brighter in the photos than white paper beside it is light and no colour.
        let bright = list.map { p in
            let some = stride(from: 0, to: p.count, by: p.count / 200 + 1).compactMap { n -> Float? in let i = Int(p[n]), c = g.at[min(g.h - 1, i / w * 2) * g.w + min(g.w - 1, i % w * 2)]; return c.w > 0 ? min(c.x, c.y, c.z) : nil }.sorted()
            return some.isEmpty ? false : some[some.count / 2] > 245
        }
        let first = bright.contains(false) ? Array(list.indices.filter { !bright[$0] }.prefix(12)) : Array(list.indices.prefix(12))
        let much = first.map { b in list.indices.reduce(Float(0)) { $0 + can(colour[$1], be: colour[b]) * Float(list[$1].count) * (bright[$1] ? 0.25 : 1) } }
        let plain = much.indices.max { much[$0] < much[$1] }.map { colour[first[$0]] } ?? .zero, floor = ex(plain)
        func another(_ c: SIMD4<Float>) -> Bool { other(c, than: plain) }
        // Where no shine lies on it the same floor has a deeper colour, which a colour with shine upon it cannot tell.
        say("    the floor is \(css(floor)) of \(zip(first, much).map { "\(css(ex(colour[$0]))) \(list[$0].count) \(Int($1))" }), \(bright.filter { $0 }.count) too bright")
        let boards = [floor] + zip(colour, list).filter { $1.count >= 60 && can(plain, be: $0) > 0 }.prefix(8).map { ex($0.0) }
        func fromFloor(_ c: SIMD4<Float>) -> Float { boards.reduce(Float(9)) { min($0, strange(c, as: $1)) } }
        /// The colours of the cells as they are, and how strange the light would have to be for each to be of the floor.
        let real = gather(u.count) { u.at[$0].w > 0 ? ex(u.at[$0]) : .zero }, asFloor = gather(u.count) { u.at[$0].w > 0 ? fromFloor(real[$0]) : 0 }
        /// How well both sides of a line can be told apart along it, from `begin` to `end`: how far they were seen, and how far the step is a sharp one.
        func edge(_ r: Rug, _ side: Int, _ move: Float) -> (seen: Float, sharp: Float, long: Float) {
            let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, across = SIMD2(-r.along.y, r.along.x), d = (flat ? across : r.along) * out
            let line = (flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x)) + move, begin = flat ? r.low.x : r.low.y, end = flat ? r.high.x : r.high.y
            var seen: Float = 0, sharp: Float = 0, long: Float = 0
            for t in stride(from: begin + 2, to: end - 2, by: 1) {
                let p = flat ? r.mid + r.along * t + across * line : r.mid + r.along * line + across * t, a = mean(p, -d, 1.5, 5.5), b = mean(p, d, 1.5, 5.5)
                long += 1
                guard a.w > 0, b.w > 0 else { continue }
                seen += 1
                // It may lie a little askew, by 4 cm at most.
                let all = apart(a, b)
                guard all > 0.2 else { continue }
                for n in [Float(0), 1, -1, 2, -2] { let q = p + d * n, c = mean(q, -d, 0.5, 1.5), e = mean(q, d, 0.5, 1.5); if c.w > 0, e.w > 0, apart(c, e) > all * 0.6 { sharp += 1; break } }
            }
            return (seen, sharp, long)
        }
        /// Where the colour changes most along a side, not farther than a hand's length from where it is now.
        func settle(_ r: Rug, _ side: Int, within far: Float = 8) -> Float {
            let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, across = SIMD2(-r.along.y, r.along.x), d = (flat ? across : r.along) * out
            let line = flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x), begin = flat ? r.low.x : r.low.y, end = flat ? r.high.x : r.high.y
            var best = (Float(0), Float(0))
            for move in stride(from: -far, through: far, by: 1) {
                var sum: Float = 0
                for t in stride(from: begin + 2, to: end - 2, by: 2) {
                    let p = flat ? r.mid + r.along * t + across * (line + move) : r.mid + r.along * (line + move) + across * t, a = mean(p, -d, 0.5, 1.5), b = mean(p, d, 0.5, 1.5)
                    if a.w > 0, b.w > 0 { sum += min(1.5, apart(a, b)) }
                }
                if sum > best.0 { best = (sum, move) }
            }
            return best.1
        }
        func moved(_ r: Rug, _ side: Int, _ by: Float) -> Rug { var r = r; switch side { case 0: r.low.y += by; case 1: r.high.y += by; case 2: r.low.x += by; default: r.high.x += by }; return r }
        /// The rectangle, in cells, that holds the most of these colours and the least of the floor, near a piece of it.
        func richest(_ tones: [SIMD4<Float>], round at: SIMD2<Float>, turned e: SIMD2<Float>, coarse: Int, on: Bool, ground under: [SIMD4<Float>]) -> (rug: Rug, sum: Float)? {
            // Not more than 4 m to each side of its middle, or of the dot of it that is nearest to that.
            let f = SIMD2(-e.y, e.x), step = Float(coarse), n = 200 / coarse
            var v = [Float](repeating: 0, count: n * n), seen = [SIMD4<Float>](repeating: .zero, count: n * n)
            for y in 0..<n { for x in 0..<n {
                let p = at + e * ((Float(x) + 0.5) * step - 100) + f * ((Float(y) + 0.5) * step - 100), i = Int(p.x), j = Int(p.y)
                guard p.x >= 0, p.y >= 0, i < w, j < h else { v[y * n + x] = -0.05; continue }
                let k = j * w + i
                guard u.at[k].w > 0, min(real[k].x, real[k].y, real[k].z) < 236 else { v[y * n + x] = -0.03; continue }
                seen[y * n + x] = raw.at[k]
                guard !taken.at[k] || on else { v[y * n + x] = -1; continue }
                let own = tones.reduce(Float(9)) { min($0, strange(real[k], as: $1)) }, not = under.isEmpty ? asFloor[k] : under.reduce(Float(9)) { min($0, strange(real[k], as: $1)) }
                // Neither the one nor the other: something that lies there or stands on it.
                // What is brighter than all of the rug that is known, or of a little different tint, may be the shine of a window on something else.
                v[y * n + x] = min(own, not) > 1.4 ? -0.25 : max(-1.5, min(max(0, 1 - max(0, own - 0.12) * 4), (not - own) * 1.6))
            } }
            // A line between two cells: a sharp step, or the same colour on both sides of it, or not to be seen.
            func line(_ i: Int, _ d: Int) -> Float {
                let a = seen[i - 2 * d], b = seen[i - d], c = seen[i], e = seen[i + d]
                guard a.w > 0, b.w > 0, c.w > 0, e.w > 0 else { return 0 }
                let all = apart(a, e)
                return (all < 0.2 ? -0.6 : min(1, apart(b, c) / all * 2) * 1.6 - 0.6) * 7 / step
            }
            var upright = [Float](repeating: 0, count: (n + 1) * n), level = upright
            for y in 0..<n { for x in 2..<n - 1 { upright[y * (n + 1) + x] = line(y * n + x, 1); level[x * n + y] = line(x * n + y, n) } }
            let b = Self.richest(v, upright: upright, level: level, n, n, round: n / 2, n / 2)
            guard b.sum > 0 else { return nil }
            return (Rug(mid: at, along: e, low: SIMD2(Float(b.x0), Float(b.y0)) * step - 100, high: SIMD2(Float(b.x1), Float(b.y1)) * step - 100), b.sum * step * step)
        }
        /// The colours inside it that are not the floor's, the most usual ones first; none that is as usual all round it.
        func tones(_ r: Rug, _ first: SIMD4<Float>) -> [SIMD4<Float>] {
            var cells: [SIMD4<Float>] = [], within: [SIMD4<Float>] = [], round: [SIMD4<Float>] = []
            let more = max(10, min(r.high.x - r.low.x, r.high.y - r.low.y) * 0.3)
            for y in 0..<h { for x in 0..<w where u.at[y * w + x].w > 0 {
                let i = y * w + x, px = Float(x) + 0.5, py = Float(y) + 0.5
                if r.holds(px, py, -1) { within.append(real[i]); if asFloor[i] > 0.9 { var c = u.at[i]; c.w = 0; cells.append(c) } } else if !r.holds(px, py, 2), r.holds(px, py, more) { round.append(real[i]) }
            } }
            func part(_ all: [SIMD4<Float>], _ c: SIMD4<Float>) -> Float { let some = stride(from: 0, to: all.count, by: all.count / 600 + 1).map { all[$0] }; return some.isEmpty ? 0 : Float(some.filter { strange($0, as: c) < 0.3 }.count) / Float(some.count) }
            var all: [SIMD4<Float>] = [], rest = cells
            for _ in 0..<8 {
                guard all.count < 5, rest.count > max(12, cells.count / 14), let next = main(rest, within: 0.2) else { break }
                let c = ex(next)
                if part(within, c) > part(round, c) * 2.5 { all.append(c) }
                rest = rest.filter { let d = simd_abs($0 - next); return max(d.x, d.y, d.z) > 0.25 }
            }
            return [first] + all
        }
        func inside(_ a: Rug, _ b: Rug) -> Float {       // how much of `a` lies in `b`
            let n = 12; var sum = 0
            for i in 0..<n { for j in 0..<n { let o = a.low + (a.high - a.low) * SIMD2((Float(i) + 0.5) / Float(n), (Float(j) + 0.5) / Float(n)), p = a.mid + a.along * o.x + SIMD2(-a.along.y, a.along.x) * o.y; if b.holds(p.x, p.y) { sum += 1 } } }
            return Float(sum) / Float(n * n)
        }
        var foundTones: [[SIMD4<Float>]] = []
        let taken = Grid<Bool>(w, h, false)
        var paved = Set<Int>(), outers: [Rug] = []
        for k in list.indices where !used.contains(k) && list[k].count >= 60 {
            // The more a rug is like the boards round it, the more it is only its edges that tell it from them.
            var unlike = another(colour[k]) ? min(1, fromFloor(ex(colour[k])) / 0.55) : 0
            guard unlike > 0.3 || list[k].count >= 130 else { continue }
            let dots = list[k].map { SIMD2(Float(Int($0) % w) + 0.5, Float(Int($0) / w) + 0.5) }, middle = dots.reduce(.zero, +) / Float(dots.count), centre = dots.min { simd_distance_squared($0, middle) < simd_distance_squared($1, middle) } ?? middle
            // What lies on a rug, or on tiles, is to be told from those.
            let on = found.firstIndex { $0.rug.holds(centre.x * 2, centre.y * 2) }, under = on.map { foundTones[$0] } ?? []
            var own = [ex(colour[k])]
            func told(_ r: Rug) -> String { let m = (r.low + r.high) / 2, p = r.mid + r.along * m.x + SIMD2(-r.along.y, r.along.x) * m.y; return String(format: "%.2f × %.2f at %.2f, %.2f", (r.high.x - r.low.x) * step, (r.high.y - r.low.y) * step, p.x * step, p.y * step) }
            guard var hit = richest(own, round: centre, turned: [1, 0], coarse: 1, on: on != nil, ground: under) else { continue }
            for _ in 0..<2 { own = tones(hit.rug, own[0]); if let next = richest(own, round: centre, turned: [1, 0], coarse: 1, on: on != nil, ground: under) { hit = next } }
            // Most lie along the walls: another angle must be clearly better.
            if hit.rug.area > 60 {
                var turned = (SIMD2<Float>(1, 0), richest(own, round: centre, turned: [1, 0], coarse: 2, on: on != nil, ground: under)?.sum ?? 0); let straight = turned.1
                let angles = stride(from: Float(-44), through: 45, by: 3).filter { abs($0) > 2 }, sums = gather(angles.count) { n -> Float in let a = angles[n] * .pi / 180; return richest(own, round: centre, turned: SIMD2(cos(a), sin(a)), coarse: 2, on: on != nil, ground: under)?.sum ?? 0 }
                for (a, sum) in zip(angles, sums) where sum > max(turned.1, straight * 1.12) { turned = (SIMD2(cos(a * .pi / 180), sin(a * .pi / 180)), sum) }
                if turned.0.y != 0, let next = richest(own, round: centre, turned: turned.0, coarse: 1, on: on != nil, ground: under), next.sum > hit.sum * 1.1 { hit = next }
            }
            // From 4 cm to 2 cm.
            var r = Rug(mid: hit.rug.mid * 2, along: hit.rug.along, low: hit.rug.low * 2, high: hit.rug.high * 2)
            guard min(r.high.x - r.low.x, r.high.y - r.low.y) > 12 else { continue }
            // Each side is set where the colour changes most. Wherever both sides of it are seen, it has to be a sharp straight line; a spot of light or a shadow has none.
            for side in 0..<4 { let by = settle(r, side), e = edge(r, side, by); if e.seen >= 10, e.sharp > e.seen * 0.35 { r = moved(r, side, by) } }
            // Light from another lamp may lie on a strip of it. That ends softly, and the rug beyond it with a sharp line.
            for side in 0..<4 {
                let here = edge(r, side, 0)
                guard here.sharp < here.seen * 0.45 || here.seen < here.long * 0.3 else { continue }
                let out: Float = side % 2 == 0 ? -1 : 1
                var best: (by: Float, sharp: Float) = (0, 0)
                for n in 3...32 {
                    let by = Float(n) * out, e = edge(r, side, by)
                    if e.seen > e.long * 0.6, e.sharp > e.seen * 0.7, e.sharp > best.sharp { best = (by, e.sharp) }
                }
                if best.by != 0 { r = moved(r, side, best.by) }
            }
            var clear: Float = 0, whole: Float = 0
            for side in 0..<4 { let e = edge(r, side, 0); if e.seen >= 10 { clear += e.sharp * step; whole += e.seen * step } }
            // The mean colour of a pattern may be that of the boards. Then what lies just inside of each side tells it from the floor.
            var least: Float = 1
            for side in 0..<4 {
                let flat = side < 2, inward: Float = side % 2 == 0 ? 1 : -1, across = SIMD2(-r.along.y, r.along.x), line = flat ? (inward > 0 ? r.low.y : r.high.y) : (inward > 0 ? r.low.x : r.high.x)
                var sum: Float = 0, n: Float = 0
                for t in stride(from: (flat ? r.low.x : r.low.y) + 1, to: (flat ? r.high.x : r.high.y) - 1, by: 2) { for deep in [Float(2), 4, 6, 8] {
                    let at = line + inward * deep, p = flat ? r.mid + r.along * t + across * at : r.mid + r.along * at + across * t, x = Int(p.x / 2), y = Int(p.y / 2)
                    if p.x >= 0, p.y >= 0, x < w, y < h, u.at[y * w + x].w > 0 { sum += boards.reduce(Float(1)) { min($0, strange(real[y * w + x], as: $1, shaded: false)) }; n += 1 }
                } }
                if n > 20 { least = min(least, sum / n / 0.5) }
            }
            unlike = max(unlike, smooth((least - 0.8) / 0.15))
            let need = 0.92 - 0.42 * smooth((unlike - 0.4) / 0.55), odd = on != nil || r.along.y != 0, round = 2 * (r.high.x - r.low.x + r.high.y - r.low.y) * step
            say("    piece \(k) \(css(ex(colour[k]))) of \(dots.count): \(told(r)), clear \(clear) of \(whole) m, \(need) needed, sides \((0..<4).map { let e = edge(r, $0, 0); return "\(Int(e.sharp))/\(Int(e.seen))/\(Int(e.long))" }), on \(on ?? -1), \(own.map(css))")
            guard clear > 0.7, clear > whole * max(need, odd ? 0.75 : 0), unlike > 0.5 || whole > round * 0.55, min(r.high.x - r.low.x, r.high.y - r.low.y) > 16 else { continue }
            guard !found.indices.contains(where: { $0 != on && inside(r, found[$0].rug) > 0.5 || inside(found[$0].rug, r) > 0.5 && found[$0].rug.area > r.area * 0.5 }) else { continue }
            // Many have a border all round: one more line, a hand's breadth or two farther out.
            var frame = (Float(0), Float(0))
            let across = SIMD2(-r.along.y, r.along.x)
            for more in stride(from: Float(2), through: 14, by: 1) {
                var seen: Float = 0, sharp: Float = 0
                for side in 0..<4 {
                    let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, d = (flat ? across : r.along) * out, line = (flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x)) + out * more
                    for t in stride(from: (flat ? r.low.x : r.low.y) - more + 1, to: (flat ? r.high.x : r.high.y) + more - 1, by: 1) {
                        let p = flat ? r.mid + r.along * t + across * line : r.mid + r.along * line + across * t, a = mean(p, -d, 0.5, 1.5), b = mean(p, d, 0.5, 1.5)
                        guard a.w > 0, b.w > 0 else { continue }
                        seen += 1; if apart(a, b) > 0.3, another(a), !another(b) { sharp += 1 }
                    }
                }
                if seen > 25, sharp / seen > max(0.5, frame.0 + 0.02) { frame = (sharp / seen, more) }
            }
            var outer = Rug(mid: r.mid, along: r.along, low: r.low - frame.1, high: r.high + frame.1)
            if frame.1 > 0 { for side in 0..<4 { let by = settle(outer, side, within: 2), e = edge(outer, side, by); if e.seen >= 10, e.sharp > e.seen * 0.35 { outer = moved(outer, side, by) } } }
            // Or it is not as wide on every side, because the pattern in the middle ended here at one of its lines and there at another.
            // Then each side goes out for itself, over everything that is not the floor, up to where the floor begins.
            if frame.1 == 0 {
                var by = [Float](repeating: 0, count: 4)
                for side in 0..<4 {
                    let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, line = flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x)
                    for n in 1...14 {
                        var strangers: Float = 0, seen: Float = 0
                        for t in stride(from: (flat ? r.low.x : r.low.y) + 1, to: (flat ? r.high.x : r.high.y) - 1, by: 1) {
                            let at = line + out * (Float(n) - 0.5), p = flat ? r.mid + r.along * t + across * at : r.mid + r.along * at + across * t, c = mean(p, .zero, 0, 0)
                            guard c.w > 0 else { continue }
                            strangers += boards.reduce(Float(1)) { min($0, strange(ex(c), as: $1, shaded: false) * 2) }; seen += 1
                        }
                        // It begins clearly and ends clearly, or it is only the light on the floor.
                        if strangers < seen * 0.2, seen >= 12 { by[side] = Float(n - 1); break }
                        if strangers < seen * (n == 1 ? 0.85 : 0.5) || seen < 12 { break }
                    }
                }
                let wide = by.filter { $0 >= 2 }
                if wide.count >= 2 { frame.1 = wide.min()!; outer = r; for side in 0..<4 { outer = moved(outer, side, by[side] * (side % 2 == 0 ? -1 : 1)) } }
            }
            // Where a side lies hidden, under a sofa say, the border that runs up to it on the left or on the right tells how far it is.
            if frame.1 > 0 { for side in 0..<4 {
                let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, e = edge(outer, side, 0)
                guard e.seen < e.long * 0.3 else { continue }
                let line = flat ? (out < 0 ? outer.low.y : outer.high.y) : (out < 0 ? outer.low.x : outer.high.x), ends = flat ? (r.low.x, r.high.x) : (r.low.y, r.high.y)
                var far = 0
                for n in 1...25 {
                    var mine = 0, others = 0
                    for k in 0..<Int(frame.1) { for t in [ends.0 - Float(k) - 0.5, ends.1 + Float(k) + 0.5] {
                        let at = line + out * (Float(n) - 0.5), p = flat ? r.mid + r.along * t + across * at : r.mid + r.along * at + across * t, c = mean(p, .zero, 0, 0)
                        if c.w > 0 { if another(c) { mine += 1 } else { others += 1 } }
                    } }
                    if others > mine || n > far + 3 { break }
                    if mine > 0 { far = n }
                }
                r = moved(r, side, out * Float(far)); outer = moved(outer, side, out * Float(far))
            } }
            // Tiles go on under the cabinets, as far as those stand there; a rug that lies before them may do so too. What ends
            // there, or at the walls, on two sides and more is no rug but a floor of its own.
            var ends = 0
            if frame.1 == 0, r.area * step * step > 1 { for side in 0..<4 {
                let flat = side < 2, out: Float = side % 2 == 0 ? -1 : 1, start = flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x)
                var last: Float = 0
                for n in 1...150 {
                    var hidden = 0, other = 0, all = 0, beyond = 0
                    for t in stride(from: (flat ? r.low.x : r.low.y) + 0.5, to: flat ? r.high.x : r.high.y, by: 1) {
                        let line = start + out * (Float(n) - 0.5), p = r.mid + r.along * (flat ? t : line) + across * (flat ? line : t), x = Int(p.x), y = Int(p.y)
                        all += 1
                        guard p.x >= 0, p.y >= 0, x < g.w, y < g.h else { beyond += 1; continue }
                        if g.at[y * g.w + x].w > 0 { other += 1 } else if fixed.at[y * g.w + x] == 1 { hidden += 1 } else if fixed.at[y * g.w + x] == 2 { beyond += 1 }
                    }
                    // The walls are where it ends.
                    if beyond * 20 > all * 17 { if last > 0 || n < 12 { last = max(last, Float(n)); ends += last > 8 ? 0 : 1 }; break }
                    hidden += beyond
                    if other * 8 > all { if n > 4 { break } else { continue } }
                    if hidden * 10 > all * 6 { last = Float(n) } else if Float(n) > last + 10 { break }
                }
                r = moved(r, side, out * last)
                if last > 8 { ends += 1 }
            } }
            if ends >= 2, on == nil, r.along.y == 0 { paved.insert(found.count) }
            found.append((r, [k], frame.1)); foundTones.append(own); outers.append(frame.1 > 0 ? outer : r)
            say("    a \(paved.contains(found.count - 1) ? "floor" : "rug"): \(told(r)), border \(frame.1)")
            for y in 0..<h { for x in 0..<w where r.holds(Float(x * 2) + 1, Float(y * 2) + 1, frame.1) { taken.at[y * w + x] = true } }
            for (j, p) in list.enumerated() where !used.contains(j) { if p.filter({ r.holds(Float(Int($0) % w * 2) + 1, Float(Int($0) / w * 2) + 1, frame.1) }).count * 5 > p.count * 3 { used.insert(j) } }
        }
        for (n, f) in found.enumerated() where !paved.contains(n) { if f.border > 0 { rugs.append(outers[n]) }; rugs.append(f.rug) }
        // Light and shade end softly, one floor and the next do not: pieces with a soft border between them are the same floor.
        var group = Array(list.indices)
        func head(_ i: Int) -> Int { var i = i; while group[i] != i { group[i] = group[group[i]]; i = group[i] }; return i }
        var border: [Int: (n: Float, sharp: Float)] = [:]
        for y in 0..<h { for x in 0..<w { let a = of.at[y * w + x]
            guard a > 0 else { continue }
            for (dx, dy) in [(1, 0), (0, 1)] {
                // The next piece, over a dot or two that belong to none.
                var n = 1; while n < 4, x + dx * n < w, y + dy * n < h, of.at[(y + dy * n) * w + x + dx * n] == 255 { n += 1 }
                guard a < 255, n < 4, x + dx * n < w, y + dy * n < h else { continue }
                let b = of.at[(y + dy * n) * w + x + dx * n]
                guard b > 0, b < 255, b != a else { continue }
                let p = SIMD2(Float(2 * x + dx * (n + 1)) + (dx == 0 ? 1 : 0), Float(2 * y + dy * (n + 1)) + (dy == 0 ? 1 : 0)), d = SIMD2(Float(dx), Float(dy))
                let whole = apart(mean(p, -d, 1, 5), mean(p, d, 1, 5)), near = apart(mean(p, -d, 0.5, 2), mean(p, d, 0.5, 2)), key = Int(min(a, b)) * 256 + Int(max(a, b))
                var e = border[key] ?? (0, 0); e.n += 1; if whole > 0.2, near > whole * 0.55 { e.sharp += 1 }; border[key] = e
            }
        } }
        // The softest border goes first, and what the two had for borders with others is counted together: so a long sharp edge is not got round by way of a small piece in between.
        var broad = list.map { Float($0.count) }, tone = colour
        func alike(_ a: SIMD4<Float>, _ b: SIMD4<Float>, strictly: Bool = false) -> Bool {
            let ca = ex(a), cb = ex(b), low = min(light(ca), light(cb)), high = max(light(ca), light(cb)), h = light(ca) > light(cb) ? haze(cb, over: ca) : haze(ca, over: cb)
            return h.off < 5 + high * 0.06 && (h.s < (strictly ? 50 : 90) && h.k > (strictly ? 0.6 : 0.5) || low < high * 0.5 && h.s < 12)
        }
        while true {
            var best: (Int, Float)?
            for (key, e) in border {
                let a = key / 256 - 1, b = key % 256 - 1
                guard e.n >= 6, !used.contains(a), !used.contains(b) else { continue }
                // Two broad floors of another tint are two floors, unless hardly anything can be seen where they meet.
                let la = light(tone[a]), lb = light(tone[b]), ta = SIMD2(tone[a].x - la, tone[a].z - la), tb = SIMD2(tone[b].x - lb, tone[b].z - lb), tint = simd_length(ta - tb), big = min(broad[a], broad[b]) > 250
                let soft = e.sharp / e.n, most: Float = alike(tone[a], tone[b]) ? 0.74 : big ? max(0.12, 0.4 - tint * 0.8) : 0.4
                if soft < most, best.map({ (soft, key) < ($0.1, $0.0) }) ?? true { best = (key, soft) }
            }
            guard let (key, _) = best else { break }
            let a = key / 256 - 1, b = key % 256 - 1          // a is the larger
            group[b] = a
            tone[a] = (tone[a] * broad[a] + tone[b] * broad[b]) / (broad[a] + broad[b]); broad[a] += broad[b]
            border[key] = nil
            for (k, e) in border { let p = k / 256 - 1, q = k % 256 - 1
                guard p == b || q == b else { continue }
                border[k] = nil
                let o = p == b ? q : p, now = (min(o, a) + 1) * 256 + max(o, a) + 1
                var f = border[now] ?? (0, 0); f.n += e.n; f.sharp += e.sharp; border[now] = f
            }
        }
        // Rugs or things may lie between two parts of a floor, so that no border tells; then it is the same if it looks the same.
        let heads = { list.indices.filter { !used.contains($0) && head($0) == $0 } }, most = heads().max { broad[$0] < broad[$1] }
        if let most { for k in heads() where k != most && alike(tone[most], tone[k], strictly: true) { group[k] = most } }
        func dots(_ p: Int32) -> [Int] { let x = Int(p) % w * 2, y = Int(p) / w * 2; return [(x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1)].filter { $0.0 < g.w && $0.1 < g.h }.map { $0.1 * g.w + $0.0 } }
        // Small and of another colour, but no rug that could be made out: it stays as it is, and is not gone on with.
        for (k, p) in list.enumerated() where !used.contains(k) && head(k) != most && broad[head(k)] < 300 && another(tone[head(k)]) && fromFloor(ex(tone[head(k)])) > 0.8 { for i in p { for j in dots(i) where out.at[j] > 0 { out.at[j] = 255 } } }
        // The smaller lies on the larger.
        rugs.sort { $0.area > $1.area }
        // What each dot is of: the floors as far as they were seen, those with straight edges to their corners; then, where nothing was seen, the nearest; and the rugs on top.
        let on = Grid<UInt8>(g.w, g.h, 0), floors = ([most].compactMap { $0 } + heads().filter { $0 != most }).prefix(200)
        var straight: [(Rug, UInt8)] = []
        for (n, f) in floors.enumerated() {
            let mine = list.indices.filter { !used.contains($0) && head($0) == f }, number = UInt8(rugs.count + 1 + n)
            for k in mine { for i in list[k] { for j in dots(i) where out.at[j] > 0 && out.at[j] < 255 { on.at[j] = number } } }
            guard n > 0, broad[f] > 1000 else { continue }
            let r = round(mine, turned: [1, 0], stray: 25), held = share(r, Set(mine.map { UInt8($0 + 1) }))
            if held > 0.8 { straight.append((Rug(mid: r.mid * 2, along: r.along, low: r.low * 2, high: r.high * 2), number)) }
        }
        // The tiles that were made out by their edges are floors of the same kind.
        for (n, f) in paved.sorted().enumerated() where rugs.count + 1 + floors.count + n < 250 {
            let r = found[f].rug, number = UInt8(rugs.count + 1 + floors.count + n)
            for y in 0..<g.h { for x in 0..<g.w where out.at[y * g.w + x] > 0 && r.holds(Float(x) + 0.5, Float(y) + 0.5) { on.at[y * g.w + x] = number } }
            straight.insert((r, number), at: 0)
        }
        // Under the cabinets, and wherever else nothing was seen, it goes on; to where another floor begins.
        for n in straight.indices { for side in 0..<4 { for _ in 0..<75 {
            let r = straight[n].0, flat = side < 2, out: Float = side % 2 == 0 ? -0.5 : 0.5, line = (flat ? (out < 0 ? r.low.y : r.high.y) : (out < 0 ? r.low.x : r.high.x)) + out
            var other = 0, all = 0, beyond = 0
            for t in stride(from: flat ? r.low.x : r.low.y, to: flat ? r.high.x : r.high.y, by: 1) {
                let p = r.mid + r.along * (flat ? t : line) + SIMD2(-r.along.y, r.along.x) * (flat ? line : t), x = Int(p.x), y = Int(p.y)
                guard p.x >= 0, p.y >= 0, x < g.w, y < g.h else { continue }
                all += 1; if fixed.at[y * g.w + x] == 2 { beyond += 1 }; if on.at[y * g.w + x] > 0, on.at[y * g.w + x] != straight[n].1 { other += 1 }
            }
            guard all > 0, other * 12 < all, beyond * 20 < all * 17 else { break }
            if flat { if out < 0 { straight[n].0.low.y -= 1 } else { straight[n].0.high.y += 1 } } else { if out < 0 { straight[n].0.low.x -= 1 } else { straight[n].0.high.x += 1 } }
        } } }
        // Outside its rectangle such a floor is not taken to go on, and a small patch nowhere.
        let stays = Set(floors.enumerated().filter { n, f in n > 0 && broad[f] < 700 }.map { UInt8(rugs.count + 1 + $0.offset) } + straight.map(\.1)), open = Grid<UInt8>(g.w, g.h, 0)
        for i in 0..<on.count { open.at[i] = stays.contains(on.at[i]) ? 0 : on.at[i] }
        let whole = nearest(open)
        for y in 0..<g.h { for x in 0..<g.w {
            let i = y * g.w + x, p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
            if let r = straight.first(where: { $0.0.holds(p.x, p.y) }), on.at[i] == 0 || on.at[i] == r.1 { whole.at[i] = r.1 } else if on.at[i] > 0, straight.first(where: { $0.1 == on.at[i] })?.0.holds(p.x, p.y, 6) ?? true { whole.at[i] = on.at[i] }
            for (n, r) in rugs.enumerated() where r.holds(p.x, p.y) { whole.at[i] = UInt8(n + 1) }
        } }
        return Ground(pieces: out, rugs: rugs, on: whole, main: UInt8(rugs.count + 1))
    }
    /// The number of the nearest dot that has one.
    static func nearest(_ g: Grid<UInt8>) -> Grid<UInt8> {
        let w = g.w, h = g.h, out = Grid<UInt8>(w, h, 0), far = Grid<Float>(w, h, 1e6)
        for i in 0..<g.count where g.at[i] > 0 { out.at[i] = g.at[i]; far.at[i] = 0 }
        for back in [false, true] { for yy in 0..<h { let y = back ? h - 1 - yy : yy; for xx in 0..<w {
            let x = back ? w - 1 - xx : xx, i = y * w + x, s = back ? -1 : 1
            for (dx, dy, c) in [(-s, 0, Float(1)), (0, -s, 1), (-s, -s, 1.414), (s, -s, 1.414)] { let u = x + dx, v = y + dy; if u >= 0, v >= 0, u < w, v < h, far.at[v * w + u] + c < far.at[i] { far.at[i] = far.at[v * w + u] + c; out.at[i] = out.at[v * w + u] } }
        } } }
        return out
    }
}
extension Surfaces {
    // MARK: 6. What no photo saw

    /// Fills what has no weight from round about, near things first (a pyramid down and up again).
    static func fill(_ g: Grid<SIMD4<Float>>) -> Grid<SIMD4<Float>> {
        let first = Grid<SIMD4<Float>>(g.w, g.h, .zero)
        for i in 0..<g.count { let c = g.at[i], w = min(1, max(0, c.w)); first.at[i] = SIMD4(c.x * w, c.y * w, c.z * w, w) }
        var levels = [first]
        while levels.last!.w > 1 || levels.last!.h > 1 {
            let a = levels.last!, b = Grid<SIMD4<Float>>((a.w + 1) / 2, (a.h + 1) / 2, .zero)
            for y in 0..<a.h { for x in 0..<a.w { b.at[y / 2 * b.w + x / 2] += a.at[y * a.w + x] } }
            for i in 0..<b.count where b.at[i].w > 1 { b.at[i] /= b.at[i].w }
            levels.append(b)
        }
        for n in stride(from: levels.count - 2, through: 0, by: -1) {
            let a = levels[n], b = levels[n + 1]
            each(a.h, atOnce: 32) { y in for x in 0..<a.w {
                let c = a.at[y * a.w + x]
                guard c.w < 1 else { continue }
                let fx = max(0, min(Float(b.w - 1), (Float(x) + 0.5) / 2 - 0.5)), fy = max(0, min(Float(b.h - 1), (Float(y) + 0.5) / 2 - 0.5)), i = Int(fx), j = Int(fy), i1 = min(b.w - 1, i + 1), j1 = min(b.h - 1, j + 1), u = fx - Float(i), v = fy - Float(j)
                let up = (b.at[j * b.w + i] * (1 - u) + b.at[j * b.w + i1] * u) * (1 - v) + (b.at[j1 * b.w + i] * (1 - u) + b.at[j1 * b.w + i1] * u) * v
                a.at[y * a.w + x] = c + up * ((1 - c.w) / max(up.w, 1e-4))
            } }
        }
        return levels[0]
    }

    /// The colour most of a surface has: the middle one of the fullest stretch, then the mean of all that are close to it, a few times over.
    static func main(_ g: Grid<SIMD4<Float>>, where ok: (Int) -> Bool = { _ in true }) -> SIMD4<Float>? {
        var cells: [SIMD4<Float>] = []
        for i in stride(from: 0, to: g.count, by: max(1, g.count / 20000)) where g.at[i].w > 0 && ok(i) { cells.append(ln(g.at[i])) }
        return main(cells)
    }
    static func main(_ cells: [SIMD4<Float>], within: Float = 0.14) -> SIMD4<Float>? {
        guard cells.count > 8 else { return nil }
        var bins = [Float](repeating: 0, count: 140)
        for c in cells { bins[max(0, min(139, Int(light(c) * 20)))] += 1 }
        var best = 0, most: Float = -1
        for i in 2..<138 { let s = bins[i - 2] * 0.5 + bins[i - 1] + bins[i] + bins[i + 1] + bins[i + 2] * 0.5; if s > most { most = s; best = i } }
        let start = (Float(best) + 0.5) / 20
        var near = cells.filter { abs(light($0) - start) < within }
        guard !near.isEmpty else { return nil }
        var mid = SIMD4(near.map(\.x).sorted()[near.count / 2], near.map(\.y).sorted()[near.count / 2], near.map(\.z).sorted()[near.count / 2], 0)
        for _ in 0..<4 {
            near = cells.filter { let d = simd_abs($0 - mid); return max(d.x, d.y, d.z) < within }
            guard !near.isEmpty else { break }
            mid = near.reduce(.zero, +) / Float(near.count); mid.w = 0
        }
        return mid
    }

    /// The colour of the paint among these (logarithms): on a wall it is the brightest broad thing, for a curtain may well be broader.
    static func paint(_ cells: [SIMD4<Float>]) -> SIMD4<Float>? {
        guard let bright = lamp(cells).map(light) else { return main(cells) }
        return main(cells.filter { abs(light($0) - bright) < 0.1 }) ?? main(cells)
    }

    /// Dots that hang together. `kind` gives each its sort, nought for none; the answer numbers the pieces from 1 and says how many dots each has.
    static func pieces(_ w: Int, _ h: Int, _ kind: (Int) -> UInt8) -> (of: Grid<Int32>, sizes: [Int]) {
        let of = Grid<Int32>(w, h, 0); var sizes = [0], todo: [Int] = []
        for i in 0..<(w * h) where of.at[i] == 0 {
            let k = kind(i)
            guard k > 0 else { continue }
            let number = Int32(sizes.count); var n = 0
            of.at[i] = number; todo.append(i)
            while let at = todo.popLast() {
                n += 1
                let x = at % w, y = at / w
                for (j, ok) in [(at - 1, x > 0), (at + 1, x + 1 < w), (at - w, y > 0), (at + w, y + 1 < h)] where ok && of.at[j] == 0 && kind(j) == k { of.at[j] = number; todo.append(j) }
            }
            sizes.append(n)
        }
        return (of, sizes)
    }

    /// Where a solid piece of furniture stands right before a wall.
    static func behind(_ boxes: [Box], _ sheet: Sheet) -> Grid<Bool> {
        let out = Grid<Bool>(sheet.cw, sheet.ch, false)
        for b in boxes where !b.isTable && !b.isSeat {
            var s: [Float] = [], t: [Float] = [], far: [Float] = []
            for x: Float in [-1, 1] { for y: Float in [-1, 1] { for z: Float in [-1, 1] {
                var p: SIMD3<Float> = b.middle - sheet.corner
                p += b.right * (b.half.x * x); p += b.front * (b.half.z * z); p.y += b.half.y * y
                s.append(simd_dot(p, sheet.across)); t.append(simd_dot(p, sheet.down)); far.append(simd_dot(p, sheet.normal))
            } } }
            guard far.min()! < 0.35, far.max()! > 0.05 else { continue }
            func span(_ v: [Float], _ n: Int) -> Range<Int> { let from = max(0, min(n, Int((v.min()! - 0.06) / step))); return from..<max(from, min(n, Int((v.max()! + 0.06) / step) + 1)) }
            for y in span(t, sheet.ch) { for x in span(s, sheet.cw) { out.at[y * sheet.cw + x] = true } }
        }
        return out
    }
    /// How far each dot is from a larger thing of which the photos saw only a part: a door past the end of what was scanned, the inside
    /// of a cupboard through its open door. A picture or a curtain on the wall has paint beside it nearly all round; this one breaks off
    /// nearly all round. A strong edge parts one thing from the next, for such a door stands in its frame and the frame in a wall that lies in the shade.
    /// Where things stand before the wall (`hidden`) it says nothing that the photos end: they stand there in 3D as well.
    static func halfSeen(_ kind: Grid<UInt8>, _ broad: Grid<SIMD4<Float>>, except hung: Grid<UInt8>? = nil, hidden: Grid<Bool>) -> Grid<Float> {
        let w = kind.w, h = kind.h, all = (0..<kind.count).reduce(0) { $0 + (kind.at[$1] % 3 > 0 ? 1 : 0) }, l = Grid<Float>(w, h, 0), edge = Grid<Bool>(w, h, false), end = away(w, h) { kind.at[$0] == 0 }
        for i in 0..<l.count where kind.at[i] % 3 > 0 && broad.at[i].w > 0 { l.at[i] = light(ln(broad.at[i])) }
        for y in 1..<max(1, h - 1) { for x in 1..<max(1, w - 1) where kind.at[y * w + x] == 2 && end.at[y * w + x] > 3 {
            let i = y * w + x
            func step(_ a: Int, _ b: Int) -> Float { kind.at[a] % 3 > 0 && kind.at[b] % 3 > 0 ? abs(l.at[a] - l.at[b]) : 0 }
            if max(step(i - 1, i + 1), step(i - w, i + w)) > 0.07 { edge.at[i] = true }
        } }
        // Small gaps in such an edge are closed: a piece is what hangs together a little away from every edge, and then takes in the dots beside it, until it meets the next.
        let line = away(w, h) { edge.at[$0] }, own = { (i: Int) in kind.at[i] == 2 && (hung?.at[i] ?? 0) == 0 }
        let whole = pieces(w, h) { own($0) ? 1 : 0 }.of, (of, _) = pieces(w, h) { own($0) && line.at[$0] > 3 ? 1 : 0 }
        var next = (0..<of.count).filter { of.at[$0] > 0 }
        while !next.isEmpty {
            var reached: [Int] = []
            for i in next { let x = i % w, y = i / w
                for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < w), (i - w, y > 0), (i + w, y + 1 < h)] where ok && of.at[j] == 0 && own(j) { of.at[j] = of.at[i]; reached.append(j) }
            }
            next = reached
        }
        // Which pieces break off along more than `most` of their outline. What is like the most of a wall is what the wall is like, and stays.
        func broken(_ of: Grid<Int32>, _ most: Int) -> Grid<Bool> {
            let count = Int((0..<of.count).map { of.at[$0] }.max() ?? 0) + 1
            var sizes = [Int](repeating: 0, count: count), cut = sizes, rim = sizes, box = [(Int, Int, Int, Int)](repeating: (w, 0, h, 0), count: count)
            for y in 0..<h { for x in 0..<w where of.at[y * w + x] > 0 {
                let i = y * w + x, n = Int(of.at[i])
                sizes[n] += 1
                box[n] = (min(box[n].0, x), max(box[n].1, x), min(box[n].2, y), max(box[n].3, y))
                for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < w), (i - w, y > 0), (i + w, y + 1 < h)] where ok && of.at[j] != of.at[i] { rim[n] += 1; if kind.at[j] == 0, !hidden.at[j] { cut[n] += 1 } }
            } }
            let gone = sizes.indices.map { $0 > 0 && sizes[$0] > 300 && sizes[$0] * 2 < all && cut[$0] * 100 > rim[$0] * most }
            for n in sizes.indices.dropFirst() where sizes[n] > 300 { say("    a piece of \(sizes[n]) dots of \(all) seen, \(box[n].0 * 2)-\(box[n].1 * 2) x \(box[n].2 * 2)-\(box[n].3 * 2) cm, breaks off along \(cut[n] * 100 / max(1, rim[n])) of 100\(gone[n] ? ": left out" : "")") }
            let out = Grid<Bool>(w, h, false); for i in 0..<out.count { out.at[i] = gone[Int(of.at[i])] }
            return out
        }
        let one = broken(whole, 60), other = broken(of, 40)
        return away(w, h) { one.at[$0] || other.at[$0] }
    }
    /// A curtain, told by its folds: 1 where it was seen, 2 below that, where something stood before it, as far down as any of it was seen.
    static func hanging(_ kind: Grid<UInt8>, _ broad: Grid<SIMD4<Float>>, _ paint: SIMD4<Float>?) -> Grid<UInt8>? {
        let w = kind.w, h = kind.h, folds = Grid<SIMD4<Float>>(w, h, .zero)
        guard w > 20, h > 40 else { return nil }
        func l(_ x: Int, _ y: Int) -> Float { light(ln(broad.at[y * w + x])) }
        // Across it, light and dark change from one hand's breadth to the next; down it, hardly at all.
        each(h, atOnce: 8) { y in for x in 3..<max(3, w - 3) where y >= 4 && y < h - 4 {
            var known = true; for i in [-3, 0, 3] where kind.at[y * w + x + i] % 3 == 0 { known = false }
            guard known, kind.at[(y - 4) * w + x] % 3 > 0, kind.at[(y + 4) * w + x] % 3 > 0 else { continue }
            folds.at[y * w + x] = SIMD4(min(0.15, abs(l(x, y) - (l(x - 3, y) + l(x + 3, y)) / 2)), min(0.15, abs(l(x, y) - (l(x, y - 4) + l(x, y + 4)) / 2)), 0, 1)
        } }
        let soft = blur(folds, 6)
        let (of, sizes) = pieces(w, h) { i in let f = soft.at[i]; return kind.at[i] % 3 > 0 && f.w > 0.2 && f.x > 0.02 * f.w && f.y < f.x * 0.6 ? 1 : 0 }
        let out = Grid<UInt8>(w, h, 0); var any = false
        for n in sizes.indices.dropFirst() where sizes[n] > 1200 {
            var top = h, low = 0, left = w, right = 0
            for y in 0..<h { for x in 0..<w where of.at[y * w + x] == Int32(n) { top = min(top, y); low = max(low, y); left = min(left, x); right = max(right, x) } }
            say("    folds: \(sizes[n]) dots, \(left * 2) to \(right * 2) cm, from \(top * 2) down to \(low * 2) of \(h * 2)")
            // It hangs from near the ceiling to near the floor. What is narrower than 70 cm may be the frame of a door, which has lines from top to bottom as well.
            guard top < h * 2 / 5, low > h * 2 / 3, right - left > 35 else { continue }
            if low > h * 9 / 10 { low = max(low, h - 5) }
            // What is more like the paint beside it than like the curtain is no part of it.
            let own = main(broad) { of.at[$0] == Int32(n) }.map(light) ?? 0, border = paint.map { light($0) - own > 0.08 ? own + (light($0) - own) * 0.6 : 99 } ?? 99
            func cloth(_ i: Int) -> Bool { broad.at[i].w == 0 || light(ln(broad.at[i])) < border }
            for x in left...right {
                var run = 0, last = -1
                for y in 0...low where of.at[y * w + x] == Int32(n) && cloth(y * w + x) { run += 1; last = y; out.at[y * w + x] = 1 }
                guard run > 12, last < low else { continue }
                for y in (last + 1)...low { if kind.at[y * w + x] == 0 { out.at[y * w + x] = 2; any = true } else if cloth(y * w + x) { out.at[y * w + x] = 1 } }
            }
            // A fold in the light looks like the paint. Below it the curtain goes on all the same, as it does to both sides.
            for y in top...low { var before = -99; for x in left...right where out.at[y * w + x] > 0 {
                if x - before > 1, x - before < 12 { for i in (before + 1)..<x where kind.at[y * w + i] == 0 { out.at[y * w + i] = 2; any = true } }
                before = x
            } }
        }
        return any ? out : nil
    }
    /// How far every dot is from the nearest that `ok` holds for, in dots (nearly).
    static func away(_ w: Int, _ h: Int, _ ok: (Int) -> Bool) -> Grid<Float> {
        let g = Grid<Float>(w, h, 1e6), s: Float = 1.4142
        for i in 0..<g.count where ok(i) { g.at[i] = 0 }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x; var v = g.at[i]
            if x > 0 { v = min(v, g.at[i - 1] + 1) }
            if y > 0 { v = min(v, g.at[i - w] + 1); if x > 0 { v = min(v, g.at[i - w - 1] + s) }; if x + 1 < w { v = min(v, g.at[i - w + 1] + s) } }
            g.at[i] = v
        } }
        for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) {
            let i = y * w + x; var v = g.at[i]
            if x + 1 < w { v = min(v, g.at[i + 1] + 1) }
            if y + 1 < h { v = min(v, g.at[i + w] + 1); if x > 0 { v = min(v, g.at[i + w - 1] + s) }; if x + 1 < w { v = min(v, g.at[i + w + 1] + s) } }
            g.at[i] = v
        } }
        return g
    }

    /// A stretch of the surface that is laid somewhere else: so many fine dots to the right and down is where it comes from.
    struct Copy { var dx: Int; var dy: Int; var times: SIMD4<Float> }

    /// Goes on with the boards, tiles and patterns of a surface where no photo saw it. All along the
    /// border of what is missing, a hand's breadth of the picture is looked up elsewhere on the same
    /// surface; where it fits, the picture there is laid over the gap, with its borders where they do not
    /// show, exactly as the photos themselves were put together. `known` is what the photos showed, `want` what is to be filled.
    /// `kind` says what the surface is of at each dot: a rug is only gone on with from the rug. `odd` marks what lies about and is not to be copied.
    /// In the answer 0 is nothing, 1 the picture itself, 2 and up the copies.
    static func goOn(_ canvas: Grid<Dot>, _ sheet: Sheet, _ known: Grid<Bool>, _ want: Grid<Bool>, _ kind: Grid<UInt8>, _ odd: Grid<Bool>, reach: Int) -> (marks: Grid<UInt16>, copies: [Copy]) {
        let w = known.w, h = known.h, r = step / sheet.texel
        // The picture 2 cm to a dot, sharper than the photos' coarse copies.
        let small = Grid<Dot>(w, h, .zero)
        each(h, atOnce: 8) { y in for x in 0..<w where known.at[y * w + x] {
            var s = SIMD4<Float>.zero, n: Float = 0
            for j in Int(Float(y) * r)..<max(Int(Float(y) * r) + 1, min(canvas.h, Int(Float(y + 1) * r))) where j < canvas.h { for i in Int(Float(x) * r)..<max(Int(Float(x) * r) + 1, min(canvas.w, Int(Float(x + 1) * r))) where i < canvas.w {
                let c = canvas.at[j * canvas.w + i]; if c.w > 100 { s += SIMD4<Float>(c) * (255 / Float(c.w)); n += 1 }
            } }
            if n > 0 { s /= n; small.at[y * w + x] = Dot(byte(s.x), byte(s.y), byte(s.z), 255) }
        } }
        // Right where one kind ends and another begins, a dot has something of both.
        let edge = away(w, h) { i in let k = kind.at[i], x = i % w; return x > 0 && kind.at[i - 1] != k || x + 1 < w && kind.at[i + 1] != k || i >= w && kind.at[i - w] != k || i + w < w * h && kind.at[i + w] != k }
        // What may be copied; its last byte is the kind.
        let source = Grid<Dot>(w, h, .zero)
        for i in 0..<source.count where small.at[i].w > 0 && !odd.at[i] && edge.at[i] > 1.2 { source.at[i] = small.at[i]; source.at[i].w = min(254, kind.at[i]) + 1 }
        let far = away(w, h) { small.at[$0].w > 0 }
        let gap = away(w, h) { want.at[$0] && small.at[$0].w == 0 }
        // Places along the border, a hand's length apart.
        var seeds: [(Int, Int)] = []
        let taken = Grid<Bool>(w / 9 + 1, h / 9 + 1, false)
        for y in 2..<max(3, h - 2) { for x in 2..<max(3, w - 2) where source.at[y * w + x].w > 0 && gap.at[y * w + x] < 2.6 && !taken.at[y / 9 * taken.w + x / 9] {
            taken.at[y / 9 * taken.w + x / 9] = true; seeds.append((x, y))
        } }
        guard !seeds.isEmpty else { return (Grid(w, h, 0), []) }
        // Half as fine, for a first look round.
        let hw = w / 2, hh = h / 2, half = Grid<Dot>(max(1, hw), max(1, hh), .zero)
        for y in 0..<hh { for x in 0..<hw {
            let q = (source.at[y * 2 * w + x * 2], source.at[y * 2 * w + x * 2 + 1], source.at[(y * 2 + 1) * w + x * 2], source.at[(y * 2 + 1) * w + x * 2 + 1])
            guard q.0.w > 0, q.1.w == q.0.w, q.2.w == q.0.w, q.3.w == q.0.w else { continue }
            let s = SIMD4<UInt16>(truncatingIfNeeded: q.0) &+ SIMD4<UInt16>(truncatingIfNeeded: q.1) &+ SIMD4<UInt16>(truncatingIfNeeded: q.2) &+ SIMD4<UInt16>(truncatingIfNeeded: q.3)
            half.at[y * hw + x] = Dot(truncatingIfNeeded: s &>> 2); half.at[y * hw + x].w = q.0.w
        } }
        struct Found { var x: Int; var y: Int; var off: Float; var seed: Int }
        /// How well the picture round one place fits another, and how much of what is missing here is there.
        func search(_ g: Grid<Dot>, _ sx: Int, _ sy: Int, _ own: UInt8, _ R: Int, _ places: [(Int, Int)], keep: Int, near: Int, missing: (Int, Int) -> Bool) -> [Found] {
            let w = g.w, h = g.h
            var patch: [(Int, SIMD4<Float>)] = [], hole: [(Int, Int)] = []
            for y in max(0, sy - R)...min(h - 1, sy + R) { for x in max(0, sx - R)...min(w - 1, sx + R) where R < 7 || (x + y) & 1 == 0 { let c = g.at[y * w + x]; if c.w == own { patch.append(((y - sy) * w + x - sx, SIMD4<Float>(c))) } } }
            for y in stride(from: sy - R * 2, through: sy + R * 2, by: R / 2) { for x in stride(from: sx - R * 2, through: sx + R * 2, by: R / 2) where x >= 0 && y >= 0 && x < w && y < h && missing(x, y) { hole.append((x - sx, y - sy)) } }
            guard patch.count > 12, !hole.isEmpty else { return [] }
            // In an order that finds out early.
            var order: [(Int, SIMD4<Float>)] = []; order.reserveCapacity(patch.count); for k in 0..<7 { for i in stride(from: k, to: patch.count, by: 7) { order.append(patch[i]) } }
            var best: [Found] = [], limit: Float = 70
            for (dx, dy) in places {
                let x = sx + dx, y = sy + dy
                guard y >= R, y < h - R, x >= R, x < w - R else { continue }
                let at = g.at + y * w + x
                var sum: Float = 0, n: Float = 0, k = 0
                for (o, c) in order {
                    let q = at[o]; k += 1
                    if q.w != own { sum += 26 } else { let d = simd_abs(SIMD4<Float>(q) - c); sum += min(80, d.x + d.y + d.z) }
                    n += 1
                    if k == 12, sum > limit * 1.7 * n { break }
                }
                guard k == order.count else { continue }
                var there: Float = 0; for (i, j) in hole { let u = x + i, v = y + j; if u >= 0, v >= 0, u < w, v < h, g.at[v * w + u].w == own { there += 1 } }
                let cover = there / Float(hole.count), off = sum / n + 24 * (1 - cover)
                guard cover > 0.2, off < limit else { continue }
                if let i = best.firstIndex(where: { abs($0.x - dx) < near && abs($0.y - dy) < near }) { if off < best[i].off { best[i] = Found(x: dx, y: dy, off: off, seed: 0) } } else { best.append(Found(x: dx, y: dy, off: off, seed: 0)) }
                if best.count > keep { best.sort { $0.off < $1.off }; best.removeLast(); limit = min(70, best.last!.off) }
            }
            return best.sorted { $0.off < $1.off }
        }
        var places: [(Int, Int)] = []
        for dy in -40...40 { for dx in -40...40 where abs(dx) + abs(dy) > 3 { places.append((dx, dy)) } }
        let found = gather(seeds.count) { n -> [Found] in
            let (sx, sy) = seeds[n], own = source.at[sy * w + sx].w
            let rough = search(half, sx / 2, sy / 2, own, 5, places, keep: 5, near: 3) { x, y in let i = min(h - 1, y * 2) * w + min(w - 1, x * 2); return want.at[i] && small.at[i].w == 0 && kind.at[i] + 1 == own }
            let close = rough.flatMap { f in (0..<9).map { (f.x * 2 + $0 % 3 - 1, f.y * 2 + $0 / 3 - 1) } }
            return search(source, sx, sy, own, 9, close, keep: 3, near: 3) { x, y in let i = y * w + x; return want.at[i] && small.at[i].w == 0 && kind.at[i] + 1 == own }.map { Found(x: $0.x, y: $0.y, off: $0.off, seed: n) }
        }.flatMap { $0 }
        // To the fine dot, and in the light of where it goes.
        let made = found, R = 9, copies = gather(made.count) { n -> Copy in
            let f = made[n], (sx, sy) = seeds[f.seed], bx = Int((Float(f.x) * r).rounded()), by = Int((Float(f.y) * r).rounded()), reach = Int(Float(R) * r), mx = Int((Float(sx) + 0.5) * r), my = Int((Float(sy) + 0.5) * r), most = Int((r * 0.75).rounded(.up))
            var spots: [(Int, Int)] = []
            for y in stride(from: my - reach, to: my + reach, by: 4) { for x in stride(from: mx - reach, to: mx + reach, by: 3) where x >= 0 && y >= 0 && x < canvas.w && y < canvas.h && canvas.at[y * canvas.w + x].w > 200 { spots.append((x, y)) } }
            var best = (Float.infinity, 0, 0, SIMD4<Float>(1, 1, 1, 0))
            for ey in -most...most { for ex in -most...most {
                var sum: Float = 0, n: Float = 0, a = SIMD4<Float>.zero, b = SIMD4<Float>.zero
                for (x, y) in spots {
                    let u = x + bx + ex, v = y + by + ey
                    guard u >= 0, v >= 0, u < canvas.w, v < canvas.h else { continue }
                    let q = canvas.at[v * canvas.w + u]; guard q.w > 200 else { continue }
                    let p = SIMD4<Float>(canvas.at[y * canvas.w + x]), s = SIMD4<Float>(q), d = simd_abs(p - s), e = d.x + d.y + d.z
                    sum += min(90, e); n += 1; if e < 75 { a += p; b += s }
                }
                if n > 30, sum / n < best.0 { let t = simd_clamp((a + 2000) / (b + 2000), SIMD4(repeating: 0.93), SIMD4(repeating: 1.07)); best = (sum / n, ex, ey, SIMD4(t.x, t.y, t.z, 0)) }
            } }
            return Copy(dx: bx + best.1, dy: by + best.2, times: best.3)
        }
        // Each copy is one more "photo"; the picture itself is the best of them.
        var tiles = [Tile(x0: 0, y0: 0, g: small)]
        tiles += gather(made.count) { n -> Tile in
            let f = made[n], (sx, sy) = seeds[f.seed], own = source.at[sy * w + sx].w, times = copies[n].times
            let xs = max(0, sx - reach, -f.x)..<max(0, sx - reach, -f.x, min(w, sx + reach + 1, w - f.x)), ys = max(0, sy - reach, -f.y)..<max(0, sy - reach, -f.y, min(h, sy + reach + 1, h - f.y))
            func fits(_ x: Int, _ y: Int) -> Bool { let i = y * w + x; return kind.at[i] + 1 == own && (want.at[i] || gap.at[i] < 7) && far.at[i] < Float(reach) && source.at[(y + f.y) * w + x + f.x].w == own }
            var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
            for y in ys { for x in xs where fits(x, y) { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = y } }
            guard x1 >= x0 else { return Tile(x0: 0, y0: 0, g: Grid(1, 1, .zero)) }
            let t = Grid<Dot>(x1 - x0 + 1, y1 - y0 + 1, .zero)
            for y in y0...y1 { for x in x0...x1 where fits(x, y) {
                let c = SIMD4<Float>(source.at[(y + f.y) * w + x + f.x]) * times, d = hypot(Float(x - sx), Float(y - sy)) / Float(reach)
                t.at[(y - y0) * t.w + x - x0] = Dot(byte(c.x), byte(c.y), byte(c.z), max(1, byte(255 * exp(-0.03 - 0.004 * f.off - 0.25 * d * d))))
            } }
            return Tile(x0: x0, y0: y0, g: t)
        }
        return (choose(w, h, tiles, calmly: 1.2), copies)
    }

    /// What is added to the light of each copy (as logarithms) so that no border shows: where two meet, both are as bright; away from
    /// there the difference fades out within a hand's breadth or two. The picture itself stays as the photos showed it.
    static func evened(_ dots: Grid<Dot>, _ sheet: Sheet, _ marks: Grid<UInt16>, _ copies: [Copy], reach: Float = 7) -> Grid<SIMD4<Float>> {
        let w = marks.w, h = marks.h, r = sheet.texel / step, out = Grid<SIMD4<Float>>(w, h, .zero), coarse = Grid<SIMD4<Float>>(w, h, .zero)
        guard w > 1, h > 1, !copies.isEmpty else { return out }
        each(h, atOnce: 8) { y in for x in 0..<w {
            var sum = SIMD4<Float>.zero, n: Float = 0
            for v in Int(Float(y) / r)..<max(Int(Float(y) / r) + 1, min(dots.h, Int(Float(y + 1) / r))) where v < dots.h { for u in Int(Float(x) / r)..<max(Int(Float(x) / r) + 1, min(dots.w, Int(Float(x + 1) / r))) where u < dots.w {
                let c = dots.at[v * dots.w + u]; if c.w > 100 { sum += SIMD4<Float>(c) * (255 / Float(c.w)); n += 1 }
            } }
            if n > 0 { var l = ln(sum / n); l.w = 1; coarse.at[y * w + x] = l }
        } }
        // Not the pattern but the light on it.
        let calm = blur(coarse, 1)
        func colour(_ m: UInt16, _ x: Int, _ y: Int) -> SIMD4<Float>? {
            let c = m == 1 ? Copy(dx: 0, dy: 0, times: SIMD4(1, 1, 1, 0)) : copies[Int(m) - 2], u = Float(x) + Float(c.dx) * r, v = Float(y) + Float(c.dy) * r
            guard u > -0.5, v > -0.5, u < Float(w) - 0.5, v < Float(h) - 0.5 else { return nil }
            let s = soft(calm, u, v); guard s.w > 0.4 else { return nil }
            return s / s.w + SIMD4(log(c.times.x), log(c.times.y), log(c.times.z), 0)
        }
        // How much brighter the neighbour to the right, and the one below, is at the border to it.
        let right = Grid<SIMD4<Float>>(w, h, .zero), below = Grid<SIMD4<Float>>(w, h, .zero)
        each(h, atOnce: 8) { y in for x in 0..<w where marks.at[y * w + x] > 0 {
            let i = y * w + x, m = marks.at[i]
            func step(_ j: Int, _ x2: Int, _ y2: Int) -> SIMD4<Float> {
                let o = marks.at[j]; guard o > 0, o != m else { return .zero }
                var d = SIMD4<Float>.zero, n: Float = 0
                for (a, b) in [(x, y), (x2, y2)] { if let own = colour(m, a, b), let other = colour(o, a, b) { d += other - own; n += 1 } }
                // Where they only touch, the last dot of the one beside the first of the other.
                if n == 0, let own = colour(m, x, y), let other = colour(o, x2, y2) { d = other - own; n = 1 }
                guard n > 0 else { return .zero }
                d = simd_clamp(d / n, SIMD4(repeating: -0.5), SIMD4(repeating: 0.5)); d.w = 0
                return d
            }
            if x + 1 < w { right.at[i] = step(i + 1, x + 1, y) }
            if y + 1 < h { below.at[i] = step(i + w, x, y + 1) }
        } }
        let ease = 1 / (reach * reach)
        for turn in 0..<90 { each(h, atOnce: 8) { y in for x in stride(from: (y + turn) & 1, to: w, by: 2) where marks.at[y * w + x] > 1 {
            let i = y * w + x; var sum = SIMD4<Float>.zero, n = ease
            if x > 0, marks.at[i - 1] > 0 { sum += out.at[i - 1] - right.at[i - 1]; n += 1 }
            if x + 1 < w, marks.at[i + 1] > 0 { sum += out.at[i + 1] + right.at[i]; n += 1 }
            if y > 0, marks.at[i - w] > 0 { sum += out.at[i - w] - below.at[i - w]; n += 1 }
            if y + 1 < h, marks.at[i + w] > 0 { sum += out.at[i + w] + below.at[i]; n += 1 }
            out.at[i] += (sum / n - out.at[i]) * 1.5
        } } }
        return out
    }
}
extension Surfaces {
    // MARK: 5. The fine picture

    /// Lays one photo's share onto the fine picture `g`, where this surface begins at `ox`, `oy`. `times` and `plus` turn its colours into those of the surface, `share` says how much of each coarse dot is its own.
    static func lay(_ look: Look, _ eye: Eye, _ sheet: Sheet, _ mask: Grid<UInt8>, _ photo: [Bitmap], _ share: Grid<Float>, _ times: Grid<SIMD4<Float>>, _ plus: Grid<SIMD4<Float>>, _ cx: Int, _ cy: Int, on g: Grid<Dot>, _ ox: Int, _ oy: Int) {
        let r = sheet.texel / step, k = Walk(eye, sheet, Fit(a: sheet.base)), full = Float(photo[0].h) / 1440
        let x0 = max(0, -ox, Int(Float(cx) / r)), x1 = min(sheet.w, g.w - ox, Int((Float(cx + share.w) / r).rounded(.up))), y0 = max(0, -oy, Int(Float(cy) / r)), y1 = min(sheet.h, g.h - oy, Int((Float(cy + share.h) / r).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        let dc = k.ds * sheet.texel, sw = share.w, sh = share.h
        for y in y0..<y1 {
            let gy = max(0, min(Float(sh) - 1.001, (Float(y) + 0.5) * r - 0.5 - Float(cy))), j = Int(gy), b = gy - Float(j), out = g.at + (y + oy) * g.w + ox
            var c = k.start + k.dt * ((Float(y) + 0.5) * sheet.texel) + k.ds * ((Float(x0) + 0.5) * sheet.texel)
            for x in x0..<x1 {
                defer { c += dc }
                let gx = max(0, min(Float(sw) - 1.001, (Float(x) + 0.5) * r - 0.5 - Float(cx))), i = Int(gx), a = gx - Float(i), at = j * sw + i
                let w00 = (1 - a) * (1 - b), w10 = a * (1 - b), w01 = (1 - a) * b, w11 = a * b, s = share.at + at
                var part = s[0] * w00 + s[1] * w10 + s[sw] * w01 + s[sw + 1] * w11
                guard part > 0.004, c.z > 0.1 else { continue }
                let q = k.sensor(c), p = k.picture(q)
                guard p.x > 0.002, p.y > 0.002, p.x < 0.998, p.y < 0.998 else { continue }
                part *= smooth((k.shown(q, mask, look.mark) - 0.3) / 0.4)
                guard part > 0.004 else { continue }
                // A photo with more dots than the surface has is read from a smaller copy of it, or it would glitter.
                let per = k.sharp / simd_length(c) * sheet.texel * full, level = min(photo.count - 1, per > 3 ? 2 : per > 1.5 ? 1 : 0), bmp = photo[level]
                let v = bmp.sample(p.x * Float(bmp.w) - 0.5, p.y * Float(bmp.h) - 0.5), t = times.at + at, o = plus.at + at
                let m = t[0] * w00 + t[1] * w10 + t[sw] * w01 + t[sw + 1] * w11, d = o[0] * w00 + o[1] * w10 + o[sw] * w01 + o[sw + 1] * w11
                // No more than there is still room for: at the edge of a door its wall may have been first.
                let have = out[x]; part = min(part, 1 - Float(have.w) / 255)
                let f = simd_clamp(v * m + d, SIMD4(repeating: 0), SIMD4(repeating: 255)) * part
                out[x] = Dot(UInt8(min(255, Float(have.x) + f.x + 0.5)), UInt8(min(255, Float(have.y) + f.y + 0.5)), UInt8(min(255, Float(have.z) + f.z + 0.5)), UInt8(min(255, Float(have.w) + part * 255 + 0.5)))
            }
        }
    }

    static func write(_ d: Grid<Dot>, to url: URL, quality: Double = 0.82) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: d.at, width: d.w, height: d.h, bitsPerComponent: 8, bytesPerRow: d.w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let image = context.makeImage(),
              let target = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target)
    }

    /// How sharp a photo is: about 0.25 when it was shaken, 0.4 and more when it was held still.
    static func crisp(_ b: Bitmap) -> Float {
        let s = b.half()
        func rough(_ b: Bitmap) -> (Float, Float) {
            var x2: Float = 0, y2: Float = 0
            for y in stride(from: 0, to: b.h - 1, by: 2) { let r = b.dots + y * b.w; for x in stride(from: 0, to: b.w - 1, by: 2) {
                let c = light(SIMD4<Float>(r[x])), dx = light(SIMD4<Float>(r[x + 1])) - c, dy = light(SIMD4<Float>(r[x + b.w])) - c
                x2 += dx * dx; y2 += dy * dy
            } }
            let n = Float((b.h / 2) * (b.w / 2)); return (x2 / n, y2 / n)
        }
        let a = rough(b), c = rough(s)
        return min(a.0 / max(0.01, c.0), a.1 / max(0.01, c.1))
    }

    // MARK: What is written

    struct Answer: Encodable {
        struct Sheet: Encodable { var id: String?; var side: String?; var file: String?; var at: [Double]?; var size: [Double]; var pixels: [Int]?; var seen: Double; var color: String? }
        struct Opening: Encodable { var id: String; var side: String?; var seen: Double; var covered: Bool?; var color: String? }
        struct Face: Encodable { var at: [Int]; var size: [Int]; var seen: Double }
        struct Thing: Encodable { var id: String; var color: String?; var top: String?; var faces: [String: Face]? }
        struct Fronts: Encodable { var file: String; var pixels: [Int] }
        struct Usual: Encodable { var floor: String?; var wall: String?; var door: String? }
        var format = "roomprint-surfaces", version = Surfaces.version, of = ""
        var made = ISO8601DateFormatter().string(from: Date()), seconds = 0.0, photos = 0
        var usual = Usual(), floor: Sheet?, walls: [Sheet] = [], openings: [Opening] = [], things: [Thing] = [], fronts: Fronts?
    }
    static func css(_ c: SIMD4<Float>) -> String { let d = Dot(byte(c.x), byte(c.y), byte(c.z), 0); return String(format: "#%02x%02x%02x", d.x, d.y, d.z) }

    /// A colour (logarithms) that is nearly white, without most of the tint that the light gave it. Blue it never was.
    static func whiter(_ c: SIMD4<Float>) -> SIMD4<Float> {
        let l = light(c), t = c - SIMD4(repeating: l), most = max(abs(t.x), abs(t.y), abs(t.z)), much = smooth((l - 5.05) / 0.2) * smooth((0.2 - most) / 0.08)
        var o = c - t * (much * (t.z > t.x ? 0.85 : 0.4)); o.w = c.w
        return o
    }

    /// The memory in use, in MB, and the most there was.
    static func memory() -> (now: Int, most: Int) {
        var info = task_vm_info_data_t(), size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
        return (Int(info.phys_footprint / 1_000_000), Int(info.ledger_phys_footprint_peak / 1_000_000))
    }

    // MARK: Whether there is anything to do

    static func read(_ folder: URL) -> RoomFile? { (try? Data(contentsOf: folder.appendingPathComponent("room.json"))).flatMap { try? JSONDecoder().decode(RoomFile.self, from: $0) } }

    /// What the pictures depend on, in one short word: the plan, and where the photos were taken. A new
    /// name or a size by tape leaves it as it is; a wall that moved by a millimetre does not.
    static func stamp(_ room: RoomFile) -> String {
        var word: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ v: UInt64) { for shift in stride(from: UInt64(0), to: 64, by: 8) { word = (word ^ (v >> shift & 255)) &* 0x100_0000_01b3 } }
        func add(_ text: String?) { for b in (text ?? "-").utf8 { mix(UInt64(b)) } }
        func add(_ numbers: [Double], fine: Double = 1000) { mix(UInt64(numbers.count)); for v in numbers { mix(UInt64(bitPattern: Int64(max(-1e15, min(1e15, v.isFinite ? (v * fine).rounded() : 1e15))))) } }
        for p in room.floor.outline { add(p) }
        for w in room.walls { add(w.id); add([w.width, w.height, w.yaw] + w.center) }
        for o in room.openings { add(o.id); add(o.kind); add(o.wall); add([o.width, o.height] + o.center) }
        for o in room.objects { add(o.id); add(o.kind); add(o.size + o.center + [o.yaw]) }
        for p in room.photos { add(p.file); add(p.cameraToRoom); add(p.intrinsics, fine: 10); add(p.depth?.offset ?? [], fine: 100); mix(p.unplaced == true ? 1 : 0) }
        return String(word, radix: 16)
    }

    private struct Made: Decodable {
        struct Sheet: Decodable { var file: String? }
        var version: Int, of: String?, floor: Sheet?, walls: [Sheet]?, fronts: Sheet?
        var files: [String] { ([floor, fronts] + (walls ?? [])).compactMap { $0?.file } }
    }

    /// Whether the pictures of a scan have to be made: there are none, or not all of them, or they are of another version of
    /// this file or of the plan. Reads the room, so it is not for the main thread.
    static func wanted(_ folder: URL) -> Bool {
        guard let room = read(folder), room.photos.contains(where: { $0.depth?.file != nil }) else { return false }
        let now = stamp(room)
        if let made = (try? Data(contentsOf: folder.appendingPathComponent("surfaces.json"))).flatMap({ try? JSONDecoder().decode(Made.self, from: $0) }), made.version == version, made.of == now,
           made.files.allSatisfy({ Whole.picture(folder.appendingPathComponent($0)) }) { return false }
        return true
    }
    /// Set by the Mac's tool to hear what is going on.
    nonisolated(unsafe) static var talk = false
    static func say(_ s: @autoclosure () -> String) { if talk { print(s()) } }

    /// Makes the pictures of a scan and writes them into its folder. Takes seconds, so it belongs on a
    /// thread of its own; `progress` is told now and then how far it is, and when it answers false the work stops.
    /// The room is the folder's room.json, unless its text is handed over as `room`.
    @discardableResult
    static func build(folder: URL, room: Data? = nil, into place: URL? = nil, hands: Int = 3, progress: @escaping (Double) -> Bool = { _ in true }) throws -> Answer {
        guard let room = room.map({ try? JSONDecoder().decode(RoomFile.self, from: $0) }) ?? read(folder) else { throw Problem.unreadable }
        let place = place ?? folder, of = stamp(room)
        do { return try Maker(folder, room, of, hands: hands, progress).run(into: place) } catch Problem.nothingSeen {
            // That is an answer too: without a new plan or new photos there is no need to ask again.
            var none = Answer(); none.of = of
            try? FileManager.default.removeItem(at: place.appendingPathComponent("surfaces"))
            try? JSONEncoder().encode(none).write(to: place.appendingPathComponent("surfaces.json"), options: .atomic)
            throw Problem.nothingSeen
        }
    }
}

/// One run over a scan. What a step finds out is kept for the ones after it.
private final class Maker: @unchecked Sendable {
    typealias S = Surfaces
    typealias Dot = Surfaces.Dot
    typealias Grid = Surfaces.Grid
    typealias Colour = SIMD4<Float>

    let folder: URL, stamp: String, hands: Int, progress: (Double) -> Bool
    let room: S.RoomFile, boxes: [S.Box], sheets: [S.Sheet], photos: Int, times: [Double]
    var eyes: [S.Eye]
    struct Seen { var mask: Grid<UInt8>; var looks: [S.Look]; var covered: [Int: (Int, Int)]; var crisp: Float; var specks: [S.Speck] }
    var saw: [Seen?] = []          // for each of `eyes`
    var of: [[S.Look]] = []          // the looks at each surface
    var gain: [SIMD3<Float>] = [], lampOf: [Colour] = []          // for each photo, then once more for its floor
    var agree: [Grid<Colour>?] = [], even: [Grid<Colour>?] = [], faceEven: [Colour] = [], marks: [Grid<UInt16>?] = []
    var parent: [Int: (wall: Int, s: Float, t: Float)] = [:]
    var clock = Date(), told = 0.0
    let lock = NSLock()

    init(_ folder: URL, _ room: S.RoomFile, _ of: String, hands: Int, _ progress: @escaping (Double) -> Bool) {
        let room = S.sound(room)
        self.folder = folder; stamp = of; self.hands = max(1, min(hands, S.threads ?? hands)); self.progress = progress; self.room = room
        eyes = room.photos.enumerated().compactMap { S.Eye($0.offset, $0.element) }
        photos = room.photos.count
        times = room.photos.enumerated().map { $0.element.time ?? Double($0.offset) }
        boxes = room.objects.compactMap(S.Box.init)
        sheets = S.sheets(room, boxes)
        for (k, s) in sheets.enumerated() { for o in s.openings { parent[o.sheet] = (k, o.s, o.t) } }
    }

    func lap(_ what: @autoclosure () -> String) { if S.talk { let m = S.memory(); S.say(String(format: "%6.2f s  %4d MB now, %4d at most  %@", Date().timeIntervalSince(clock), m.now, m.most, what())); clock = Date() } }
    func reach(_ part: Double) throws { if !progress(part) { throw S.Problem.stopped } }

    func run(into place: URL) throws -> S.Answer {
        let started = Date()
        guard !eyes.isEmpty, !sheets.isEmpty else { throw S.Problem.nothingSeen }
        try reach(0.01)
        try look()
        try reach(0.3)
        settle()
        try reach(0.38)
        light()
        malloc_zone_pressure_relief(nil, 0)
        choose()
        try reach(0.42)
        var answer = try make(place)
        answer.seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
        answer.photos = saw.filter { $0 != nil }.count
        answer.of = stamp
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(answer), (try? data.write(to: place.appendingPathComponent("surfaces.json"), options: .atomic)) != nil else { throw S.Problem.unwritable }
        try reach(1)
        return answer
    }

    // MARK: 1 and 2. Where the surfaces are in the photos

    func look() throws {
        let first = eyes, sheets = sheets
        let fits = S.gather(first.count) { n -> [S.Fit?] in
            guard let depth = S.Depth(first[n], self.folder) else { return [] }
            let points = S.measured(first[n], depth)
            return sheets.map { S.fit(points, first[n], $0, sheets) }
        }
        for (k, sheet) in sheets.enumerated() {
            let found = fits.compactMap { $0.isEmpty ? nil : $0[k] }.map { ($0.off($0.s, $0.t), $0.n) }.sorted { $0.0 < $1.0 }
            guard let last = found.last else { continue }
            var half = found.reduce(0) { $0 + $1.1 } / 2
            sheet.base = last.0
            for f in found { half -= f.1; if half <= 0 { sheet.base = f.0; break } }
        }
        lap("\(sheets.count) surfaces held against the depth of \(eyes.count) photos")
        try reach(0.08)
        saw = seen(first, fits, fingers: true)
        // Something dark red in photo after photo is no finger but the room.
        if fingers > max(3, first.count / 12) { fingers = 0; saw = seen(first, fits, fingers: false) }
        guard saw.contains(where: { $0?.looks.isEmpty == false }) else { throw S.Problem.nothingSeen }
        // A window with a curtain in front of it is not looked through: it is part of the wall.
        for (k, sheet) in sheets.enumerated() where sheet.openingKind == "window" {
            let all = saw.compactMap { $0?.covered[k] }.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
            if all.1 > 0, Float(all.0) > Float(all.1) * 0.5 { sheet.openingKind = "covered" }
        }
        lap("\(saw.reduce(0) { $0 + ($1?.looks.count ?? 0) }) looks, \(saw.reduce(0) { $0 + ($1?.looks.reduce(0) { $0 + $1.patch!.count } ?? 0) } * 4 / 1_000_000) MB")
    }

    var fingers = 0
    func seen(_ first: [S.Eye], _ fits: [[S.Fit?]], fingers: Bool) -> [Seen?] {
        S.gather(first.count) { n -> Seen? in
            autoreleasepool {
                guard !fits[n].isEmpty, let depth = S.Depth(first[n], self.folder) else { return nil }
                let l = S.looks(first[n], depth, sheets, fits[n], self.boxes)
                guard let photo = S.Bitmap.read(self.folder.appendingPathComponent(first[n].file), every: 4) else { return nil }
                if fingers, let hidden = S.finger(photo) {
                    self.lock.lock(); self.fingers += 1; self.lock.unlock()
                    var much = 0; for i in 0..<hidden.count where hidden.at[i] { much += 1 }
                    S.say("    a finger in \(first[n].file), over \(much * 100 / hidden.count)% of it")
                    if much * 4 > hidden.count { return nil }
                    for v in 0..<l.mask.h { for u in 0..<l.mask.w { let q = first[n].saved(Float(u), Float(v)); if hidden.at[max(0, min(hidden.h - 1, Int(q.y * Float(hidden.h)))) * hidden.w + max(0, min(hidden.w - 1, Int(q.x * Float(hidden.w))))] { l.mask.at[v * l.mask.w + u] = 0 } } }
                }
                for look in l.looks { S.coarse(look, first[n], sheets[look.sheet], l.mask, photo) }
                return Seen(mask: l.mask, looks: l.looks.filter { $0.patch != nil }, covered: l.covered, crisp: S.crisp(photo), specks: S.specks(first[n], depth, l.mask, l.looks, sheets, self.boxes, photo))
            }
        }
    }

    // MARK: 3. Light and place

    func settle() {
        let looks = saw.flatMap { $0?.looks ?? [] }
        gain = S.gains(looks, sheets, photos, floor: false) + S.gains(looks, sheets, photos, floor: true)
        lap("how bright each photo is")
        S.settle(&eyes, looks, sheets, gain, times: times)
        for l in looks { if let p = l.patch, let barred = sheets[l.sheet].barred { for y in 0..<p.h { for x in 0..<p.w where barred.at[(y + l.y0) * barred.w + x + l.x0] { p.at[y * p.w + x].w = 0 } } } }
        lap("cameras set right")
    }

    // MARK: 4. The broad colours, and the light taken out of them

    func light() {
        of = [[S.Look]](repeating: [], count: sheets.count)
        for l in saw.flatMap({ $0?.looks ?? [] }) where l.patch != nil { of[l.sheet].append(l) }
        agree = (0..<sheets.count).map { k in of[k].isEmpty ? nil : S.agreed(sheets[k], of[k], gain) }
        // How the light was in each photo, told from the walls and doors in it; a photo without any takes it from the ones before and after.
        var lamps = [Colour?](repeating: nil, count: photos)
        for (e, eye) in eyes.enumerated() {
            var cells: [Colour] = []
            for l in saw[e]?.looks ?? [] { if let p = l.patch, sheets[l.sheet].kind == .wall || sheets[l.sheet].kind == .face || sheets[l.sheet].openingKind == "door" {
                for y in stride(from: 0, to: p.h, by: 3) { for x in stride(from: 0, to: p.w, by: 3) where p.at[y * p.w + x].w > 0 { cells.append(S.ln(Colour(p.at[y * p.w + x]))) } }
            } }
            lamps[eye.index] = S.lamp(cells)
        }
        // A photo with nothing but a green wall in it says nothing about the light either.
        if let usual = S.usualLight(eyes.indices.compactMap { e in lamps[eyes[e].index].map { $0 + Colour(gain[eyes[e].index], 0) } }) {
            for eye in eyes { if let lamp = lamps[eye.index], S.isLight(lamp + Colour(gain[eye.index], 0) - usual) < 0.5 { lamps[eye.index] = nil } }
        }
        let lit = eyes.map(\.index).filter { lamps[$0] != nil }
        lampOf = (0..<2 * photos).map { i in
            let n = i % photos, from = lamps[n] == nil ? lit.min { abs($0 - n) < abs($1 - n) } : n
            return from.flatMap { m in lamps[m].map { $0 + Colour(gain[i - n + m], 0) } } ?? Colour(repeating: S.white)
        }
        even = .init(repeating: nil, count: sheets.count); faceEven = .init(repeating: .zero, count: sheets.count)
        for (k, sheet) in sheets.enumerated() {
            switch sheet.kind {
            case .floor:
                guard let g = agree[k] else { continue }
                let broad = S.blur(told(k), 12)
                even[k] = S.evened(g, keep: S.keepOnFloor.light) { x, y in let t = broad.at[min(g.h - 1, y * 2) * g.w + min(g.w - 1, x * 2)]; return t.w > 0.002 ? S.answer(t / t.w, S.keepOnFloor) : nil }
            case .wall:
                let whole = Grid<Colour>(sheet.cw, sheet.ch, .zero)
                if let g = agree[k] { for i in 0..<g.count { whole.at[i] = g.at[i] } }
                for o in sheet.openings where sheets[o.sheet].openingKind != "window" { if let g = agree[o.sheet] { put(g, on: whole, o) { $0.w > 0 } } }
                let lamps = S.lamps(whole, told(k))
                even[k] = S.evened(whole) { x, y in S.answer(S.soft(lamps, (Float(x) + 0.5) / 8 - 0.5, (Float(y) + 0.5) / 8 - 0.5)) }
            case .face:
                // A side of a cabinet stands in the light that the photos of it tell; and white is not made brighter than white.
                guard let g = agree[k] else { continue }
                var sum = Colour.zero
                for l in of[k] { let lamp = lampOf[l.eye]; sum += Colour(lamp.x, lamp.y, lamp.z, 1) * Float(l.seen) }
                guard sum.w > 0 else { continue }
                var a = S.answer(sum / sum.w)
                let by = (0..<g.count).filter { g.at[$0].w > 0 }.map { S.light(S.ln(g.at[$0])) }.sorted()
                if by.count > 20 { a -= Colour(repeating: max(0, by[by.count * 93 / 100] + S.light(a) - S.white)) }
                // White lacquer is white, though the light in a kitchen may be blue or yellow.
                if let main = S.main((0..<g.count).filter { g.at[$0].w > 0 }.map { S.ln(g.at[$0]) + a }) { a += S.whiter(main) - main }
                a.w = 0; faceEven[k] = a
            case .opening: break
            }
        }
        // In a corner without a lamp the paint looks darker than it is. The walls of a home mostly have the same paint: one that has the usual tint is brought nearer to it.
        func paint(_ k: Int) -> [Colour] {
            guard let g = agree[k], sheets[k].kind == .wall else { return [] }
            // What was too bright for every photo has no colour to go by; it counts only where there is nothing else.
            var sure: [Colour] = [], burnt: [Colour] = []
            for y in stride(from: 1, to: g.h, by: 3) { for x in stride(from: 1, to: g.w, by: 3) where g.at[y * g.w + x].w > 0 {
                let c = S.ln(g.at[y * g.w + x]) + evenAt(k, Float(x), Float(y))
                if g.at[y * g.w + x].w > 0.75 { sure.append(c) } else { burnt.append(c) }
            } }
            return sure.count < 60 ? sure + burnt : sure
        }
        let walls = sheets.indices.filter { sheets[$0].kind == .wall && agree[$0] != nil }, paints = walls.map(paint)
        let owns = paints.map(S.paint)
        if let usual = S.main(zip(paints, owns).flatMap { p, b in b.map { b in p.filter { abs(S.light($0) - S.light(b)) < 0.1 } } ?? [] }, within: 0.2) {
            for (n, k) in walls.enumerated() {
                guard let own = owns[n], let e = even[k] else { continue }
                let l = S.light(usual) - S.light(own), t = usual - own - Colour(repeating: l), far = max(abs(t.x), abs(t.y), abs(t.z)), trust = S.isLight(usual - own)
                guard l > -0.5, l < 0.8, far < 0.12, trust > 0 else { continue }
                // White cabinets right beside it are in the same light: when they are much brighter, it is darker paint and no shade.
                if l > 0, let more = beside(k), more > 0.2 { S.say("    \(sheets[k].id) is painted darker: \(S.css(S.ex(own)))"); continue }
                var add = (Colour(repeating: l * (l > 0 ? 0.8 : 0.65)) + t * 0.5) * trust; add.w = 0
                S.say("    \(sheets[k].id): \(S.css(S.ex(own))) to \(S.css(S.ex(own + add)))")
                for i in 0..<e.count { e.at[i] += add }
            }
        }
        if let g = agree[0] {
            ground = S.ground(g, fixed: fixed(g.w, g.h)) { x, y in self.evenAt(0, Float(x), Float(y)) }
            level(g)
        }
        lap("light taken out")
    }
    /// Where nobody walks: under what stands there for good, and outside the walls. The floor is not to be seen there, and goes on.
    func fixed(_ w: Int, _ h: Int) -> Grid<UInt8> {
        let out = Grid<UInt8>(w, h, 0), outline = room.floor.outline.filter { $0.count >= 2 }, sheet = sheets[0]
        let built = boxes.filter { ["storage", "fridge", "oven", "stove", "dishwasher", "washer", "sink", "toilet", "bathtub", "fireplace", "stairs"].contains($0.kind) && $0.middle.y - $0.half.y < 0.3 }
        S.each(h, atOnce: 8) { y in for x in 0..<w {
            let p = sheet.corner + sheet.across * ((Float(x) + 0.5) * S.step) + sheet.down * ((Float(y) + 0.5) * S.step)
            out.at[y * w + x] = !S.inside(Double(p.x), Double(p.z), outline) ? 2 : built.contains { let o = simd_abs($0.own(p)); return o.x < $0.half.x && o.z < $0.half.z } ? 1 : 0
        } }
        return out
    }
    /// How much brighter than a wall the furniture is that stands before it, not farther away than an arm
    /// reaches: the brightest broad side of it, in the photos that show both (a logarithm).
    func beside(_ k: Int) -> Float? {
        let wall = sheets[k]
        func bright(_ l: S.Look) -> Float? { guard let p = l.patch, l.seen > 150 else { return nil }; return S.main((0..<p.count).filter { p.at[$0].w > 0 }.map { S.ln(Colour(p.at[$0])) }).map(S.light) }
        let mine = Dictionary(of[k].compactMap { l in bright(l).map { (l.eye, $0) } }, uniquingKeysWith: { a, _ in a })
        return sheets.indices.compactMap { n -> Float? in
            let s = sheets[n]
            guard s.kind == .face, !of[n].isEmpty else { return nil }
            let d = s.corner + s.across * (s.wide / 2) + s.down * (s.high / 2) - wall.corner, along = simd_dot(d, wall.across), out = simd_dot(d, wall.normal)
            guard out > 0.05, out < 0.8, along > -0.4, along < wall.wide + 0.4 else { return nil }
            let more = of[n].compactMap { l in mine[l.eye].flatMap { m in bright(l).map { $0 - m } } }.sorted()
            return more.isEmpty ? nil : more[more.count / 2]
        }.max()
    }
    var ground: S.Ground?
    /// For the floor, 2 cm to a dot: the haze that is taken off its colours, then what is added to their logarithms; and where nothing is to be made of them.
    var floorHaze: Grid<Colour>?, floorEven: Grid<Colour>?, floorLost: Grid<Bool>?, floorMain: [UInt8: Colour] = [:]
    /// The same boards are to look the same by the window, under the lamp and in the shade. What each kind of floor has for
    /// a colour within a foot or two is brought near to the colour it has for the most part, and the shine is taken off it;
    /// what is smaller, the grain and the pattern, stays.
    func level(_ g: Grid<Colour>) {
        let w = g.w, h = g.h, even = Grid<Colour>(w, h, .zero), haze = Grid<Colour>(w, h, .zero), lost = Grid<Bool>(w, h, false), kind = ground!.on, small = ground!.pieces, block = 4, bw = (w - 1) / block + 1, bh = (h - 1) / block + 1
        S.each(h, atOnce: 8) { y in for x in 0..<w { even.at[y * w + x] = self.evenAt(0, Float(x), Float(y)) } }
        var mains: [UInt8: Colour] = [:]
        for k in Set((0..<kind.count).map { kind.at[$0] }) where k > 0 {
            let sum = Grid<Colour>(bw, bh, .zero); var cells: [Colour] = []
            for y in 0..<h { for x in 0..<w where kind.at[y * w + x] == k && g.at[y * w + x].w > 0.75 && small.at[y * w + x] < 255 {
                let c = g.at[y * w + x] * S.ex(even.at[y * w + x])
                if (x + y) % 5 == 0 { cells.append(S.ln(c)) }
                sum.at[y / block * bw + x / block] += Colour(c.x, c.y, c.z, 1)
            } }
            let rug = Int(k) <= ground!.rugs.count
            guard let mid = rug ? S.main(cells, within: 0.2) : S.boards(cells) else { continue }
            let main = S.ex(mid)
            mains[k] = main
            let broad = S.blur(sum, rug ? 6 : 3.2), keep: Float = rug ? 0.4 : 0.12
            S.each(h, atOnce: 8) { y in for x in 0..<w where kind.at[y * w + x] == k {
                let i = y * w + x, b = S.soft(broad, (Float(x) + 0.5) / Float(block) - 0.5, (Float(y) + 0.5) / Float(block) - 0.5)
                guard b.w > 0.01 else { continue }
                let c = b / b.w, f = rug ? (k: 1, s: 0, off: 0) : S.haze(c, over: main), s = max(0, min(f.s, min(c.x, c.y, c.z) * 0.8)), e = S.ex(even.at[i])
                var d = (S.ln(main) - S.ln(c - Colour(repeating: s))) * (1 - keep); d.w = 0
                haze.at[i] = Colour(s / e.x, s / e.y, s / e.z, 0)
                even.at[i] += simd_clamp(d, Colour(repeating: -1.1), Colour(repeating: 1.5))
                // Too dark for the camera, it lost its colour.
                let most = max(d.x, d.y, d.z), least = min(d.x, d.y, d.z)
                if !rug, f.k < 0.3 && f.s > 20 || f.s > 130 || most > 0.8 && most - least > 0.55 || g.at[i].w < 0.75 && g.at[i].w > 0 { lost.at[i] = true }
            } }
            guard !rug else { continue }
            // Narrow streaks of light: only what is haze is taken off, for some boards are lighter than others. Where hardly
            // any board shows through, it is a glare that hides everything, or a grey thing that lies there: that has an edge.
            let fine = Grid<Colour>(w, h, .zero)
            for i in 0..<kind.count where kind.at[i] == k && g.at[i].w > 0 { let c = simd_max(g.at[i] - haze.at[i], .zero) * S.ex(even.at[i]); fine.at[i] = Colour(c.x, c.y, c.z, 1) }
            let soft = S.blur(fine, 2.2), pale = Grid<UInt8>(w, h, 0)
            S.each(h, atOnce: 8) { y in for x in 0..<w where kind.at[y * w + x] == k && soft.at[y * w + x].w > 0.05 {
                let i = y * w + x, c = soft.at[i] / soft.at[i].w, f = S.haze(c, over: main), e = S.ex(even.at[i]), s = min(f.s - 8, min(c.x, c.y, c.z) * 0.7) * S.smooth((f.k - 0.4) / 0.25)
                if s > 0 { haze.at[i] += Colour(s / e.x, s / e.y, s / e.z, 0) }
                if f.k < 0.45, f.s > 40, fine.at[i].w > 0 { pale.at[i] = 1 }
            } }
            let (of, sizes) = S.pieces(w, h) { pale.at[$0] }
            var rim = [Float](repeating: 0, count: sizes.count), sharp = rim
            for y in 3..<max(3, h - 3) { for x in 3..<max(3, w - 3) where of.at[y * w + x] > 0 { let i = y * w + x, n = Int(of.at[i])
                for d in [1, -1, w, -w] where of.at[i + d] != of.at[i] {
                    let a = fine.at[i - d], b = fine.at[i + 2 * d], c = fine.at[i - d], e = fine.at[i + 3 * d]
                    guard a.w > 0, b.w > 0, e.w > 0 else { continue }
                    rim[n] += 1; if S.apart(S.ln(a), S.ln(b)) > 0.35, S.apart(S.ln(c), S.ln(e)) < S.apart(S.ln(a), S.ln(b)) * 1.5 { sharp[n] += 1 }
                }
            } }
            for i in 0..<of.count where of.at[i] > 0 { let n = Int(of.at[i]); if rim[n] == 0 || sharp[n] < rim[n] * 0.4 { lost.at[i] = true } }
        }
        floorEven = even; floorHaze = haze; floorLost = lost; floorMain = mains
    }
    /// How a colour that the photos agree on is shown: without the light that lies on it.
    func shown(_ k: Int, _ x: Float, _ y: Float) -> (haze: Colour, times: Colour) {
        let haze = k == 0 ? floorHaze.map { S.soft($0, x, y) } ?? .zero : .zero
        return (haze, S.ex(evenAt(k, x, y)))
    }
    /// Puts what is known of a door or window where it belongs in the coarse picture of its wall.
    func put<T>(_ g: Grid<T>, on wall: Grid<T>, _ o: (sheet: Int, s: Float, t: Float), where ok: (T) -> Bool) {
        let ox = Int((o.s / S.step).rounded()), oy = Int((o.t / S.step).rounded())
        for y in max(0, -oy)..<max(0, -oy, min(g.h, wall.h - oy)) { for x in max(0, -ox)..<max(0, -ox, min(g.w, wall.w - ox)) where ok(g.at[y * g.w + x]) { wall.at[(y + oy) * wall.w + x + ox] = g.at[y * g.w + x] } }
    }
    /// What the photos that saw a place say of the light there; the last number is how many.
    func told(_ k: Int) -> Grid<Colour> {
        let g = Grid<Colour>(sheets[k].cw, sheets[k].ch, .zero)
        for l in of[k] { if let p = l.patch { let lamp = lampOf[sheets[k].kind == .floor ? photos + l.eye : l.eye]; for y in 0..<p.h { for x in 0..<p.w where p.at[y * p.w + x].w > 0 { let w = Float(p.at[y * p.w + x].w) / 255; g.at[(y + l.y0) * g.w + x + l.x0] += Colour(lamp.x * w, lamp.y * w, lamp.z * w, w) } } } }
        return g
    }
    /// What to add to the logarithm of a colour on a surface, at a coarse dot.
    func evenAt(_ k: Int, _ x: Float, _ y: Float) -> Colour {
        if let p = parent[k] { return evenAt(p.wall, x + p.s / S.step, y + p.t / S.step) }
        if k == 0, let floorEven { return S.soft(floorEven, x, y) }
        return even[k].map { S.soft($0, (x + 0.5) / 2 - 0.5, (y + 0.5) / 2 - 0.5) } ?? faceEven[k]
    }

    // MARK: 5. Which photo has which place

    struct Piece { let look: S.Look; let box: (Int, Int, Int, Int); let number: Int }
    var pieces: [[Piece]] = []          // for each photo
    func choose() {
        marks = .init(repeating: nil, count: sheets.count); pieces = .init(repeating: [], count: photos)
        var calm = [Float](repeating: 1, count: photos)
        for (e, eye) in eyes.enumerated() { if let c = saw[e]?.crisp { calm[eye.index] = S.smooth((c - 0.36) / 0.24) * 0.85 + 0.15 } }
        let open = Set(room.openings.filter { $0.isOpen == true }.map(\.id))
        for (k, sheet) in sheets.enumerated() {
            guard let g = agree[k], !open.contains(sheet.id) else { continue }
            let mine = of[k]
            var seen = 0; for i in 0..<g.count where g.at[i].w > 0 { seen += 1 }
            guard Float(seen) / Float(g.count) > (sheet.kind == .face ? 0.5 : 0.02) else { continue }
            let tiles = S.gather(mine.count) { n -> S.Tile in
                let l = mine[n], p = l.patch!, t = Grid<Dot>(p.w, p.h, .zero), up = self.times(l.eye, k)
                for y in 0..<p.h { for x in 0..<p.w {
                    let q = p.at[y * p.w + x]
                    guard q.w > 0 else { continue }
                    let raw = Colour(q), c = raw * up, a = g.at[(y + l.y0) * g.w + x + l.x0], off = abs(S.light(c) - S.light(a)) / (14 + S.light(a) * 0.1), burnt: Float = max(q.x, q.y, q.z) > 247 ? 0.35 : 1
                    t.at[y * p.w + x] = Dot(S.byte(c.x), S.byte(c.y), S.byte(c.z), max(1, S.byte(Float(q.w) * calm[l.eye] * burnt / (1 + off * off))))
                } }
                return S.Tile(x0: l.x0, y0: l.y0, g: t)
            }
            let m: Grid<UInt16> = S.choose(g.w, g.h, tiles, calmly: sheet.kind == .opening ? 3 : 1)
            marks[k] = m
            var box = [(Int, Int, Int, Int)](repeating: (Int.max, -1, Int.max, -1), count: mine.count)
            for y in 0..<g.h { for x in 0..<g.w { let v = Int(m.at[y * g.w + x]) - 1; if v >= 0 { box[v] = (min(box[v].0, x), max(box[v].1, x), min(box[v].2, y), max(box[v].3, y)) } } }
            for n in mine.indices where box[n].1 >= 0 { pieces[mine[n].eye].append(Piece(look: mine[n], box: box[n], number: n + 1)) }
        }
        lap("chosen: \(pieces.reduce(0) { $0 + $1.count }) pieces from \(pieces.filter { !$0.isEmpty }.count) photos")
    }
    /// What the colours of a photo are multiplied by to be as bright as the others.
    func times(_ photo: Int, _ k: Int) -> Colour { let g = gain[sheets[k].kind == .floor ? photos + photo : photo]; return Colour(exp(g.x), exp(g.y), exp(g.z), 0) }

    // MARK: The pictures

    /// One picture that is written: a surface with its doors and windows, or many sides of furniture beside each other.
    final class Board {
        let name: String, w: Int, h: Int
        var parts: [(sheet: Int, x: Int, y: Int)]
        var dots: Grid<Dot>?
        let lock = NSLock()
        init(_ name: String, _ w: Int, _ h: Int, _ parts: [(Int, Int, Int)]) { self.name = name; self.w = w; self.h = h; self.parts = parts.map { (sheet: $0.0, x: $0.1, y: $0.2) } }
    }

    /// How well a coarse dot of a surface is known, and its broad colour as it is shown.
    func known(_ k: Int) -> (sure: Grid<Float>, broad: Grid<Colour>) {
        let sheet = sheets[k], sure = Grid<Float>(sheet.cw, sheet.ch, 0), broad = Grid<Colour>(sheet.cw, sheet.ch, .zero)
        guard let g = agree[k], let m = marks[k] else { return (sure, broad) }
        let window = sheet.openingKind == "window"
        S.each(g.h, atOnce: 16) { y in for x in 0..<g.w {
            let i = y * g.w + x, v = Int(m.at[i]) - 1
            if v >= 0 { let l = self.of[k][v], p = l.patch!; sure.at[i] = S.smooth((Float(p.at[(y - l.y0) * p.w + x - l.x0].w) / 255 * 700 - 35) / 70) }
            if g.at[i].w > 0 { let (dim, e) = window ? (.zero, Colour(1, 1, 1, 1)) : self.shown(k, Float(x), Float(y)), c = simd_max(g.at[i] - dim, .zero); broad.at[i] = Colour(min(255, c.x * e.x), min(255, c.y * e.y), min(255, c.z * e.z), 1) }
        } }
        return (sure, broad)
    }

    func make(_ place: URL) throws -> S.Answer {
        var answer = S.Answer()
        // What goes onto which picture.
        var boards: [Board] = []
        for (k, sheet) in sheets.enumerated() where marks[k] != nil && (sheet.kind == .floor || sheet.kind == .wall) {
            boards.append(Board(sheet.id, sheet.w, sheet.h, [(k, 0, 0)] + sheet.openings.filter { marks[$0.sheet] != nil }.map { ($0.sheet, Int(($0.s / sheet.texel).rounded()), Int(($0.t / sheet.texel).rounded())) }))
        }
        let faces = sheets.indices.filter { marks[$0] != nil && sheets[$0].kind == .face }
        if let fronts = pack(faces) { boards.append(fronts) }
        // So many at once as there is room for; the photos are gone through again for the next.
        var groups: [[Board]] = [], full = 0
        for b in boards.sorted(by: { $0.w * $0.h > $1.w * $1.h }) { if groups.isEmpty || full + b.w * b.h > 6_500_000 { groups.append([]); full = 0 }; groups[groups.count - 1].append(b); full += b.w * b.h }

        let fm = FileManager.default, half = place.appendingPathComponent("surfaces.part", isDirectory: true), done = place.appendingPathComponent("surfaces", isDirectory: true)
        try? fm.removeItem(at: half)
        // Only inside a folder that is there: a scan that was deleted meanwhile does not come back.
        guard (try? fm.createDirectory(at: half, withIntermediateDirectories: false)) != nil else { throw S.Problem.unwritable }
        defer { try? fm.removeItem(at: half) }
        var share: [Int: (seen: Float, colour: Colour?)] = [:]
        for (n, group) in groups.enumerated() {
            let from = 0.42 + 0.53 * Double(n) / Double(groups.count), long = 0.53 / Double(groups.count)
            for b in group { b.dots = Grid(b.w, b.h, .zero) }
            try expose(group) { try self.reach(from + long * 0.8 * $0) }
            malloc_zone_pressure_relief(nil, 0)          // the photos' readers keep a good deal for later
            lap("\(group.count) pictures taken from the photos")
            for b in group {
                if b.name == "fronts" { finishFronts(b, &share) } else { finish(b, &share) }
                guard let dots = b.dots, S.write(dots, to: half.appendingPathComponent(b.name + ".jpg")) else { throw S.Problem.unwritable }
                b.dots = nil
            }
            lap("\(group.map(\.name).joined(separator: ", ")) done")
            try reach(from + long)
        }

        // What is what.
        func round(_ v: Float) -> Double { (Double(v) * 1000).rounded() / 1000 }
        func name(_ id: String) -> (String, String?) { id.hasSuffix("-back") ? (String(id.dropLast(5)), "back") : (id, nil) }
        let usualWall = S.main(sheets.indices.filter { sheets[$0].kind == .wall }.compactMap { share[$0] }.filter { $0.seen > 0.15 }.flatMap { s in s.colour.map { c in [Colour](repeating: S.ln(c), count: 12) } ?? [] }, within: 0.2).map { S.ex($0) }
        answer.usual.wall = usualWall.map(S.css)
        answer.usual.door = S.main(sheets.indices.filter { sheets[$0].openingKind == "door" }.compactMap { share[$0] }.filter { $0.seen > 0.5 }.flatMap { s in s.colour.map { c in [Colour](repeating: S.ln(c), count: 12) } ?? [] }, within: 0.25).map { S.css(S.ex($0)) }
        for (k, sheet) in sheets.enumerated() {
            let have = share[k], file = have.map { _ in "surfaces/" + sheet.id + ".jpg" }, (id, side) = name(sheet.id)
            switch sheet.kind {
            case .floor:
                answer.floor = S.Answer.Sheet(file: file, at: [round(sheet.corner.x), round(sheet.corner.z)], size: [round(sheet.wide), round(sheet.high)], pixels: file.map { _ in [sheet.w, sheet.h] }, seen: round(have?.seen ?? 0), color: have?.colour.map(S.css))
                answer.usual.floor = answer.floor?.color
            case .wall: answer.walls.append(S.Answer.Sheet(id: id, side: side, file: file, size: [round(sheet.wide), round(sheet.high)], pixels: file.map { _ in [sheet.w, sheet.h] }, seen: round(have?.seen ?? 0), color: (have?.colour ?? usualWall).map(S.css)))
            case .opening: answer.openings.append(S.Answer.Opening(id: id, side: side, seen: round(have?.seen ?? 0), covered: sheet.openingKind == "covered" ? true : nil, color: (have?.seen ?? 0) > 0.35 ? have?.colour.map(S.css) : nil))
            case .face: break
            }
        }
        answer.things = things()
        if let fronts = boards.first(where: { $0.name == "fronts" }) {
            answer.fronts = S.Answer.Fronts(file: "surfaces/fronts.jpg", pixels: [fronts.w, fronts.h])
            for p in fronts.parts { if let box = sheets[p.sheet].box, let have = share[p.sheet], have.seen > 0.55, let n = answer.things.firstIndex(where: { $0.id == box.id }) {
                answer.things[n].faces = (answer.things[n].faces ?? [:]).merging([String(sheets[p.sheet].id.split(separator: ".").last ?? ""): S.Answer.Face(at: [p.x, p.y], size: [sheets[p.sheet].w, sheets[p.sheet].h], seen: round(have.seen))]) { a, _ in a }
            } }
        }
        // The old ones go when the new ones are whole. Without the list nobody reads the pictures.
        try? fm.removeItem(at: place.appendingPathComponent("surfaces.json"))
        try? fm.removeItem(at: done)
        guard (try? fm.moveItem(at: half, to: done)) != nil else { throw S.Problem.unwritable }
        return answer
    }

    /// Takes the fine detail of some pictures from the photos.
    func expose(_ group: [Board], _ tell: @escaping (Double) throws -> Void) throws {
        var where_: [Int: (Board, Int, Int)] = [:]
        for b in group { for p in b.parts { where_[p.sheet] = (b, p.x, p.y) } }
        let work = eyes.indices.filter { e in pieces[eyes[e].index].contains { where_[$0.look.sheet] != nil } }
        var next = 0, finished = 0, stopped: Error?
        DispatchQueue.concurrentPerform(iterations: min(hands, max(1, work.count))) { _ in
            while true {
                lock.lock(); let turn = next; next += 1; let halt = stopped != nil; lock.unlock()
                guard turn < work.count, !halt else { return }
                autoreleasepool { self.expose(work[turn], where_) }
                lock.lock(); finished += 1; let f = finished; if stopped == nil { do { try tell(Double(f) / Double(work.count)) } catch { stopped = error } }; lock.unlock()
            }
        }
        if let stopped { throw stopped }
    }
    func expose(_ e: Int, _ boards: [Int: (Board, Int, Int)]) {
        let eye = eyes[e], mine = pieces[eye.index].filter { boards[$0.look.sheet] != nil }
        guard let mask = saw[e]?.mask else { return }
        // Seen from near by, half its dots are enough.
        let near = mine.allSatisfy { p in
            let sheet = sheets[p.look.sheet], k = S.Walk(eye, sheet, S.Fit(a: sheet.base))
            return [(p.box.0, p.box.2), (p.box.1, p.box.2), (p.box.0, p.box.3), (p.box.1, p.box.3)].allSatisfy { x, y in k.sharp / simd_length(k.start + k.ds * (Float(x) * S.step) + k.dt * (Float(y) * S.step)) * sheet.texel > 1.5 }
        }
        guard let full = S.Bitmap.read(folder.appendingPathComponent(eye.file), every: near ? 2 : 1) else { return }
        let photo = near ? [full, full.half()] : { let h = full.half(); return [full, h, h.half()] }()
        for piece in mine {
            let look = piece.look, k = look.sheet, up = times(eye.index, k)
            guard let p = look.patch, let g = agree[k], let m = marks[k], let (board, ox, oy) = boards[k], let dots = board.dots else { continue }
            let sheet = sheets[k], x0 = max(0, piece.box.0 - 2), x1 = min(g.w, piece.box.1 + 3), y0 = max(0, piece.box.2 - 2), y1 = min(g.h, piece.box.3 + 3), w = x1 - x0, h = y1 - y0
            // Its own dots, softened at the border to the next photo.
            let own = Grid<Float>(w, h, 0), share = Grid<Float>(w, h, 0)
            for y in 0..<h { for x in 0..<w where m.at[(y + y0) * g.w + x + x0] == UInt16(piece.number) { own.at[y * w + x] = 1 } }
            for y in 0..<h { for x in 0..<w {
                var s: Float = 0
                for j in -1...1 where y + j >= 0 && y + j < h { for i in -1...1 where x + i >= 0 && x + i < w { s += own.at[(y + j) * w + x + i] * Float((2 - abs(i)) * (2 - abs(j))) } }
                share.at[y * w + x] = s / 16
            } }
            // What it lacks to what all agree on, broadly.
            let reach = 8, bx0 = max(0, x0 - reach), bx1 = min(g.w, x1 + reach), by0 = max(0, y0 - reach), by1 = min(g.h, y1 + reach), lack = Grid<Colour>(bx1 - bx0, by1 - by0, .zero)
            let window = sheet.openingKind == "window"
            for y in max(by0, look.y0)..<max(by0, look.y0, min(by1, look.y0 + p.h)) { for x in max(bx0, look.x0)..<max(bx0, look.x0, min(bx1, look.x0 + p.w)) {
                let q = p.at[(y - look.y0) * p.w + x - look.x0], a = g.at[y * g.w + x]
                if q.w > 0, a.w > 0 { var d = a - Colour(q) * up; d.w = 1; lack.at[(y - by0) * lack.w + x - bx0] = d }
            } }
            let broad = S.blur(lack, 3), times = Grid<Colour>(w, h, .zero), plus = Grid<Colour>(w, h, .zero)
            for y in 0..<h { for x in 0..<w {
                let (dim, e) = window ? (.zero, Colour(1, 1, 1, 1)) : shown(k, Float(x + x0), Float(y + y0)), l = broad.at[(y + y0 - by0) * lack.w + x + x0 - bx0], b = l.w > 0.01 ? l / l.w - dim : -dim
                times.at[y * w + x] = window ? Colour(1, 1, 1, 0) : Colour(e.x * up.x, e.y * up.y, e.z * up.z, 0)
                plus.at[y * w + x] = window ? .zero : Colour(b.x * e.x, b.y * e.y, b.z * e.z, 0)
            } }
            board.lock.lock()
            S.lay(look, eye, sheet, mask, photo, share, times, plus, x0, y0, on: dots, ox, oy)
            board.lock.unlock()
        }
    }

    // MARK: Finishing

    /// Softened over the dots beside it.
    func softened(_ g: Grid<Float>) -> Grid<Float> {
        let out = Grid<Float>(g.w, g.h, 0)
        S.each(g.h, atOnce: 16) { y in for x in 0..<g.w {
            var s: Float = 0
            for j in -1...1 { for i in -1...1 { s += g.at[max(0, min(g.h - 1, y + j)) * g.w + max(0, min(g.w - 1, x + i))] * Float((2 - abs(i)) * (2 - abs(j))) } }
            out.at[y * g.w + x] = s / 16
        } }
        return out
    }
    /// Lays `under` wherever nothing is known, softly.
    func finish(_ dots: Grid<Dot>, _ ox: Int, _ oy: Int, _ w: Int, _ h: Int, _ texel: Float, _ sure: Grid<Float>, _ under: Grid<Colour>, fading: Bool = false) {
        let r = texel / S.step, soft = softened(sure)
        S.each(h, atOnce: 32) { y in
            let gy = (Float(y) + 0.5) * r - 0.5, fy = max(0, min(Float(soft.h) - 1.001, gy)), j = Int(fy), b = fy - Float(j), row = dots.at + (y + oy) * dots.w + ox
            for x in 0..<w {
                let gx = (Float(x) + 0.5) * r - 0.5, fx = max(0, min(Float(soft.w) - 1.001, gx)), i = Int(fx), a = fx - Float(i), p = soft.at + j * soft.w + i, c = row[x]
                let much = (p[0] * (1 - a) + p[1] * a) * (1 - b) + (p[soft.w] * (1 - a) + p[soft.w + 1] * a) * b, have = c.w > 20 ? fading ? min(1, much * 1.5) : S.smooth(much * 1.6 - 0.3) : 0
                var v = have > 0 ? Colour(c) * (255 / Float(c.w)) : .zero
                if have < 1 { v = v * have + S.soft(under, gx, gy) * (1 - have) }
                row[x] = Dot(S.byte(v.x), S.byte(v.y), S.byte(v.z), 255)
            }
        }
    }

    func finish(_ board: Board, _ share: inout [Int: (seen: Float, colour: Colour?)]) {
        guard let first = board.parts.first, let dots = board.dots else { return }
        let sheet = sheets[first.sheet], (sure, broad) = known(first.sheet)
        if sheet.kind == .floor { board.dots = floor(sheet, dots, sure, broad, &share[first.sheet]); return }
        var cells: [Colour] = []; for i in stride(from: 0, to: broad.count, by: max(1, broad.count / 20000)) where sure.at[i] > 0.5 && broad.at[i].w > 0 && (agree[first.sheet]?.at[i].w ?? 0) > 0.75 { cells.append(S.ln(broad.at[i])) }
        let usual = S.paint(cells)
        // 0 unseen, 1 paint, 2 something else, 3 a door or window, which is looked after by itself.
        let kind = Grid<UInt8>(sheet.cw, sheet.ch, 0)
        let g = agree[first.sheet]
        for i in 0..<kind.count where sure.at[i] > 0.5 {
            // Burnt out by the window beside it: nothing is known of the paint there.
            if let g, g.at[i].w < 0.75 { sure.at[i] = 0; continue }
            let d = simd_abs(S.ln(broad.at[i]) - (usual ?? .zero)); kind.at[i] = max(d.x, d.y, d.z) < 0.2 ? 1 : 2
        }
        for o in sheet.openings { let g = Grid<UInt8>(sheets[o.sheet].cw, sheets[o.sheet].ch, 3); put(g, on: kind, o) { _ in true } }
        let hung = S.hanging(kind, broad, usual)
        // A door of which only half was seen, or what is left of a chair or a plant that stood before the wall, breaks off where the photos do.
        // It counts as not seen from here on. What that lays bare may be a last strip of the same thing, so it is looked for once more.
        let half = S.halfSeen(kind, broad, except: hung, hidden: S.behind(boxes, sheet))
        for i in 0..<kind.count where kind.at[i] == 2 && half.at[i] < 2.6 { kind.at[i] = 0; sure.at[i] = 0 }
        for _ in 0..<2 {
            let (of, sizes) = S.pieces(kind.w, kind.h) { kind.at[$0] }
            var cut = [Int](repeating: 0, count: sizes.count), rim = cut
            for y in 0..<kind.h { for x in 0..<kind.w where kind.at[y * kind.w + x] == 2 {
                let i = y * kind.w + x, n = Int(of.at[i])
                for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < kind.w), (i - kind.w, y > 0), (i + kind.w, y + 1 < kind.h)] where ok && kind.at[j] != 2 { rim[n] += 1; if kind.at[j] == 0 { cut[n] += 1 } }
            } }
            for i in 0..<kind.count where kind.at[i] == 2 {
                let n = Int(of.at[i])
                if sizes[n] < 1500 && cut[n] * 10 > rim[n] * 3 { sure.at[i] = 0 } else if sizes[n] < 60 { sure.at[i] = 0; continue } else { continue }
                kind.at[i] = 0
            }
        }
        var seen: Float = 0
        // Where a photo's part ends at something that stood in the way, a little of that thing is still on it.
        let source = Grid<Colour>(sheet.cw, sheet.ch, .zero), door = S.away(kind.w, kind.h) { kind.at[$0] == 3 }, gap = S.away(kind.w, kind.h) { kind.at[$0] == 0 && door.at[$0] > 3 }
        // The edge of a shelf or a leaf, no thicker than a finger or two, right where the photos end.
        let paint = S.away(kind.w, kind.h) { kind.at[$0] != 2 }, thick = S.away(kind.w, kind.h) { paint.at[$0] > 2.2 && paint.at[$0] < 1e5 }, dark = darkest(dots, sheet, kind, gap), low = usual.map { exp(S.light($0) - 0.3) } ?? 0
        // A curtain lies in the shade of what stands before it.
        let cloth = hung.flatMap { hung in S.main(broad) { hung.at[$0] == 1 }.map(S.light) }
        func shaded(_ i: Int) -> Bool { cloth.map { hung?.at[i] == 1 && broad.at[i].w > 0 && S.light(S.ln(broad.at[i])) < $0 - 0.16 } ?? false }
        let thin = S.away(kind.w, kind.h) { gap.at[$0] < 5 && (kind.at[$0] == 2 && thick.at[$0] > 3 || kind.at[$0] == 1 && dark.at[$0] < low) || gap.at[$0] < 9 && shaded($0) }
        for i in 0..<kind.count where kind.at[i] < 3 {
            if gap.at[i] < 1.6 || thin.at[i] < 1.6 { sure.at[i] = 0 } else if kind.at[i] == 1 { source.at[i] = broad.at[i] }
            seen += sure.at[i]
        }
        share[first.sheet] = (seen / Float(sure.count), usual.map { S.ex($0) })
        // Its very ends show a little of the next wall and of the ceiling.
        for y in 0..<sure.h { for x in 0..<sure.w where x == 0 || x == sure.w - 1 || y == 0 { sure.at[y * sure.w + x] = 0 } }
        var some = 0; for i in 0..<source.count where source.at[i].w > 0 { some += 1 }
        let plain = usual.map { S.ex($0) } ?? Colour(222, 217, 208, 1)
        if some < 60 { for i in 0..<source.count { source.at[i] = plain } }
        let under = S.fill(source)
        // Behind a sofa, a little away from what was seen, the wall is taken to be as it is for the most part.
        if let usual { let away = S.away(kind.w, kind.h) { source.at[$0].w > 0 }; for i in 0..<under.count { let l = usual + (S.ln(under.at[i]) - usual) * (0.4 + 0.6 * exp(-away.at[i] / 16)); under.at[i] = S.ex(l) } }
        for o in board.parts.dropFirst() {
            let at = sheet.openings.first { $0.sheet == o.sheet }!, (sure2, broad2) = known(o.sheet), own = S.main(broad2)
            var n: Float = 0; for i in 0..<sure2.count { n += sure2.at[i] }
            share[o.sheet] = (n / Float(sure2.count), own.map { S.ex($0) })
            put(sure2, on: sure, at) { _ in true }; put(S.fill(broad2), on: under, at) { $0.w > 0 }
        }
        // Between a door and its wall a dot may belong to neither.
        for o in sheet.openings { let x0 = Int(o.s / S.step), y0 = Int(o.t / S.step), x1 = x0 + sheets[o.sheet].cw, y1 = y0 + sheets[o.sheet].ch
            for y in max(1, y0 - 2)..<max(1, y0 - 2, min(sure.h - 1, y1 + 3)) { for x in max(1, x0 - 2)..<max(1, x0 - 2, min(sure.w - 1, x1 + 3)) where min(abs(x - x0), abs(x - x1), abs(y - y0), abs(y - y1)) < 3 {
                let i = y * sure.w + x; sure.at[i] = max(sure.at[i], min(sure.at[i - 1], sure.at[i + 1]), min(sure.at[i - sure.w], sure.at[i + sure.w]), min(sure.at[max(0, i - 2)], sure.at[i + 1]), min(sure.at[i - 1], sure.at[min(sure.count - 1, i + 2)]))
            } }
        }
        var whole = dots
        if let hung {
            // A curtain goes on behind the table that stood before it, down to where its hem was seen.
            let have = Grid<Bool>(sure.w, sure.h, false), stuff = Grid<UInt8>(sure.w, sure.h, 1), none = Grid<Bool>(sure.w, sure.h, false)
            for turn in 0..<3 {
                var left = 0
                for i in 0..<have.count { have.at[i] = have.at[i] || sure.at[i] > 0.5; if hung.at[i] > 0 { stuff.at[i] = 2 }; if hung.at[i] > 0, !have.at[i] { left += 1 } }
                guard left > 30 else { break }
                let want = Grid<Bool>(sure.w, sure.h, false); for i in 0..<want.count { want.at[i] = hung.at[i] > 0 && !have.at[i] }
                let (marks, copies) = S.goOn(whole, sheet, have, want, stuff, none, reach: 45)
                guard !copies.isEmpty else { break }
                whole = laid(whole, sheet, marks, copies)
                for i in 0..<want.count where want.at[i] && marks.at[i] > 0 { have.at[i] = true; sure.at[i] = 1 }
                lap("\(sheet.id): a curtain gone on with, \(left) dots, turn \(turn + 1)")
            }
        }
        finish(whole, 0, 0, sheet.w, sheet.h, sheet.texel, sure, under)
        board.dots = whole
    }
    /// The darkest fine dot in each coarse one near the end of what was seen.
    func darkest(_ dots: Grid<Dot>, _ sheet: S.Sheet, _ kind: Grid<UInt8>, _ gap: Grid<Float>) -> Grid<Float> {
        let out = Grid<Float>(kind.w, kind.h, 255), r = S.step / sheet.texel
        S.each(kind.h, atOnce: 8) { y in for x in 0..<kind.w where kind.at[y * kind.w + x] == 1 && gap.at[y * kind.w + x] < 5 {
            var least: Float = 255
            for v in Int(Float(y) * r)..<max(Int(Float(y) * r) + 1, min(dots.h, Int(Float(y + 1) * r))) where v < dots.h { for u in Int(Float(x) * r)..<max(Int(Float(x) * r) + 1, min(dots.w, Int(Float(x + 1) * r))) where u < dots.w {
                let c = dots.at[v * dots.w + u]; if c.w > 60 { least = min(least, S.light(Colour(c)) * 255 / Float(c.w)) }
            } }
            out.at[y * kind.w + x] = least
        } }
        return out
    }
    func finishFronts(_ board: Board, _ share: inout [Int: (seen: Float, colour: Colour?)]) {
        guard let dots = board.dots else { return }
        for p in board.parts {
            let sheet = sheets[p.sheet], (sure, broad) = known(p.sheet)
            var n: Float = 0; for i in 0..<sure.count { n += sure.at[i] }
            share[p.sheet] = (n / Float(sure.count), S.main(broad).map { S.ex($0) })
            finish(dots, p.x, p.y, sheet.w, sheet.h, sheet.texel, sure, S.fill(broad))
            // Its edge goes on a little, so that nothing of its neighbour shows from afar.
            let x0 = p.x, x1 = p.x + sheet.w - 1, y0 = p.y, y1 = p.y + sheet.h - 1
            for y in y0...y1 { let row = dots.at + y * dots.w; for i in 1...Self.gap { if x0 >= i { row[x0 - i] = row[x0] }; if x1 + i < dots.w { row[x1 + i] = row[x1] } } }
            for x in max(0, x0 - Self.gap)...min(dots.w - 1, x1 + Self.gap) { for i in 1...Self.gap { if y0 >= i { dots.at[(y0 - i) * dots.w + x] = dots.at[y0 * dots.w + x] }; if y1 + i < dots.h { dots.at[(y1 + i) * dots.w + x] = dots.at[y1 * dots.w + x] } } }
        }
    }
    static let gap = 4
    /// Sets the sides of the furniture beside each other on one picture, the tallest first.
    func pack(_ faces: [Int]) -> Board? {
        guard !faces.isEmpty else { return nil }
        let total = faces.reduce(0) { $0 + (sheets[$1].w + 2 * Self.gap) * (sheets[$1].h + 2 * Self.gap) }, widest = faces.map { sheets[$0].w }.max()! + 2 * Self.gap, wide = min(2048, max(widest, Int(Double(total).squareRoot() * 1.1)))
        var x = 0, y = 0, row = 0, right = 0, parts: [(Int, Int, Int)] = []
        for k in faces.sorted(by: { sheets[$0].h > sheets[$1].h }) {
            let w = sheets[k].w + 2 * Self.gap, h = sheets[k].h + 2 * Self.gap
            if x + w > wide { x = 0; y += row; row = 0 }
            guard y + h <= 4096 else { continue }
            parts.append((k, x + Self.gap, y + Self.gap)); x += w; row = max(row, h); right = max(right, x)
        }
        return Board("fronts", right, y + row, parts)
    }

    func floor(_ sheet: S.Sheet, _ dots: Grid<Dot>, _ sure: Grid<Float>, _ broad: Grid<Colour>, _ share: inout (seen: Float, colour: Colour?)?) -> Grid<Dot> {
        let w = sheet.cw, h = sheet.ch, outline = room.floor.outline.filter { $0.count >= 2 }
        // Along the walls the floor's edge is the skirting board's: it is left out and gone on with.
        let inside = Grid<Bool>(w, h, false), rim = Grid<Float>(w, h, 1)
        S.each(h, atOnce: 8) { y in for x in 0..<w {
            let p = SIMD2(Double(sheet.corner.x) + (Double(x) + 0.5) * Double(S.step), Double(sheet.corner.z) + (Double(y) + 0.5) * Double(S.step))
            inside.at[y * w + x] = S.inside(p.x, p.y, outline)
            for wall in self.room.walls where wall.center.count == 3 {
                let a = wall.yaw * .pi / 180, d = p - SIMD2(wall.center[0], wall.center[2]), s = d.x * cos(a) - d.y * sin(a), n = d.x * sin(a) + d.y * cos(a)
                if abs(s) < wall.width / 2 + 0.03, abs(n) < 0.045 { rim.at[y * w + x] = 0 }
            }
        } }
        let have = Grid<Bool>(w, h, false), want = Grid<Bool>(w, h, false)
        var n: Float = 0, all: Float = 0
        for i in 0..<sure.count {
            if inside.at[i] { all += 1; n += sure.at[i] }
            // Burnt out by the sun: nothing is known of what is there.
            have.at[i] = sure.at[i] > 0.5 && rim.at[i] > 0 && min(broad.at[i].x, broad.at[i].y, broad.at[i].z) < 240 && floorLost?.at[i] != true
        }
        // What lies about, and is quite another colour than the floor or the rug round it: slippers, a cable. It is not
        // copied anywhere; and where it is cut off, like the foot of a chair, it goes. What is broad is a rug and stays.
        let kind = ground?.on ?? Grid<UInt8>(w, h, 1), rugs = ground?.rugs.count ?? 0, main = ground?.main ?? 1, odd = oddities(have, broad, kind)
        for i in 0..<sure.count { want.at[i] = !have.at[i] && (inside.at[i] || rim.at[i] == 0) }
        let plain = (0..<sure.count).filter { have.at[$0] && kind.at[$0] == main }.count > Int(all / 40)
        let usual = S.main(broad) { have.at[$0] && inside.at[$0] && (!plain || kind.at[$0] == main) }.map { S.ex($0) } ?? Colour(200, 196, 188, 1)
        share = (n / max(1, all), usual)
        let seen = Grid<Bool>(w, h, false); for i in 0..<seen.count { seen.at[i] = have.at[i] }
        // A stretch at a time, and the next goes on from there.
        let some = agree[0]!, far = S.away(w, h) { have.at[$0] || some.at[$0].w > 0 }, most: Float = 65
        var now = dots
        for turn in 0..<5 {
            var left = 0; for i in 0..<want.count where want.at[i] && !have.at[i] && (kind.at[i] <= rugs || far.at[i] < most) { left += 1 }
            guard left > 30 else { break }
            let (marks, copies) = S.goOn(now, sheet, have, want, kind, odd, reach: turn < 3 ? 45 : 70)
            guard !copies.isEmpty else { break }
            now = laid(now, sheet, marks, copies)
            var more = 0; for i in 0..<want.count where !have.at[i] && marks.at[i] > 0 { have.at[i] = true; more += 1 }
            lap("floor gone on with: \(copies.count) copies, \(more) of \(left) dots")
            guard more > 30 else { break }
        }
        // Farther from what was seen, less and less of the pattern, until it is the plain colour.
        let sure = Grid<Float>(w, h, 0), under = Grid<Colour>(w, h, usual)
        for i in 0..<sure.count where have.at[i] { sure.at[i] = kind.at[i] <= rugs ? 1 : S.smooth((most - far.at[i]) / 30) }
        for k in Set((0..<kind.count).map { kind.at[$0] }) where k > 0 { if let c = S.main(broad, where: { seen.at[$0] && kind.at[$0] == k }) { let c = S.ex(c); for i in 0..<kind.count where kind.at[i] == k { under.at[i] = c } } }
        finish(now, 0, 0, sheet.w, sheet.h, sheet.texel, sure, under, fading: true)
        return now
    }
    /// The picture with its copies, each soft at its border to the next.
    func laid(_ dots: Grid<Dot>, _ sheet: S.Sheet, _ marks: Grid<UInt16>, _ copies: [S.Copy]) -> Grid<Dot> {
        let w = marks.w, h = marks.h, out = Grid<Dot>(sheet.w, sheet.h, .zero), r = sheet.texel / S.step, even = S.evened(dots, sheet, marks, copies)
        S.each(sheet.h, atOnce: 16) { y in
            let gy = max(0, min(Float(h) - 1.001, (Float(y) + 0.5) * r - 0.5)), j = Int(gy), b = gy - Float(j)
            for x in 0..<sheet.w {
                let gx = max(0, min(Float(w) - 1.001, (Float(x) + 0.5) * r - 0.5)), i = Int(gx), a = gx - Float(i), at = j * w + i, m = (marks.at[at], marks.at[at + 1], marks.at[at + w], marks.at[at + w + 1])
                let e = (even.at[at], even.at[at + 1], even.at[at + w], even.at[at + w + 1])
                func value(_ m: UInt16) -> Colour {
                    guard m > 0 else { return .zero }
                    let c = m == 1 ? S.Copy(dx: 0, dy: 0, times: Colour(1, 1, 1, 0)) : copies[Int(m) - 2], u = x + c.dx, v = y + c.dy
                    guard u >= 0, v >= 0, u < sheet.w, v < sheet.h else { return .zero }
                    let d = dots.at[v * sheet.w + u]
                    guard d.w > 100 else { return .zero }
                    var o = Colour(d) * (255 / Float(d.w)) * c.times; o.w = 1
                    return o
                }
                // Close to 0, 1 + x + x² / 2 is what the exponential is.
                func light(_ e: Colour) -> Colour { let l = 1 + e + e * e / 2; return Colour(l.x, l.y, l.z, 1) }
                var sum = Colour.zero
                if m.0 == m.1, m.0 == m.2, m.0 == m.3 { sum = value(m.0); if m.0 > 1 { sum *= light((e.0 * (1 - a) + e.1 * a) * (1 - b) + (e.2 * (1 - a) + e.3 * a) * b) } } else {
                    sum = value(m.0) * light(e.0) * ((1 - a) * (1 - b)) + value(m.1) * light(e.1) * (a * (1 - b)) + value(m.2) * light(e.2) * ((1 - a) * b) + value(m.3) * light(e.3) * (a * b)
                }
                if sum.w > 0.01 { out.at[y * sheet.w + x] = Dot(S.byte(sum.x / sum.w), S.byte(sum.y / sum.w), S.byte(sum.z / sum.w), 255) }
            }
        }
        return out
    }

    /// The dots that are much brighter or darker, or of quite another tint, than what they lie on, and are not to be copied.
    /// Where such a thing is cut off, like the foot of a chair, it is taken away. What is broad is a rug, and as good as any floor.
    func oddities(_ have: Grid<Bool>, _ broad: Grid<Colour>, _ kind: Grid<UInt8>) -> Grid<Bool> {
        let w = have.w, h = have.h, out = Grid<Bool>(w, h, false), stained = Grid<Bool>(w, h, false), kinds = Set((0..<kind.count).filter { have.at[$0] }.map { kind.at[$0] }), hw = (w + 3) / 4, hh = (h + 3) / 4
        for k in kinds {
            let sum = Grid<Colour>(hw, hh, .zero)
            for y in 0..<h { for x in 0..<w where have.at[y * w + x] && kind.at[y * w + x] == k { var l = S.ln(broad.at[y * w + x]); l.w = 1; sum.at[y / 4 * hw + x / 4] += l } }
            let round = S.blur(sum, 3)
            for y in 0..<h { for x in 0..<w where have.at[y * w + x] && kind.at[y * w + x] == k {
                let r = S.soft(round, (Float(x) + 0.5) / 4 - 0.5, (Float(y) + 0.5) / 4 - 0.5)
                if r.w > 0 { var m = r / r.w; m.w = 0; if S.apart(S.ln(broad.at[y * w + x]), m) > 0.5 { out.at[y * w + x] = true } }
            } }
        }
        // Only clean boards are copied: none with a shine, a deep shadow or a thing on them.
        if let ground { for i in 0..<out.count where have.at[i] && Int(kind.at[i]) > ground.rugs.count { if let m = floorMain[kind.at[i]] { let f = S.haze(broad.at[i], over: m); if f.k < 0.5 || f.k > 1.6 || f.s > 40 || f.off > 16 { stained.at[i] = true } } } }
        let deep = S.away(w, h) { !out.at[$0] }, broadly = S.away(w, h) { deep.at[$0] > 5 }
        for i in 0..<out.count where out.at[i] && broadly.at[i] < 7 { out.at[i] = false }
        if let ground { for i in 0..<out.count where have.at[i] && Int(kind.at[i]) > ground.rugs.count && ground.pieces.at[i] == 255 { out.at[i] = true } }
        let (of, sizes) = S.pieces(w, h) { out.at[$0] ? 1 : 0 }
        var cut = [Int](repeating: 0, count: sizes.count), edge = cut
        for y in 0..<h { for x in 0..<w where of.at[y * w + x] > 0 { let i = y * w + x, n = Int(of.at[i]); for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < w), (i - w, y > 0), (i + w, y + 1 < h)] where ok && of.at[j] == 0 { edge[n] += 1; if !have.at[j] { cut[n] += 1 } } } }
        // Where a hand's breadth and more is stained, the boards are not worth keeping: clean ones are laid there.
        let much = Grid<SIMD2<Float>>(w, h, .zero)
        for i in 0..<out.count where have.at[i] { much.at[i] = SIMD2(stained.at[i] ? 1 : 0, 1) }
        let broad = S.blur(much, 5)
        for i in 0..<out.count where have.at[i] && broad.at[i].x > broad.at[i].y * 0.42 && Int(kind.at[i]) > (ground?.rugs.count ?? 0) { have.at[i] = false }
        // The feet of a chair or a table are seen beside the place where it stands. They belong to it and not to the floor.
        let feet = Grid<Bool>(w, h, false), stand = boxes.filter { ($0.isSeat || $0.isTable) && $0.middle.y - $0.half.y < 0.3 }, sheet = sheets[0]
        S.each(h, atOnce: 8) { y in for x in 0..<w { let p = sheet.corner + sheet.across * ((Float(x) + 0.5) * S.step) + sheet.down * ((Float(y) + 0.5) * S.step); feet.at[y * w + x] = stand.contains { let o = simd_abs($0.own(p)); return o.x < $0.half.x + 0.3 && o.z < $0.half.z + 0.3 } } }
        var foot = [Int](repeating: 0, count: sizes.count)
        for i in 0..<out.count where of.at[i] > 0 && feet.at[i] { foot[Int(of.at[i])] += 1 }
        // And so it is with anything of which only a part was seen, together with the stains round it.
        let (whole, areas) = S.pieces(w, h) { out.at[$0] || stained.at[$0] ? 1 : 0 }
        var torn = [Int](repeating: 0, count: areas.count), rim = torn
        for y in 0..<h { for x in 0..<w where whole.at[y * w + x] > 0 { let i = y * w + x, n = Int(whole.at[i]); for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < w), (i - w, y > 0), (i + w, y + 1 < h)] where ok && whole.at[j] == 0 { rim[n] += 1; if !have.at[j] { torn[n] += 1 } } } }
        // Where many such spots are, they are the pattern of a rug.
        var spots = [SIMD2<Float>](repeating: .zero, count: 256)
        for i in 0..<out.count where have.at[i] { spots[Int(kind.at[i])] += SIMD2(out.at[i] ? 1 : 0, 1) }
        let patterned = spots.map { $0.x > $0.y * 0.05 }
        let near = S.away(w, h) {
            let n = Int(of.at[$0]), m = Int(whole.at[$0]), plain = !patterned[Int(kind.at[$0])] || Int(kind.at[$0]) > (ground?.rugs.count ?? 0)
            return n > 0 && (cut[n] * 6 > edge[n] && sizes[n] < 400 || plain && foot[n] * 2 > sizes[n] && sizes[n] < 1500) || plain && m > 0 && torn[m] * 5 > rim[m] && areas[m] < 900
        }, round = S.away(w, h) { out.at[$0] }, stain = S.away(w, h) { stained.at[$0] }
        for i in 0..<out.count { if near.at[i] < 1.6 { have.at[i] = false }; out.at[i] = round.at[i] < 2.2 || stain.at[i] < 1.2 }
        return out
    }

    /// The real colour of every thing: the one most of its dots have, and of its top where that is another.
    func things() -> [S.Answer.Thing] {
        var side = [[Colour]](repeating: [], count: boxes.count), top = side
        for (e, eye) in eyes.enumerated() {
            let up = Colour(gain[eye.index], 0) + S.answer(lampOf[eye.index])
            for s in saw[e]?.specks ?? [] { let c = S.ln(Colour(s.c)) + up; if s.top { top[Int(s.box)].append(c) } else { side[Int(s.box)].append(c) } }
        }
        return boxes.indices.map { k in
            let a = S.main(side[k], within: 0.17), b = top[k].count > 60 ? S.main(top[k], within: 0.17) : nil, c = a ?? b
            func shown(_ c: Colour) -> String { S.css(S.ex(S.whiter(c - Colour(repeating: max(0, max(c.x, c.y, c.z) - S.white))))) }
            var other: String?
            if let a, let b { let d = simd_abs(a - b); if max(d.x, d.y, d.z) > 0.12 { other = shown(b) } }
            return S.Answer.Thing(id: boxes[k].id, color: c.map(shown), top: other)
        }
    }
}
