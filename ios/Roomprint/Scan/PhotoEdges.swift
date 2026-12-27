import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import simd

/// Measures doors, windows, open doorways and kitchen appliances from the photos of a scan.
///
/// The scanner knows a door to about 5 cm and its height to 10 or 15. The photos are far finer: at two metres one pixel
/// is 2 mm. What it takes to measure with them:
///   1. Where was each photo really taken from? The phone is about 1 cm and 0.1 degrees off, and its lens bends the picture a
///      little. A few thousand small details seen from several places put both right (Matcher, settle).
///   2. Round each door, every photo is straightened out on the wall and searched for straight edges (band, traces).
///   3. An edge is a line in the room: photos from different sides line up on it at one depth only (lines, Joint).
///   4. A dozen lines run beside each other there: leaf, gap, stop, jamb, casing. All of them together say which place is
///      the side, and how sure that is (Pattern, Work.finish). When it is not sure enough, nothing is claimed.
/// A door, window or open doorway is measured between the jambs at the wall's face, an appliance across its front.
/// The ± holds the truth at least 95 times in 100 in made-up rooms whose true sizes are known (tests/edges.test.sh).
/// Runs the same on the phone and on the Mac (tools/edges.swift).
enum PhotoEdges {
    /// Goes up when the figures can come out differently, so that scans are measured again.
    static let version = 1

    enum Failure: LocalizedError {
        case unreadable, noDepth, cancelled
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The scan could not be read."
            case .noDepth: return "The scan has no depth maps to measure with."
            case .cancelled: return "Stopped."
            }
        }
    }
}

// MARK: - What to measure (made by roomprint-core.js)

extension PhotoEdges {
    struct Job: Decodable {
        struct Depth: Decodable { var file: String, sure: String?, size: [Int], offset: [Double] }
        /// `k`: focal lengths and middle, for the sensor's picture of `size`. `m`: camera to room, column by column.
        struct Photo: Decodable { var file: String, size: [Double], k: [Double], m: [Double], group: Int, depth: Depth? }
        struct Opening: Decodable { var id: String, kind: String, center: [Double], yaw: Double, width: Double, height: Double }
        struct Box: Decodable { var id: String, kind: String, center: [Double], yaw: Double, size: [Double] }
        var version: Int, device: String
        var photos: [Photo], openings: [Opening], boxes: [Box]
    }
}

// MARK: - Pictures

extension PhotoEdges {
    /// A grey picture, one number a pixel. A class, so the big buffer is freed the moment it is let go.
    final class Gray {
        let width: Int, height: Int
        let p: UnsafeMutablePointer<Float>
        init(width: Int, height: Int) {
            self.width = width; self.height = height
            p = .allocate(capacity: width * height)
            p.initialize(repeating: 0, count: width * height)
        }
        deinit { p.deallocate() }

        /// The brightness between four pixels; the caller keeps x and y inside.
        @inline(__always) func at(_ x: Float, _ y: Float) -> Float {
            let i = Int(x), j = Int(y), fx = x - Float(i), fy = y - Float(j), q = p + (j * width + i)
            let a = q[0] + (q[1] - q[0]) * fx, b = q[width] + (q[width + 1] - q[width]) * fx
            return a + (b - a) * fy
        }

        /// Half the size, smoothed first so fine texture does not turn into false patterns.
        func halved() -> Gray {
            let w = width / 2, h = height / 2, out = Gray(width: w, height: h)
            // 1 4 6 4 1 both ways, at every second pixel.
            let rows = UnsafeMutablePointer<Float>.allocate(capacity: w * height); defer { rows.deallocate() }
            for y in 0..<height {
                let s = p + y * width, d = rows + y * w
                for x in 0..<w {
                    let c = 2 * x, a = max(0, c - 2), b = max(0, c - 1), e = min(width - 1, c + 1), f = min(width - 1, c + 2)
                    d[x] = (s[a] + s[f] + 4 * (s[b] + s[e]) + 6 * s[c]) * 0.0625
                }
            }
            for y in 0..<h {
                let c = 2 * y, r0 = rows + max(0, c - 2) * w, r1 = rows + max(0, c - 1) * w, r2 = rows + c * w
                let r3 = rows + min(height - 1, c + 1) * w, r4 = rows + min(height - 1, c + 2) * w, d = out.p + y * w
                for x in 0..<w { d[x] = (r0[x] + r4[x] + 4 * (r1[x] + r3[x]) + 6 * r2[x]) * 0.0625 }
            }
            return out
        }
    }

    /// One photo from the scan folder as a grey picture.
    static func gray(_ url: URL) -> Gray? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let w = image.width, h = image.height
        guard w > 200, h > 200, w * h < 40_000_000 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let out = Gray(width: w, height: h)
        vDSP_vfltu8(bytes, 1, out.p, 1, vDSP_Length(w * h))
        return out
    }

    /// A photo's depth map: metres straight ahead of the camera, 0 where it was not sure.
    struct DepthMap {
        var width: Int, height: Int, metres: [Float]
        static func read(_ folder: URL, _ d: Job.Depth) -> DepthMap? {
            guard d.size.count == 2, let data = try? Data(contentsOf: folder.appendingPathComponent(d.file)) else { return nil }
            let w = d.size[0], h = d.size[1], n = w * h
            guard n > 0, data.count >= n * 4 else { return nil }
            var m = [Float](repeating: 0, count: n)
            _ = m.withUnsafeMutableBytes { data.copyBytes(to: $0, count: n * 4) }
            if let sure = d.sure, let c = try? Data(contentsOf: folder.appendingPathComponent(sure)), c.count >= n {
                c.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in for i in 0..<n where raw[i] < 2 { m[i] = 0 } }
            }
            for i in 0..<n where !(m[i] > 0.15 && m[i] < 12) { m[i] = 0 }
            return DepthMap(width: w, height: h, metres: m)
        }
    }
}

// MARK: - Cameras

extension PhotoEdges {
    typealias V2 = SIMD2<Double>
    typealias V3 = SIMD3<Double>
    typealias M3 = simd_double3x3

    /// What the lens does to the picture beyond a pinhole, the same for every photo of a scan.
    struct Lens {
        /// Share the focal length is off, how far the centre is off (pixels), and how the picture bends outwards.
        var focal = 0.0, x = 0.0, y = 0.0, bend1 = 0.0, bend2 = 0.0
        static func known(_ device: String) -> (lens: Lens, sure: [Double]) {
            // Found with this file on two scans by an iPhone 17 Pro, which agreed to a thousandth of the picture.
            if device == "iPhone18,1" { return (Lens(focal: 0.0078, x: 0.5, y: 1, bend1: 0.066, bend2: -0.092), [0.003, 3, 3, 0.02, 0.03]) }
            return (Lens(), [0.012, 8, 8, 0.08, 0.12])
        }
        @inline(__always) func stretch(_ r2: Double) -> Double { 1 + r2 * (bend1 + r2 * bend2) }
    }

    /// Where one photo was taken from, for the picture as it is saved (held upright, x right, y down).
    struct Camera {
        /// Columns: the picture's right, down and forward, in the room. And the camera's place.
        var r: M3, t: V3
        var fx: Double, fy: Double, cx: Double, cy: Double
        /// Room -> pixel, with how far ahead it is. Nil behind the camera or far outside the picture.
        @inline(__always) func pixel(_ p: V3, _ lens: Lens) -> (x: Double, y: Double, z: Double)? {
            let d = p - t, z = simd_dot(d, r.columns.2)
            guard z > 0.05 else { return nil }
            let x = simd_dot(d, r.columns.0) / z, y = simd_dot(d, r.columns.1) / z, r2 = x * x + y * y
            guard r2 < 1.4 else { return nil }
            let s = lens.stretch(r2) * (1 + lens.focal)
            return (fx * x * s + cx + lens.x, fy * y * s + cy + lens.y, z)
        }
        /// Pixel -> the direction it looks in, one metre ahead of the camera (not unit length).
        @inline(__always) func ray(_ px: Double, _ py: Double, _ lens: Lens) -> V3 {
            let a = (px - cx - lens.x) / (fx * (1 + lens.focal)), b = (py - cy - lens.y) / (fy * (1 + lens.focal))
            var x = a, y = b
            for _ in 0..<6 { let s = lens.stretch(x * x + y * y); x = a / s; y = b / s }
            return r.columns.0 * x + r.columns.1 * y + r.columns.2
        }
    }

    /// A photo of the scan as this file works with it.
    struct Shot {
        var index: Int, camera: Camera, start: Camera
        var scale: Double          // saved pixels for one of the sensor's
        var sensor: V2             // the sensor picture's size
        var depth: Job.Depth?, group: Int

        init?(_ p: Job.Photo, index: Int, long: Double) {
            guard p.size.count == 2, p.k.count == 4, p.m.count == 16, p.k[0] > 0, p.k[1] > 0 else { return nil }
            let s = long / max(p.size[0], p.size[1])
            // The sensor's picture is turned a quarter clockwise when it is saved: its "up" becomes the
            // saved picture's right, its "right" becomes down.
            let right = V3(p.m[4], p.m[5], p.m[6]), down = V3(p.m[0], p.m[1], p.m[2]), ahead = -V3(p.m[8], p.m[9], p.m[10])
            camera = Camera(r: M3(simd_normalize(right), simd_normalize(down), simd_normalize(ahead)), t: V3(p.m[12], p.m[13], p.m[14]),
                            fx: s * p.k[1], fy: s * p.k[0], cx: s * (p.size[1] - p.k[3]), cy: s * p.k[2])
            start = camera; scale = s; sensor = V2(p.size[0], p.size[1])
            self.index = index; depth = p.depth; group = p.group
        }
        /// Where a saved pixel lies on the depth map, counted in its pixels from the middle of the first one.
        @inline(__always) func onDepth(_ x: Double, _ y: Double, _ d: DepthMap) -> V2 {
            let off = depth?.offset ?? [0, 0]
            return V2(y / scale * Double(d.width) / sensor.x - 0.5 - off[0], (sensor.y - x / scale) * Double(d.height) / sensor.y - 0.5 - off[1])
        }
        /// And back: the saved pixel a depth map's pixel belongs to.
        @inline(__always) func offDepth(_ u: Double, _ v: Double, _ d: DepthMap) -> V2 {
            let off = depth?.offset ?? [0, 0]
            return V2((sensor.y - (v + 0.5 + off[1]) * sensor.y / Double(d.height)) * scale, (u + 0.5 + off[0]) * sensor.x / Double(d.width) * scale)
        }
    }
}

// MARK: - The same details seen from several places

extension PhotoEdges {
    /// A small spot with texture in both directions, seen in one photo, that others can be searched for.
    struct Detail {
        var shot: Int32, x: Double, y: Double          // where in the saved picture
        var depth: Double                              // metres ahead, from the depth map
        var alongX: V3, alongY: V3                     // how the surface runs, a pixel right and a pixel down (room directions)
        var patch: Int                                 // where its little pictures start
    }
    /// One sighting of a detail in a photo.
    struct Sighting { var detail: Int32, shot: Int32, x: Double, y: Double, depth: Double }

    static let patchSide = 23, levels = 3, tile = 11   // little pictures kept / compared
    static let earlier = 32         // at most so many earlier photos are compared with a new one, beside the three just before it

    final class Matcher {
        let shots: [Shot], lens: Lens
        var cameras: [Camera]
        var details: [Detail] = [], first: [Int] = []   // details, and where each photo's begin
        var found: [Sighting] = []
        private var patches: [UInt8] = []

        init(shots: [Shot], lens: Lens) {
            self.shots = shots; self.lens = lens
            cameras = shots.map(\.camera)
            first = [Int](repeating: 0, count: shots.count + 1)
        }

        /// Takes the next photo (they must come in order): finds its details, then looks for those of earlier photos in it.
        func add(_ j: Int, _ full: Gray, _ depth: DepthMap?) {
            first[j] = details.count
            defer { first[j + 1] = details.count }
            let half = full.halved(), quarter = half.halved(), pyramid = [full, half, quarter]
            if j > 0, shots[j].group >= 0 {
                // Where the phone thinks it moved since the last photo, starting from where that one really was.
                if shots[j - 1].group == shots[j].group {
                    let a = shots[j - 1].start, b = shots[j].start, c = cameras[j - 1], turn = c.r * a.r.transpose
                    cameras[j].r = turn * b.r; cameras[j].t = c.t + turn * (b.t - a.t)
                }
                look(j, pyramid, depth)
            }
            guard shots[j].group >= 0, let depth else { return }
            pick(j, pyramid, depth)
        }

        // MARK: finding details

        private func pick(_ j: Int, _ pyramid: [Gray], _ depth: DepthMap) {
            let g = pyramid[1], w = g.width, h = g.height, n = w * h
            var xx = [Float](repeating: 0, count: n), yy = xx, xy = xx, score = xx
            xx.withUnsafeMutableBufferPointer { xx in yy.withUnsafeMutableBufferPointer { yy in xy.withUnsafeMutableBufferPointer { xy in
                for y in 1..<(h - 1) {
                    let a = g.p + (y - 1) * w, b = g.p + y * w, c = g.p + (y + 1) * w
                    for x in 1..<(w - 1) {
                        let gx = ((a[x + 1] - a[x - 1]) + 2 * (b[x + 1] - b[x - 1]) + (c[x + 1] - c[x - 1])) * 0.125
                        let gy = ((c[x - 1] - a[x - 1]) + 2 * (c[x] - a[x]) + (c[x + 1] - a[x + 1])) * 0.125
                        xx[y * w + x] = gx * gx; yy[y * w + x] = gy * gy; xy[y * w + x] = gx * gy
                    }
                }
            } } }
            PhotoEdges.smooth(&xx, w, h); PhotoEdges.smooth(&yy, w, h); PhotoEdges.smooth(&xy, w, h)
            for i in 0..<n {
                let m = (xx[i] + yy[i]) * 0.5, d = (xx[i] - yy[i]) * 0.5
                score[i] = m - (d * d + xy[i] * xy[i]).squareRoot()
            }
            // The best few in each patch of the picture, so they are spread over all of it.
            let cell = 36, edge = 13, across = w / cell + 1, down = h / cell + 1, keep = 3
            var best = [(score: Float, x: Int, y: Int)](repeating: (0, 0, 0), count: across * down * keep)
            for y in edge..<(h - edge) {
                for x in edge..<(w - edge) {
                    let s = score[y * w + x]
                    guard s > 1.2 else { continue }
                    var top = true
                    scan: for b in -3...3 { for a in -3...3 where (a != 0 || b != 0) && score[(y + b) * w + x + a] > s { top = false; break scan } }
                    guard top else { continue }
                    let c = ((y / cell) * across + x / cell) * keep
                    var k = keep - 1
                    guard s > best[c + k].score else { continue }
                    while k > 0, best[c + k - 1].score < s { best[c + k] = best[c + k - 1]; k -= 1 }
                    best[c + k] = (s, x, y)
                }
            }
            let shot = shots[j], camera = cameras[j]
            for b in best where b.score > 0 {
                let px = Double(2 * b.x) + 0.5, py = Double(2 * b.y) + 0.5
                guard let d = PhotoEdges.flat(depth, shot, px, py) else { continue }
                // The surface a pixel to the right and a pixel down, as steps in the room.
                func point(_ x: Double, _ y: Double) -> V3 { camera.ray(x, y, lens) * (d.metres + d.right * (x - px) + d.down * (y - py)) }
                let here = point(px, py), start = patches.count
                details.append(Detail(shot: Int32(j), x: px, y: py, depth: d.metres, alongX: (point(px + 4, py) - here) / 4, alongY: (point(px, py + 4) - here) / 4, patch: start))
                let r = PhotoEdges.patchSide / 2
                for l in 0..<PhotoEdges.levels {
                    let q = pyramid[l], cx = (2 * b.x) >> l, cy = (2 * b.y) >> l
                    for yy in (cy - r)...(cy + r) {
                        let row = max(0, min(q.height - 1, yy)) * q.width
                        for xx in (cx - r)...(cx + r) { patches.append(UInt8(max(0, min(255, q.p[row + max(0, min(q.width - 1, xx))] + 0.5)))) }
                    }
                }
            }
        }

        // MARK: finding them again

        private func look(_ j: Int, _ pyramid: [Gray], _ depth: DepthMap?) {
            // The photo may be back where an earlier one was taken. There are then two guesses of where it is: from
            // the photo just before it, and from the phone's own path since that earlier photo.
            func guess(_ i: Int) -> Camera {
                guard shots[i].group == shots[j].group else { return cameras[j] }
                var c = cameras[j]; let turn = cameras[i].r * shots[i].start.r.transpose
                c.r = turn * shots[j].start.r; c.t = cameras[i].t + turn * (shots[j].start.t - shots[i].start.t)
                return c
            }
            func share(_ i: Int, _ to: Camera) -> Double {
                var seen = 0, n = 0
                for a in stride(from: first[i], to: first[i + 1], by: 3) { n += 1; if predict(details[a], cameras[i], to, pyramid[0]) != nil { seen += 1 } }
                return seen >= 3 ? Double(seen) / Double(n) : 0
            }
            var mine: [Sighting] = [], near: [Int] = [], old: [(i: Int, path: Camera, shared: Double)] = []
            for i in stride(from: j - 1, through: 0, by: -1) where shots[i].group >= 0 && first[i + 1] - first[i] >= 8 {
                guard simd_dot(cameras[i].r.columns.2, cameras[j].r.columns.2) > 0.6 else { continue }
                if near.count < 3, j - i < 12 { if share(i, cameras[j]) > 0.1 { near.append(i) } } else { let path = guess(i); let shared = max(share(i, cameras[j]), share(i, path)); if shared > 0.12 { old.append((i, path, shared)) } }
            }
            // In a long walk to and fro a photo overlaps with dozens of earlier ones. The ones it shares most with say it all.
            if old.count > PhotoEdges.earlier { old = Array(old.sorted { ($0.shared, $0.i) > ($1.shared, $1.i) }.prefix(PhotoEdges.earlier)) }
            for i in near { search(i, j, cameras[j], pyramid, reach: 9, &mine) }
            settle(j, mine)
            for o in old {
                var got: [Sighting] = []
                search(o.i, j, cameras[j], pyramid, reach: 7, &got)
                if let c = agree(got, cameras[j], least: 10) { mine += keep(got, c); continue }
                // Look further round, from both guesses, with a few details spread over the picture.
                var best: (camera: Camera, count: Int)?
                for start in [o.path, cameras[j]] {
                    got = []; search(o.i, j, start, pyramid, reach: 15, &got, few: 60)
                    if let c = agree(got, start, least: 9) { let n = keep(got, c).count; if n > (best?.count ?? 0) { best = (c, n) } }
                }
                if let best {
                    got = []; search(o.i, j, best.camera, pyramid, reach: 4, &got)
                    if let c = agree(got, best.camera, least: 12) { mine += keep(got, c) }
                }
            }
            settle(j, mine)
            if let depth { for k in mine.indices { mine[k].depth = PhotoEdges.flat(depth, shots[j], mine[k].x, mine[k].y)?.metres ?? 0 } }
            found += mine
        }

        private func off(_ s: Sighting, _ c: Camera) -> Double {
            let d = details[Int(s.detail)], from = cameras[Int(d.shot)]
            guard let q = c.pixel(from.t + from.ray(d.x, d.y, lens) * d.depth, lens) else { return 1e9 }
            return ((q.x - s.x) * (q.x - s.x) + (q.y - s.y) * (q.y - s.y)).squareRoot()
        }
        private func keep(_ seen: [Sighting], _ c: Camera) -> [Sighting] { seen.filter { off($0, c) < 9 } }
        /// One place for the camera that most of the found details agree on, or nil: look-alikes point every which way.
        private func agree(_ seen: [Sighting], _ start: Camera, least: Int) -> Camera? {
            guard seen.count >= least else { return nil }
            var cam = start
            for cut in [90.0, 60, 40, 25, 15, 9, 9] { cam = nudged(cam, seen, cut: cut, start: start, move: 0.25, turn: 0.05) }
            let fit = seen.filter { off($0, cam) < 9 }.count
            return fit >= least && fit * 5 >= seen.count * 3 ? cam : nil
        }

        private struct Guess { var x: Double, y: Double, a: Float, b: Float, c: Float, d: Float }
        /// Where a detail of one photo should be in another, and how its little picture is turned and stretched there.
        @inline(__always) private func predict(_ d: Detail, _ from: Camera, _ to: Camera, _ full: Gray) -> Guess? {
            let p = from.t + from.ray(d.x, d.y, lens) * d.depth
            guard let q = to.pixel(p, lens), q.x > 24, q.y > 24, q.x < Double(full.width) - 24, q.y < Double(full.height) - 24 else { return nil }
            let ratio = d.depth / q.z
            guard ratio > 0.55, ratio < 1.8, let u = to.pixel(p + d.alongX * 4, lens), let v = to.pixel(p + d.alongY * 4, lens) else { return nil }
            let a = (u.x - q.x) / 4, c = (u.y - q.y) / 4, b = (v.x - q.x) / 4, e = (v.y - q.y) / 4, det = a * e - b * c
            guard det > 0.2, det < 5 else { return nil }
            return Guess(x: q.x, y: q.y, a: Float(e / det), b: Float(-b / det), c: Float(-c / det), d: Float(a / det))
        }

        private func search(_ i: Int, _ j: Int, _ to: Camera, _ pyramid: [Gray], reach: Int, _ out: inout [Sighting], few: Int = .max) {
            let tile = PhotoEdges.tile, side = PhotoEdges.patchSide, area = side * side
            var tpl = [Float](repeating: 0, count: tile * tile)
            for a in stride(from: first[i], to: first[i + 1], by: max(1, (first[i + 1] - first[i]) / few)) {
                let d = details[a]
                guard let g = predict(d, cameras[i], to, pyramid[0]) else { continue }
                var x = g.x - 0.5, y = g.y - 0.5, ok = true, score: Float = 0
                patches.withUnsafeBufferPointer { patches in
                    for l in stride(from: PhotoEdges.levels - 1, through: 0, by: -1) {
                        let s = Double(1 << l), strength = PhotoEdges.warp(patches.baseAddress! + d.patch + l * area, side, g.a, g.b, g.c, g.d, tile, &tpl)
                        guard strength > 12, let hit = PhotoEdges.best(pyramid[l], tpl, tile, Float(x / s), Float(y / s), l == 2 ? reach : 3, alone: l == 2),
                              hit.score > (l == 0 ? 0.72 : 0.75) else { ok = false; return }
                        x = Double(hit.x) * s; y = Double(hit.y) * s; score = hit.score
                    }
                }
                guard ok, score > 0.75 else { continue }
                out.append(Sighting(detail: Int32(a), shot: Int32(j), x: x + 0.5, y: y + 0.5, depth: 0))
            }
        }

        /// Moves one photo to where the details it shares with earlier ones say it was.
        private func settle(_ j: Int, _ seen: [Sighting]) {
            guard seen.count >= 12 else { return }
            let start = cameras[j]; var cam = start
            for round in 0..<8 {
                let was = cam.t
                cam = nudged(cam, seen, cut: round < 3 ? 40 : 6, start: start, move: 0.01, turn: 0.0035)   // a little trust in the phone itself
                if simd_distance(was, cam.t) < 1e-5 { break }
            }
            if simd_length(cam.t - start.t) < 0.4 { cameras[j] = cam }
        }
        /// One step towards the place that puts the details where they were found.
        private func nudged(_ cam: Camera, _ seen: [Sighting], cut: Double, start: Camera, move: Double, turn: Double) -> Camera {
            var h = [SIMD8<Double>](repeating: .zero, count: 6), b = SIMD8<Double>.zero
            for s in seen {
                let d = details[Int(s.detail)], from = cameras[Int(d.shot)]
                guard let e = PhotoEdges.slopes(cam, lens, from.t + from.ray(d.x, d.y, lens) * d.depth) else { continue }
                let rx = e.x - s.x, ry = e.y - s.y, r = (rx * rx + ry * ry).squareRoot()
                guard r < cut else { continue }
                let w = r < 1.5 ? 1 : 1.5 / r, jx = e.jx * w, jy = e.jy * w
                b += jx * rx + jy * ry
                for a in 0..<6 { h[a] += jx * e.jx[a] + jy * e.jy[a] }
            }
            let t = PhotoEdges.turned(from: start.r, to: cam.r), m = cam.t - start.t
            for a in 0..<3 {
                h[a][a] += 1 / (turn * turn); b[a] += t[a] / (turn * turn)
                h[a + 3][a + 3] += 1 / (move * move); b[a + 3] += m[a] / (move * move)
            }
            guard let d = PhotoEdges.solve6(h, b) else { return cam }
            var out = cam
            out.r = PhotoEdges.rotation(V3(-d[0], -d[1], -d[2])) * cam.r; out.t -= V3(d[3], d[4], d[5])
            return out
        }
    }

    // MARK: small tools for the above

    /// Smooths in place with 1 4 6 4 1 both ways.
    static func smooth(_ a: inout [Float], _ w: Int, _ h: Int) {
        var t = [Float](repeating: 0, count: w * h)
        a.withUnsafeMutableBufferPointer { a in t.withUnsafeMutableBufferPointer { t in
            for y in 0..<h { let s = a.baseAddress! + y * w, d = t.baseAddress! + y * w
                for x in 2..<(w - 2) { d[x] = (s[x - 2] + s[x + 2] + 4 * (s[x - 1] + s[x + 1]) + 6 * s[x]) * 0.0625 } }
            for y in 2..<(h - 2) {
                let r0 = t.baseAddress! + (y - 2) * w, r1 = r0 + w, r2 = r1 + w, r3 = r2 + w, r4 = r3 + w, d = a.baseAddress! + y * w
                for x in 0..<w { d[x] = (r0[x] + r4[x] + 4 * (r1[x] + r3[x]) + 6 * r2[x]) * 0.0625 }
            }
        } }
    }

    /// The depth at a saved pixel when the surface around it is one flat piece, and how it changes a pixel to the right and down.
    static func flat(_ d: DepthMap, _ shot: Shot, _ x: Double, _ y: Double) -> (metres: Double, right: Double, down: Double)? {
        let at = shot.onDepth(x, y, d), i = Int(at.x.rounded()), j = Int(at.y.rounded())
        guard at.x > 3, at.y > 3, at.x < Double(d.width - 4), at.y < Double(d.height - 4) else { return nil }
        var v = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0), k = 0, sum = 0.0
        withUnsafeMutableBytes(of: &v) { raw in
            let v = raw.bindMemory(to: Double.self)
            for a in [-2, 0, 2] { for b in [-2, 0, 2] { v[k] = Double(d.metres[(j + b) * d.width + i + a]); if v[k] == 0 { sum = -1e9 }; sum += v[k]; k += 1 } }
        }
        guard sum > 0 else { return nil }
        let m = sum / 9, gu = (v.6 + v.7 + v.8 - v.0 - v.1 - v.2) / 12, gv = (v.2 + v.5 + v.8 - v.0 - v.3 - v.6) / 12
        guard m > 0.3, m < 6 else { return nil }
        var worst = 0.0; k = 0
        withUnsafeBytes(of: &v) { raw in
            let v = raw.bindMemory(to: Double.self)
            for a in [-2.0, 0, 2] { for b in [-2.0, 0, 2] { worst = max(worst, abs(v[k] - m - gu * a - gv * b)); k += 1 } }
        }
        guard worst < 0.012 * m else { return nil }
        let metres = m + gu * (at.x - Double(i)) + gv * (at.y - Double(j))
        return (metres, -gv * Double(d.height) / shot.sensor.y / shot.scale, gu * Double(d.width) / shot.sensor.x / shot.scale)
    }

    /// The kept little picture as it should look in the other photo, with its middle brightness taken off. Returns its strength.
    static func warp(_ p: UnsafePointer<UInt8>, _ side: Int, _ a: Float, _ b: Float, _ c: Float, _ d: Float, _ tile: Int, _ out: inout [Float]) -> Float {
        let r = tile / 2, mid = Float(side / 2), most = Float(side) - 1.001
        var sum: Float = 0, k = 0
        for y in -r...r { for x in -r...r {
            let u = mid + a * Float(x) + b * Float(y), v = mid + c * Float(x) + d * Float(y)
            guard u >= 0, v >= 0, u < most, v < most else { return -1 }
            let i = Int(u), j = Int(v), fx = u - Float(i), fy = v - Float(j), q = p + j * side + i
            let t0 = Float(q[0]) + (Float(q[1]) - Float(q[0])) * fx, t1 = Float(q[side]) + (Float(q[side + 1]) - Float(q[side])) * fx
            let s = t0 + (t1 - t0) * fy
            out[k] = s; sum += s; k += 1
        } }
        let m = sum / Float(tile * tile); var e: Float = 0
        for i in 0..<(tile * tile) { out[i] -= m; e += out[i] * out[i] }
        e = e.squareRoot()
        if e > 0 { for i in 0..<(tile * tile) { out[i] /= e } }
        return e
    }

    /// The place near (x, y) that looks most like the little picture, to a fraction of a pixel.
    static func best(_ g: Gray, _ tpl: [Float], _ tile: Int, _ x: Float, _ y: Float, _ reach: Int, alone: Bool) -> (score: Float, x: Float, y: Float)? {
        let r = tile / 2, x0 = Int(x.rounded()) - reach - r, y0 = Int(y.rounded()) - reach - r, span = 2 * reach + 1, n = Float(tile * tile), wide = span + tile - 1
        guard x0 >= 0, y0 >= 0, x0 + wide <= g.width, y0 + wide <= g.height else { return nil }
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: span * span + 3 * span) { mem -> (score: Float, x: Float, y: Float)? in
            let score = mem.baseAddress!, cross = score + span * span, sum = cross + span, square = sum + span
            return tpl.withUnsafeBufferPointer { tpl -> (score: Float, x: Float, y: Float)? in
                var top: Float = -2, bx = 0, by = 0
                for dy in 0..<span {
                    for k in 0..<span { cross[k] = 0; sum[k] = 0; square[k] = 0 }
                    for b in 0..<tile {
                        let row = g.p + (y0 + dy + b) * g.width + x0
                        for a in 0..<tile {
                            let t = tpl[b * tile + a], q = row + a
                            for k in 0..<span { let v = q[k]; cross[k] += t * v; sum[k] += v; square[k] += v * v }
                        }
                    }
                    for k in 0..<span {
                        let v = square[k] - sum[k] * sum[k] / n, s = v > 1 ? cross[k] / v.squareRoot() : -2
                        score[dy * span + k] = s
                        if s > top { top = s; bx = k; by = dy }
                    }
                }
                guard bx > 0, by > 0, bx < span - 1, by < span - 1 else { return nil }
                if alone {   // nothing else nearby may look nearly as much like it
                    for dy in 0..<span { for dx in 0..<span where (abs(dy - by) > 2 || abs(dx - bx) > 2) && score[dy * span + dx] > top - 0.04 { return nil } }
                }
                let c = score[by * span + bx], l = score[by * span + bx - 1], rr = score[by * span + bx + 1], u = score[(by - 1) * span + bx], d = score[(by + 1) * span + bx]
                let ex = l - 2 * c + rr, ey = u - 2 * c + d
                let ox = ex < 0 ? 0.5 * (l - rr) / ex : 0, oy = ey < 0 ? 0.5 * (u - d) / ey : 0
                return (top, Float(x0 + r + bx) + max(-0.5, min(0.5, ox)), Float(y0 + r + by) + max(-0.5, min(0.5, oy)))
            }
        }
    }

    /// Turning by a small angle about an axis, as a matrix.
    static func rotation(_ w: V3) -> M3 {
        let a = simd_length(w)
        guard a > 1e-12 else { return matrix_identity_double3x3 }
        return M3(simd_quatd(angle: a, axis: w / a))
    }
    /// The turn from one attitude to another, as an axis times its angle.
    static func turned(from a: M3, to b: M3) -> V3 {
        let m = b * a.transpose
        let v = V3(m[1][2] - m[2][1], m[2][0] - m[0][2], m[0][1] - m[1][0]) * 0.5, s = simd_length(v), c = (m[0][0] + m[1][1] + m[2][2] - 1) / 2
        return s < 1e-12 ? v : v * (atan2(s, c) / s)
    }

    /// Where a point of the room falls in a photo, and how that changes when the camera turns (first three) or moves (last three).
    static func slopesFull(_ c: Camera, _ lens: Lens, _ p: V3) -> (x: Double, y: Double, z: Double, px: V3, py: V3, qx: Double, qy: Double)? {
        let d = p - c.t, z = simd_dot(d, c.r.columns.2)
        guard z > 0.05 else { return nil }
        let x = simd_dot(d, c.r.columns.0) / z, y = simd_dot(d, c.r.columns.1) / z, r2 = x * x + y * y
        guard r2 < 1.4 else { return nil }
        let f = 1 + lens.focal, s = lens.stretch(r2), ds = 2 * (lens.bend1 + 2 * lens.bend2 * r2)
        // d(pixel)/d(x, y), then back to the room.
        let xx = c.fx * f * (s + x * x * ds), xy = c.fx * f * x * y * ds, yx = c.fy * f * x * y * ds, yy = c.fy * f * (s + y * y * ds)
        let ux = (c.r.columns.0 - c.r.columns.2 * x) / z, uy = (c.r.columns.1 - c.r.columns.2 * y) / z
        return (c.fx * f * x * s + c.cx + lens.x, c.fy * f * y * s + c.cy + lens.y, z, ux * xx + uy * xy, ux * yx + uy * yy, x, y)
    }
    /// The same as two rows of six: how the pixel moves when the camera turns about the room's axes, then when it moves along them.
    @inline(__always) static func slopes(_ c: Camera, _ lens: Lens, _ p: V3) -> (x: Double, y: Double, z: Double, jx: SIMD8<Double>, jy: SIMD8<Double>, px: V3, py: V3, qx: Double, qy: Double)? {
        guard let e = slopesFull(c, lens, p) else { return nil }
        let d = p - c.t, tx = simd_cross(e.px, d), ty = simd_cross(e.py, d)
        return (e.x, e.y, e.z, SIMD8(tx.x, tx.y, tx.z, -e.px.x, -e.px.y, -e.px.z, 0, 0), SIMD8(ty.x, ty.y, ty.z, -e.py.x, -e.py.y, -e.py.z, 0, 0), e.px, e.py, e.qx, e.qy)
    }

    /// Solves six equations.
    static func solve6(_ h: [SIMD8<Double>], _ b: SIMD8<Double>) -> [Double]? {
        var a = h, x = (0..<6).map { b[$0] }
        for i in 0..<6 {
            for j in 0...i {
                var s = a[i][j]
                for k in 0..<j { s -= a[i][k] * a[j][k] }
                if i == j { guard s > 1e-12 else { return nil }; a[i][i] = s.squareRoot() } else { a[i][j] = s / a[j][j] }
            }
        }
        for i in 0..<6 { for k in 0..<i { x[i] -= a[i][k] * x[k] }; x[i] /= a[i][i] }
        for i in stride(from: 5, through: 0, by: -1) { for k in (i + 1)..<6 { x[i] -= a[k][i] * x[k] }; x[i] /= a[i][i] }
        return x
    }
}

// MARK: - Where every photo was really taken from

extension PhotoEdges {
    /// Moves all photos a little, and bends the lens a little, until every detail lies where all the photos show it.
    struct Settling {
        var cameras: [Camera], lens: Lens
        var error: [Double] = []         // pixels, each sighting
        var perShot: [(count: Int, error: Double)] = []
        var sightings: [Sighting] = []   // with each detail's own first
        var points: [V3] = [], pointOf: [Int32] = []
        var floor: Double?               // the height most details on the ground lie at
    }

    static func settle(_ shots: [Shot], _ cameras: [Camera], _ lens: Lens, _ sure: [Double], _ details: [Detail], _ found: [Sighting], rounds: Int = 14) -> Settling {
        var out = Settling(cameras: cameras, lens: lens)
        // The sightings of each detail side by side, its own photo first.
        var count = [Int](repeating: 0, count: details.count)
        for s in found { count[Int(s.detail)] += 1 }
        var from = [Int](repeating: 0, count: details.count + 1), at = [Int](), point = [Int32](repeating: -1, count: details.count)
        for i in details.indices { from[i + 1] = from[i] + (count[i] > 0 ? count[i] + 1 : 0) }
        at = from
        var sights = [Sighting](repeating: Sighting(detail: 0, shot: 0, x: 0, y: 0, depth: 0), count: from[details.count])
        var points: [V3] = [], starts: [Int] = []
        for (i, d) in details.enumerated() where count[i] > 0 {
            point[i] = Int32(points.count); starts.append(from[i])
            let c = cameras[Int(d.shot)]
            points.append(c.t + c.ray(d.x, d.y, lens) * d.depth)
            sights[at[i]] = Sighting(detail: Int32(i), shot: d.shot, x: d.x, y: d.y, depth: d.depth); at[i] += 1
        }
        starts.append(sights.count)
        for s in found { let i = Int(s.detail); sights[at[i]] = s; at[i] += 1 }
        let n = shots.count, size = n * 6 + 5, m = points.count
        out.sightings = sights; out.pointOf = point
        // Too few details seen from two places to settle anything: none of them counts.
        guard m > 20 else {
            out.points = points
            out.error = [Double](repeating: 99, count: sights.count)
            out.perShot = [(count: Int, error: Double)](repeating: (0, 99), count: shots.count)
            return out
        }

        var h = [Double](repeating: 0, count: size * size), b = [Double](repeating: 0, count: size)
        var side = [(SIMD8<Double>, SIMD8<Double>, SIMD8<Double>)](repeating: (.zero, .zero, .zero), count: sights.count)
        var inverse = [M3](repeating: M3(), count: m), pull = [V3](repeating: .zero, count: m)
        var glass = [(V3, V3, V3, V3, V3)](repeating: (.zero, .zero, .zero, .zero, .zero), count: m)
        let px = 0.7
        // Details on level ground near the plan's floor: they all lie at one height, or nearly (a rug is thicker).
        var ground = [Bool](repeating: false, count: m)
        for (i, d) in details.enumerated() where point[i] >= 0 {
            let up = simd_normalize(simd_cross(d.alongX, d.alongY))
            ground[Int(point[i])] = abs(up.y) > 0.9 && abs(points[Int(point[i])].y) < 0.12
        }
        for round in 0..<rounds {
            let low = points.indices.filter { ground[$0] && abs(points[$0].y) < 0.12 }.map { points[$0].y }
            out.floor = low.count > 30 ? fullest(low, 0.02) : nil
            for i in h.indices { h[i] = 0 }
            for i in b.indices { b[i] = 0 }
            let soft = round < 4 ? 6.0 : 2.0, cut = round < 3 ? 120.0 : round < 5 ? 40.0 : 12.0
            h.withUnsafeMutableBufferPointer { hb in b.withUnsafeMutableBufferPointer { b in side.withUnsafeMutableBufferPointer { side in
                let h = hb.baseAddress!, g = n * 6
                for k in 0..<m {
                    let p = points[k], s0 = starts[k], s1 = starts[k + 1]
                    var pp = M3(diagonal: V3(repeating: 1e-2)), bp = V3.zero, gp = (V3.zero, V3.zero, V3.zero, V3.zero, V3.zero)
                    for i in s0..<s1 {
                        side[i] = (.zero, .zero, .zero)
                        let s = sights[i], c = Int(s.shot)
                        guard let e = slopes(out.cameras[c], out.lens, p) else { continue }
                        let rx = (e.x - s.x) / px, ry = (e.y - s.y) / px, r = (rx * rx + ry * ry).squareRoot()
                        guard r < cut else { continue }
                        let w = (r < soft ? 1 : soft / r) / (px * px), ex = e.x - s.x, ey = e.y - s.y
                        var jz = SIMD8<Double>.zero, pz = V3.zero, wz = 0.0, rz = 0.0
                        if s.depth > 0 {
                            let sd = 0.04 + 0.03 * s.depth, a = abs(e.z - s.depth) / sd
                            if a < 8 {
                                pz = out.cameras[c].r.columns.2; rz = e.z - s.depth; wz = (a < 2 ? 1 : 2 / a) / (sd * sd)
                                let t = simd_cross(pz, p - out.cameras[c].t); jz = SIMD8(t.x, t.y, t.z, -pz.x, -pz.y, -pz.z, 0, 0)
                            }
                        }
                        // the point's own part
                        let wx = e.px * w, wy = e.py * w, wd = pz * wz
                        pp.columns.0 += wx * e.px.x + wy * e.py.x + wd * pz.x
                        pp.columns.1 += wx * e.px.y + wy * e.py.y + wd * pz.y
                        pp.columns.2 += wx * e.px.z + wy * e.py.z + wd * pz.z
                        bp += wx * ex + wy * ey + wd * rz
                        // the photo's
                        let jx = e.jx * w, jy = e.jy * w, jd = jz * wz, v = jx * ex + jy * ey + jd * rz, o = c * 6
                        for a in 0..<6 {
                            b[o + a] += v[a]
                            let row = h + (o + a) * size + o, q = jx * e.jx[a] + jy * e.jy[a] + jd * jz[a]
                            for d in 0...a { row[d] += q[d] }
                        }
                        side[i] = (jx * e.px.x + jy * e.py.x + jd * pz.x, jx * e.px.y + jy * e.py.y + jd * pz.y, jx * e.px.z + jy * e.py.z + jd * pz.z)
                        // the lens's
                        let r2 = e.qx * e.qx + e.qy * e.qy, cam = out.cameras[c], st = out.lens.stretch(r2), f = 1 + out.lens.focal, ax = cam.fx * e.qx, ay = cam.fy * e.qy
                        let lx = (ax * st, 1.0, 0.0, ax * f * r2, ax * f * r2 * r2), ly = (ay * st, 0.0, 1.0, ay * f * r2, ay * f * r2 * r2)
                        withUnsafeBytes(of: lx) { lx in withUnsafeBytes(of: ly) { ly in withUnsafeMutableBytes(of: &gp) { gp in
                            let lx = lx.bindMemory(to: Double.self), ly = ly.bindMemory(to: Double.self), gp = gp.bindMemory(to: V3.self)
                            for a in 0..<5 {
                                b[g + a] += w * (lx[a] * ex + ly[a] * ey)
                                gp[a] += wx * lx[a] + wy * ly[a]
                                let row = h + (g + a) * size, q = jx * lx[a] + jy * ly[a]
                                for d in 0..<6 { row[o + d] += q[d] }
                                for d in 0...a { row[g + d] += w * (lx[a] * lx[d] + ly[a] * ly[d]) }
                            }
                        } } }
                    }
                    if ground[k], let floor = out.floor, round > 0 {
                        let e = p.y - floor, a = abs(e) / 0.006
                        if abs(e) < 0.05 { let w = (a < 1.5 ? 1 : 1.5 / a) / (0.006 * 0.006); pp.columns.1.y += w; bp.y += w * e }
                    }
                    // Take the point out: what is left ties the photos that saw it to one another.
                    let iv = pp.inverse
                    inverse[k] = iv; pull[k] = bp; glass[k] = gp
                    let i0 = iv.columns.0, i1 = iv.columns.1, i2 = iv.columns.2
                    withUnsafeBytes(of: gp) { raw in
                        let gp = raw.bindMemory(to: V3.self)
                        for a in 0..<5 {
                            let y = iv * gp[a], row = h + (g + a) * size
                            b[g + a] -= simd_dot(y, bp)
                            for d in 0...a { row[g + d] -= simd_dot(y, gp[d]) }
                            for i in s0..<s1 { let q = side[i].0 * y.x + side[i].1 * y.y + side[i].2 * y.z, o = Int(sights[i].shot) * 6; for d in 0..<6 { row[o + d] -= q[d] } }
                        }
                    }
                    for i in s0..<s1 {
                        let t = side[i], y0 = t.0 * i0.x + t.1 * i0.y + t.2 * i0.z, y1 = t.0 * i1.x + t.1 * i1.y + t.2 * i1.z, y2 = t.0 * i2.x + t.1 * i2.y + t.2 * i2.z
                        let c = Int(sights[i].shot), o = c * 6, v = y0 * bp.x + y1 * bp.y + y2 * bp.z
                        for a in 0..<6 { b[o + a] -= v[a] }
                        for j in s0..<s1 {
                            let e = Int(sights[j].shot)
                            guard e <= c else { continue }
                            let u = side[j], q = e * 6
                            for a in 0..<6 {
                                let row = h + (o + a) * size + q, z = u.0 * y0[a] + u.1 * y1[a] + u.2 * y2[a]
                                if e == c { for d in 0...a { row[d] -= z[d] } } else { row[0] -= z[0]; row[1] -= z[1]; row[2] -= z[2]; row[3] -= z[3]; row[4] -= z[4]; row[5] -= z[5] }
                            }
                        }
                    }
                }
                // What the phone says about its own movement between two photos, and roughly where it was.
                for i in 0..<n {
                    let turn = turned(from: shots[i].start.r, to: out.cameras[i].r), move = out.cameras[i].t - shots[i].start.t
                    for a in 0..<6 {
                        let sd = a == 1 ? 0.026 : a < 3 ? 0.0026 : a == 4 ? 0.03 : 0.06, v = a < 3 ? turn[a] : move[a - 3], o = i * 6 + a
                        h[o * size + o] += 1 / (sd * sd); b[o] += v / (sd * sd)
                    }
                    // Each photo's own place is off by about a tenth of a degree and 4 mm, whatever the step before
                    // it (measured on two scans); little of that adds up along the way. So photos are held to their
                    // neighbours near and further along the path, all about equally well.
                    guard shots[i].group >= 0 else { continue }
                    for ahead in [1, 2, 5, 12] {
                        let k = i + ahead
                        guard k < n, shots[k].group == shots[i].group else { continue }
                        let far = simd_distance(shots[i].start.t, shots[k].start.t), next = turned(from: shots[k].start.r, to: out.cameras[k].r), step = out.cameras[k].t - shots[k].start.t
                        let sr = (6.1e-6 + 1.2e-7 * Double(ahead)).squareRoot(), st = (3.2e-5 + 4e-6 * Double(ahead) + 9e-6 * far * far).squareRoot()
                        for a in 0..<6 {
                            let sd = a < 3 ? sr : st, w = 1 / (sd * sd), v = a < 3 ? next[a] - turn[a] : step[a - 3] - move[a - 3], p = i * 6 + a, q = k * 6 + a
                            h[p * size + p] += w; h[q * size + q] += w; h[q * size + p] -= w; b[q] += w * v; b[p] -= w * v
                        }
                    }
                }
                let now = [out.lens.focal - lens.focal, out.lens.x - lens.x, out.lens.y - lens.y, out.lens.bend1 - lens.bend1, out.lens.bend2 - lens.bend2]
                for a in 0..<5 { h[(g + a) * size + g + a] += 1 / (sure[a] * sure[a]); b[g + a] += now[a] / (sure[a] * sure[a]) }
            } } }
            guard solve(&h, &b, size) else { break }
            // Apply it, points first (they need the step of the photos).
            let g = n * 6
            for k in 0..<m {
                var v = pull[k]
                for i in starts[k]..<starts[k + 1] {
                    let o = Int(sights[i].shot) * 6, t = side[i]
                    let d = SIMD8(b[o], b[o + 1], b[o + 2], b[o + 3], b[o + 4], b[o + 5], 0, 0)
                    v -= V3((t.0 * d).sum(), (t.1 * d).sum(), (t.2 * d).sum())
                }
                let e = glass[k]
                v -= e.0 * b[g]
                v -= e.1 * b[g + 1]
                v -= e.2 * b[g + 2]
                v -= e.3 * b[g + 3]
                v -= e.4 * b[g + 4]
                points[k] -= inverse[k] * v
            }
            var most = 0.0
            for i in 0..<n {
                let o = i * 6, w = V3(b[o], b[o + 1], b[o + 2]), v = V3(b[o + 3], b[o + 4], b[o + 5])
                out.cameras[i].r = rotation(-w) * out.cameras[i].r; out.cameras[i].t -= v; most = max(most, simd_length(v), simd_length(w))
            }
            out.lens.focal -= b[g]; out.lens.x -= b[g + 1]; out.lens.y -= b[g + 2]; out.lens.bend1 -= b[g + 3]; out.lens.bend2 -= b[g + 4]
            if round > 6, most < 2e-5 { break }
        }
        out.points = points
        // How well it all fits now.
        out.error = [Double](repeating: 99, count: sights.count)
        var each = [[Double]](repeating: [], count: n)
        for k in 0..<m { for i in starts[k]..<starts[k + 1] {
            let s = sights[i]
            guard let e = out.cameras[Int(s.shot)].pixel(points[k], out.lens) else { continue }
            out.error[i] = ((e.x - s.x) * (e.x - s.x) + (e.y - s.y) * (e.y - s.y)).squareRoot()
            each[Int(s.shot)].append(out.error[i])
        } }
        out.perShot = each.map { ($0.count, middle($0)) }
        return out
    }

    /// Solves a big symmetric set of equations in place (lower half given); the answer lands in `b`.
    /// The work grows with the cube of the number of photos. So it goes in strips: nearly all of it is then
    /// multiplying matrices, which the chip has hardware of its own for.
    static func solve(_ h: inout [Double], _ b: inout [Double], _ n: Int) -> Bool {
        let strip = 64, tile = 256
        var panel = [Double](repeating: 0, count: n * strip), across = panel, product = [Double](repeating: 0, count: tile * tile)
        return h.withUnsafeMutableBufferPointer { hb in b.withUnsafeMutableBufferPointer { b in
            let h = hb.baseAddress!, b = b.baseAddress!
            for i in 0..<n { h[i * n + i] *= 1 + 1e-9 }
            for k in stride(from: 0, to: n, by: strip) {
                let end = min(n, k + strip), wide = end - k, rest = n - end
                for i in k..<n {
                    let ri = h + i * n; var s = 0.0
                    for j in k..<min(i, end) {
                        let rj = h + j * n
                        vDSP_dotprD(ri + k, 1, rj + k, 1, &s, vDSP_Length(j - k))
                        ri[j] = (ri[j] - s) / rj[j]
                    }
                    guard i < end else { continue }
                    vDSP_dotprD(ri + k, 1, ri + k, 1, &s, vDSP_Length(i - k))
                    let d = ri[i] - s
                    guard d > 0 else { return false }
                    ri[i] = d.squareRoot()
                }
                guard rest > 0 else { continue }
                // What the strip takes from all that lies below and to the right of it, a tile at a time.
                vDSP_mmovD(h + end * n + k, &panel, vDSP_Length(wide), vDSP_Length(rest), vDSP_Length(n), vDSP_Length(wide))
                for left in stride(from: 0, to: rest, by: tile) {
                    let columns = min(tile, rest - left)
                    panel.withUnsafeBufferPointer { p in vDSP_mtransD(p.baseAddress! + left * wide, 1, &across, 1, vDSP_Length(wide), vDSP_Length(columns)) }
                    for top in stride(from: left, to: rest, by: tile) {
                        let rows = min(tile, rest - top)
                        panel.withUnsafeBufferPointer { p in vDSP_mmulD(p.baseAddress! + top * wide, 1, across, 1, &product, 1, vDSP_Length(rows), vDSP_Length(columns), vDSP_Length(wide)) }
                        product.withUnsafeBufferPointer { p in
                            for r in 0..<rows { let to = h + (end + top + r) * n + end + left; vDSP_vsubD(p.baseAddress! + r * columns, 1, to, 1, to, 1, vDSP_Length(columns)) }
                        }
                    }
                }
            }
            for i in 0..<n { var s = 0.0; vDSP_dotprD(h + i * n, 1, b, 1, &s, vDSP_Length(i)); b[i] = (b[i] - s) / h[i * n + i] }
            for i in stride(from: n - 1, through: 0, by: -1) {
                b[i] /= h[i * n + i]
                var less = -b[i]
                vDSP_vsmaD(h + i * n, 1, &less, b, 1, b, 1, vDSP_Length(i))
            }
            return true
        } }
    }

    /// The middle of the fullest stretch of `width` among the numbers.
    static func fullest(_ a: [Double], _ width: Double) -> Double {
        let s = a.sorted(); var j = 0, best = (0, 0)
        for i in s.indices { while s[i] - s[j] > width { j += 1 }; if i + 1 - j > best.1 - best.0 { best = (j, i + 1) } }
        return s.isEmpty ? 0 : s[(best.0 + best.1) / 2]
    }

    static func middle(_ a: [Double]) -> Double {
        guard !a.isEmpty else { return 0 }
        let s = a.sorted(), k = s.count / 2
        return s.count % 2 == 1 ? s[k] : (s[k - 1] + s[k]) / 2
    }
}

// MARK: - Straight edges on a flat face

extension PhotoEdges {
    /// A flat, upright face of the room to measure: a door in its wall, the front of an appliance.
    /// Places on it are (s, y): s to the right as the plan's width runs, y up from the floor; z comes out towards the room.
    struct Face {
        var id: String, kind: String
        var origin: V3            // on the plane, in the middle of the width, at the floor
        var across: V3, out: V3
        var width: Double, low: Double, high: Double
        var left: Double { -width / 2 }
        var right: Double { width / 2 }
        @inline(__always) func point(_ s: Double, _ y: Double, _ z: Double = 0) -> V3 { origin + across * s + V3(0, y, 0) + out * z }
        @inline(__always) func place(_ p: V3) -> V3 { let d = p - origin; return V3(simd_dot(d, across), d.y, simd_dot(d, out)) }
    }

    /// One straight edge as one photo shows it, placed on the face's own plane.
    struct Trace {
        var shot: Int, at: Double, tilt: Double        // where it crosses the middle height, and its lean
        var cover: Double, strength: Double            // share of its length that shows it (signed: brighter to the right is +), brightness step
        var grain: Double                              // what one pixel covers across it, metres
        var votes: [Int8]                              // every piece of its length: -100...100, or -128 where hidden
        var from: V3                                   // the camera in the face's own directions
        var wide = 0.0                                 // how far its rise is spread out, metres: a sharp photo keeps it short
        /// Where the edge is if it lies z in front of the face's plane.
        @inline(__always) func across(_ z: Double, up: Bool) -> Double {
            let a = up ? from.y : from.x
            return a + (at - a) * (from.z - z) / from.z
        }
    }

    /// A band of a face straightened out: mean brightness of short pieces, one row a piece.
    struct Band {
        var start: Double, step: Double, count: Int, pieces: Int, rows: [Float]     // NaN where it is hidden or outside
        var middles: [Double], grain: Double
        var hidden: [Bool]              // every piece, every 8 steps: something stands in front of it
    }

    /// Cuts a band out of a photo. `upright`: the edges looked for run up the face (positions along s, pieces along y).
    static func band(_ g: Gray, _ cam: Camera, _ lens: Lens, _ face: Face, from a0: Double, to a1: Double, along b0: Double, _ b1: Double, piece: Double, upright: Bool,
                     depth: (map: DepthMap, shot: Shot)?, front: Double) -> Band? {
        let c = face.place(cam.t)
        guard c.z > 0.25 else { return nil }
        let am = (a0 + a1) / 2, bm = (b0 + b1) / 2
        // One pixel's reach on the face, across the edges and along them, at the band's middle.
        let sm = upright ? am : bm, ym = upright ? bm : am
        let ds = sm - c.x, dy = max(0, abs(ym - c.y) - (upright ? (b1 - b0) / 2 : 0)), far = (ds * ds + dy * dy + c.z * c.z).squareRoot()
        let cosine = c.z / far
        guard cosine > 0.30 else { return nil }
        let grainS = far / cam.fx * (upright ? (ds * ds + c.z * c.z).squareRoot() / c.z : 1), grainY = far / cam.fy * (upright ? 1 : (dy * dy + c.z * c.z).squareRoot() / c.z)
        let grain = upright ? grainS : grainY, other = upright ? grainY : grainS
        guard grain < 0.012 else { return nil }
        let step = min(0.004, max(0.0008, grain * 0.6)), count = Int((a1 - a0) / step), pieces = Int(((b1 - b0) / piece).rounded(.down)), lines = max(4, min(24, Int(piece / max(0.0025, other))))
        guard count > 24, pieces > 0 else { return nil }
        var out = Band(start: a0, step: step, count: count, pieces: pieces, rows: [Float](repeating: .nan, count: count * pieces), middles: [], grain: grain, hidden: [Bool](repeating: false, count: pieces * (count / 8)))
        let hop = 8, knots = count / hop + 2, w = Double(g.width) - 1.01, h = Double(g.height) - 1.01
        var kx = [Double](repeating: 0, count: knots), ky = kx, ok = [Bool](repeating: false, count: knots), sum = [Float](repeating: 0, count: count), hits = [Int16](repeating: 0, count: count)
        for p in 0..<pieces {
            out.middles.append(b0 + (Double(p) + 0.5) * piece)
            for i in 0..<count { sum[i] = 0; hits[i] = 0 }
            for l in 0..<lines {
                let b = b0 + (Double(p) + (Double(l) + 0.5) / Double(lines)) * piece, check = l == lines / 2 || l == 0
                for k in 0..<knots {
                    let a = a0 + Double(k * hop) * step, at = upright ? face.point(a, b) : face.point(b, a)
                    if let q = cam.pixel(at, lens) {
                        kx[k] = q.x - 0.5; ky[k] = q.y - 0.5; ok[k] = q.x > -200 && q.y > -200 && q.x < w + 200 && q.y < h + 200
                        if ok[k], check, let depth {
                            let d = depth.shot.onDepth(q.x, q.y, depth.map), i = Int(d.x.rounded()), j = Int(d.y.rounded())
                            if i >= 0, j >= 0, i < depth.map.width, j < depth.map.height {
                                let m = Double(depth.map.metres[j * depth.map.width + i])
                                // Something stands in front of the face here.
                                if m > 0, m < q.z * (1 - front / c.z) - 0.05 - 0.015 * q.z { ok[k] = false; if k < count / 8 { out.hidden[p * (count / 8) + k] = true } }
                            }
                        }
                    } else { ok[k] = false }
                }
                for k in 0..<(knots - 1) where ok[k] && ok[k + 1] {
                    let dx = (kx[k + 1] - kx[k]) / Double(hop), dy = (ky[k + 1] - ky[k]) / Double(hop)
                    var x = kx[k], y = ky[k]
                    for i in (k * hop)..<min(count, (k + 1) * hop) {
                        if x >= 0, y >= 0, x < w, y < h { sum[i] += g.at(Float(x), Float(y)); hits[i] += 1 }
                        x += dx; y += dy
                    }
                }
            }
            for i in 0..<count where Int(hits[i]) * 10 >= lines * 7 { out.rows[p * count + i] = sum[i] / Float(hits[i]) }
        }
        return out
    }

    /// The straight edges in a band.
    static func traces(_ band: Band, shot: Int, from: V3, least: Double = 0.35) -> [Trace] {
        let n = band.count, pieces = band.pieces
        // How steeply the brightness changes, at about the size of a pixel, with slow shading taken off.
        let sigma = max(1.1, 0.85 * band.grain / band.step), r = Int((3 * sigma).rounded(.up)), flank = Int((3.2 * sigma).rounded(.up))
        var kernel = (0...(2 * r)).map { i -> Float in let x = Double(i - r); return Float(x / sigma * exp(-x * x / (2 * sigma * sigma))) }
        let total = zip(kernel, 0...).reduce(Float(0)) { $0 + $1.0 * Float($1.1 - r) }; for i in kernel.indices { kernel[i] /= total }   // slope 1 gives 1
        var slope = [Float](repeating: .nan, count: n * pieces), raw = [Float](repeating: .nan, count: n)
        for p in 0..<pieces {
            for i in 0..<n { raw[i] = .nan }
            if n > 2 * r { for i in r..<(n - r) {
                var s: Float = 0
                for k in 0...(2 * r) { s += kernel[k] * band.rows[p * n + i - r + k] }
                raw[i] = s
            } }
            // Shading runs on at both sides of an edge; an edge's own rise does not.
            if n > 2 * flank { for i in flank..<(n - flank) {
                let a = raw[i - flank], b = raw[i + flank]
                slope[p * n + i] = raw[i] - (a * b > 0 ? (abs(a) < abs(b) ? a : b) : a.isNaN || b.isNaN ? .nan : 0)
            } }
        }
        var sizes = slope.filter { !$0.isNaN }.map(abs)
        guard sizes.count > 200 else { return [] }
        sizes.sort()
        let noise = 1.4826 * sizes[sizes.count / 2] + 0.02
        var vote = slope
        for i in vote.indices where !vote[i].isNaN { vote[i] = max(-1, min(1, vote[i] / (3 * noise))) }
        // Straight lines through the pieces: every place, a few leans.
        let mid = (band.middles.first! + band.middles.last!) / 2, half = max(0.1, (band.middles.last! - band.middles.first!) / 2), leanStep = max(0.0012, band.step / half), leans = Int((0.0105 / leanStep).rounded(.up))
        var best = [Float](repeating: 0, count: n), size = best, lean = [Int8](repeating: 0, count: n), seen = [Int16](repeating: 0, count: n)
        var sum = best, strong = best, cnt = seen
        for t in -leans...leans {
            for i in 0..<n { sum[i] = 0; strong[i] = 0; cnt[i] = 0 }
            for p in 0..<pieces {
                let k = Int(((band.middles[p] - mid) * Double(t) * leanStep / band.step).rounded()), lo = max(0, -k), hi = min(n, n - k)
                guard lo < hi else { continue }
                for i in lo..<hi { let v = vote[p * n + i + k]; if !v.isNaN { sum[i] += v; strong[i] += max(-60, min(60, slope[p * n + i + k])); cnt[i] += 1 } }
            }
            for i in 0..<n where cnt[i] > 0 {
                let e = sum[i] / Float(cnt[i]), a = strong[i] / Float(cnt[i])
                if abs(e) + 0.002 * min(100, abs(a) / noise) > abs(best[i]) + 0.002 * min(100, abs(size[i]) / noise) { best[i] = e; size[i] = a; lean[i] = Int8(t); seen[i] = cnt[i] }
            }
        }
        var out: [Trace] = []
        let apart = max(2, Int(1.3 * sigma)), need = Int16(max(3, min(pieces * 3 / 10, 8)))
        if n > 2 * apart + 2 { for i in (apart + 1)..<(n - apart - 1) where seen[i] >= need && abs(best[i]) >= Float(least) {
            let a = abs(size[i]); var top = true
            for k in 1...apart where abs(size[i - k]) > a || abs(size[i + k]) >= a { top = false; break }
            guard top else { continue }
            // To a fraction of a step, along its own lean.
            let t = Int(lean[i])
            func at(_ i: Int) -> Double {
                var s = 0.0, c = 0.0
                for p in 0..<pieces { let k = i + Int(((band.middles[p] - mid) * Double(t) * leanStep / band.step).rounded()); if k >= 0, k < n, !slope[p * n + k].isNaN { s += Double(max(-60, min(60, slope[p * n + k]))); c += 1 } }
                return c > 0 ? abs(s / c) : 0
            }
            let l = at(i - 1), m = at(i), q = at(i + 1), e = l - 2 * m + q, off = e < 0 ? max(-0.5, min(0.5, 0.5 * (l - q) / e)) : 0
            // How far the rise is spread: where it falls to half.
            var spread = 0.0
            for way in [-1, 1] { var k = 1, last = m, d = 0.0; while k < 5 * apart + 8 { let v = i + way * k > 0 && i + way * k < n ? at(i + way * k) : 0; if v < 0.5 * m { d = Double(k - 1) + (last > v ? (last - 0.5 * m) / (last - v) : 0); break }; last = v; k += 1; d = Double(k) }; spread += d }
            // A piece shows the edge when it stands out from the noise and is not much fainter than the rest of it.
            var votes = [Int8](repeating: -128, count: pieces), v = [Float](repeating: .nan, count: pieces), rise = v; let sign: Float = best[i] > 0 ? 1 : -1
            for p in 0..<pieces {
                let k = i + Int(((band.middles[p] - mid) * Double(t) * leanStep / band.step).rounded())
                guard k >= 1, k < n - 1 else { continue }
                for q in (k - 1)...(k + 1) where !slope[p * n + q].isNaN { let w = slope[p * n + q] * sign; if rise[p].isNaN || w > rise[p] { rise[p] = w; v[p] = vote[p * n + q] * sign } }
            }
            var good: [Float] = []; for p in 0..<pieces where v[p] > 0.5 { good.append(rise[p]) }; good.sort()
            let usual = good.isEmpty ? 1 : good[good.count / 2]
            for p in 0..<pieces where !v[p].isNaN { votes[p] = Int8(max(-1, min(v[p], rise[p] / (0.6 * usual))) * 100) }
            out.append(Trace(shot: shot, at: band.start + (Double(i) + off) * band.step, tilt: Double(t) * leanStep, cover: Double(best[i]), strength: Double(size[i]) / band.step * band.grain, grain: band.grain, votes: votes, from: from, wide: spread * band.step))
        } }
        return out
    }
}

// MARK: - The same edge in many photos

extension PhotoEdges {
    /// What one photo sees of one side of a face: where it looked and what was hidden.
    struct Look {
        var shot: Int, from: V3, start: Double, step: Double, columns: Int, seen: [Bool], hidden: [Bool], pieces: Int   // pieces x columns
        var trust: Double         // how closely this photo's edges can be placed, metres
        func sees(_ at: Double, _ piece: Int) -> Bool { let c = Int((at - start) / step); return c >= 0 && c < columns && seen[piece * columns + c] }
        /// Something stands in front of it, here or right beside it.
        func covered(_ at: Double, _ piece: Int) -> Bool { let c = Int((at - start) / step); return (c - 1...c + 1).contains { $0 >= 0 && $0 < columns && hidden[piece * columns + $0] } }
    }
    /// How deep the surfaces lie here: the wall and its frame in front, the door itself behind, or one front only.
    struct Depths { var front: Double, back: Double, frontSure: Double, backSure: Double }

    /// A straight edge in the room that many photos agree on.
    struct Line {
        var at: Double, error: Double            // across the face, and how closely it is known (one standard deviation, metres)
        var z: Double, deep: Double              // how far out it lies, and how closely that is known
        var sign: Double, support: Double        // brighter to the right (+); share of the photos that could show it and do
        var photos: [Int], strength: Double, votes: [Double], traces: [Trace]
    }

    /// Finds the edges near `around`. `outward`: -1 for a left side (outside lies towards smaller s), +1 for a right side or a top.
    static func lines(_ traces: [Trace], _ looks: [Look], _ d: Depths, outward: Double, around: Double, reach: Double, most: Int = 12) -> [Line] {
        guard !traces.isEmpty else { return [] }
        var trust: [Int: Double] = [:]; for l in looks { trust[l.shot] = l.trust }
        func slant(_ t: Trace) -> Double { (t.at - t.from.x) / t.from.z }
        func err(_ t: Trace) -> Double { let a = trust[t.shot] ?? 0.01; return max(a, 0.15 * t.wide) }
        func weight(_ t: Trace) -> Double { min(1, pow(0.0025 / err(t), 2)) * min(1, abs(t.cover) / 0.8) }
        // An edge has a depth of its own; photos from different sides line up only there. Surfaces say where it can be.
        let levels = [(d.front, d.frontSure), (d.back, d.backSure)], slants = traces.map(slant), spread = slants.max()! - slants.min()!
        let step = max(0.004, min(0.012, 0.004 / max(0.1, spread))), low = min(d.front - 2 * d.frontSure, d.back - 2 * d.backSure), high = max(d.front + 2 * d.frontSure, d.back + 2 * d.backSure)
        let zs = stride(from: low, through: high, by: step).map { $0 }
        func known(_ z: Double) -> Double { 0.35 + 0.65 * levels.map { exp(-0.5 * pow((z - $0.0) / $0.1, 2)) }.max()! }
        let prior = zs.map(known), bin = 0.0008, bins = Int(2 * reach / bin)
        var left = traces, out: [Line] = [], a = [Double](repeating: 0, count: bins), who = [Int32](repeating: -1, count: bins)
        while out.count < most, !left.isEmpty {
            var top = (score: 0.0, at: 0.0, sign: 1.0, z: 0.0)
            for sign in [1.0, -1.0] {
                let mine = left.filter { ($0.cover > 0) == (sign > 0) }.sorted { $0.shot < $1.shot }, ks = mine.map(slant), ws = mine.map(weight), es = mine.map(err)
                for (zi, z) in zs.enumerated() {
                    for b in 0..<bins { a[b] = 0; who[b] = -1 }
                    for (i, t) in mine.enumerated() {
                        let s = t.at - ks[i] * z, h = 1.6 * es[i] + abs(ks[i]) * step * 0.6 + 0.001, id = Int32(t.shot)
                        let lo = max(0, Int((s - h - around + reach) / bin)), hi = min(bins - 1, Int((s + h - around + reach) / bin))
                        guard lo <= hi else { continue }
                        for b in lo...hi where who[b] != id { let q = abs(around - reach + (Double(b) + 0.5) * bin - s) / h; if q < 1 { a[b] += ws[i] * (1 - q * q); who[b] = id } }
                    }
                    for b in 0..<bins where a[b] * prior[zi] > top.score { top = (a[b] * prior[zi], around - reach + (Double(b) + 0.5) * bin, sign, z) }
                }
            }
            guard top.score > 0.08 else { break }
            var s = top.at, z = top.z, mine: [Trace] = [], error = 0.01, deep = 0.02
            for round in 0..<5 {
                mine = []
                for (_, g) in Dictionary(grouping: left.filter { ($0.cover > 0) == (top.sign > 0) }, by: \.shot).sorted(by: { $0.key < $1.key }) {
                    let hit = g.map { t in (t, abs(t.at - slant(t) * z - s)) }.min { $0.1 < $1.1 }!
                    if hit.1 < (round == 0 ? 2.5 : 2.2) * err(hit.0) + 0.0015 + abs(slant(hit.0)) * 0.003 { mine.append(hit.0) }
                }
                guard !mine.isEmpty else { break }
                let level = levels.min { abs($0.0 - z) / $0.1 < abs($1.0 - z) / $1.1 }!, hold = 1 / (level.1 * level.1)
                var aa = 0.0, ab = 0.0, bb = hold, p = 0.0, q = level.0 * hold
                for t in mine {
                    let k = slant(t), e = err(t), r = abs(t.at - k * z - s), w = weight(t) / (e * e) * (r < 1.5 * e ? 1 : 1.5 * e / r)
                    aa += w; ab += w * k; bb += w * k * k; p += w * t.at; q += w * k * t.at
                }
                let det = aa * bb - ab * ab; guard det > 1e-9 else { break }
                s = (p * bb - ab * q) / det; z = (aa * q - ab * p) / det; error = (bb / det).squareRoot(); deep = (aa / det).squareRoot()
            }
            guard !mine.isEmpty else { break }
            let pieces = mine[0].votes.count; var sum = [Double](repeating: 0, count: pieces), all = sum, cover = sum, full = 0.0, own = 0.0
            for l in looks {
                let t = mine.first { $0.shot == l.shot }, at = s + (s - l.from.x) / (l.from.z - z) * z
                // From beyond its side, the frame in front can hide an edge that lies deeper.
                if t == nil, d.front > z + 0.012, (l.from.x - s) / l.from.z * (d.front - z) * outward > 0.010 { continue }
                let w = min(1, pow(0.0025 / l.trust, 2)); var some = 0
                for p in 0..<pieces { if l.covered(at, p) { cover[p] += w; continue }; if !l.sees(at, p) { continue }; some += 1; all[p] += w; if let t, t.votes[p] > -128 { sum[p] += w * Double(t.votes[p]) / 100 } }
                if some * 4 >= pieces { full += w; if t != nil { own += w } }
            }
            out.append(Line(at: s, error: error, z: z, deep: deep, sign: top.sign, support: full > 0 ? own / full : 0, photos: mine.map(\.shot), strength: middle(mine.map { abs($0.strength) }),
                            votes: (0..<pieces).map { all[$0] > cover[$0] ? sum[$0] / all[$0] : Double.nan }, traces: mine))
            let taken = Set(mine.map { "\($0.shot) \($0.at)" }); left.removeAll { taken.contains("\($0.shot) \($0.at)") }
        }
        return out
    }
}

// MARK: - All edges of a face and all photos of it, together

extension PhotoEdges {
    /// How a photo's place is still a little off, as this face shows it: sideways, away from it, and turned.
    struct Nudge { var side = 0.0, away = 0.0, turn = 0.0 }

    /// The edges of one face solved together with the small errors of every photo's place.
    struct Joint {
        var nudges: [Int: Nudge] = [:]
        var at: [Double] = [], z: [Double] = []
        /// `place`, `turn`: how far a photo can still be off (metres, radians).
        init?(_ lines: [Line], _ d: Depths, trust: [Int: Double], place: Double = 0.005, turn: Double = 0.0011) {
            let shots = Array(Set(lines.flatMap { $0.traces.map(\.shot) })).sorted(), base = lines.count * 2; guard !lines.isEmpty, !shots.isEmpty else { return nil }
            let slot = Dictionary(uniqueKeysWithValues: shots.enumerated().map { ($1, base + 3 * $0) }), n = base + 3 * shots.count
            at = lines.map(\.at); z = lines.map(\.z); var nudge = [Nudge](repeating: Nudge(), count: shots.count)
            for round in 0..<5 {
                var h = [Double](repeating: 0, count: n * n), b = [Double](repeating: 0, count: n)
                for (i, l) in lines.enumerated() {
                    let level = abs(d.front - l.z) / d.frontSure < abs(d.back - l.z) / d.backSure ? (d.front, d.frontSure) : (d.back, d.backSure), w = 1 / (level.1 * level.1)
                    h[(2 * i + 1) * n + 2 * i + 1] += w; b[2 * i + 1] += w * (level.0 - z[i]); h[2 * i * n + 2 * i] += 1e-4
                    for t in l.traces {
                        let p = slot[t.shot]!, u = nudge[(p - base) / 3], x = t.from.x + u.side, Z = t.from.z + u.away, k0 = (t.at - t.from.x) / t.from.z, k = k0 + u.turn * (1 + k0 * k0), e = trust[t.shot] ?? 0.01
                        let deep = Z - z[i], kp = (at[i] - x) / deep, r = (k - kp) * Z, cover = min(1, abs(t.cover) / 0.8)
                        var w = cover / (e * e); if round > 0, abs(r) > 1.5 * e { w *= 1.5 * e / abs(r) }
                        // how the place on the wall moves with each unknown
                        let j: [(Int, Double)] = [(2 * i, Z / deep), (2 * i + 1, kp * Z / deep), (p, -Z / deep), (p + 1, -kp * Z / deep), (p + 2, -(1 + k0 * k0) * Z)]
                        for (a, ja) in j { b[a] += w * ja * r; for (c, jc) in j where c <= a { h[a * n + c] += w * ja * jc } }
                    }
                }
                for (q, u) in nudge.enumerated() { let p = base + 3 * q
                    h[p * n + p] += 1 / (place * place); b[p] -= u.side / (place * place); h[(p + 1) * n + p + 1] += 1 / (place * place); b[p + 1] -= u.away / (place * place); h[(p + 2) * n + p + 2] += 1 / (turn * turn); b[p + 2] -= u.turn / (turn * turn) }
                guard PhotoEdges.solve(&h, &b, n) else { return nil }
                for i in lines.indices { at[i] += b[2 * i]; z[i] += b[2 * i + 1] }
                for q in nudge.indices { nudge[q].side += b[base + 3 * q]; nudge[q].away += b[base + 3 * q + 1]; nudge[q].turn += b[base + 3 * q + 2] }
            }
            for (q, s) in shots.enumerated() { nudges[s] = nudge[q] }
        }
    }
}

extension PhotoEdges.Trace {
    /// The same edge seen by the photo from where the face says it was taken.
    func moved(_ u: PhotoEdges.Nudge) -> PhotoEdges.Trace {
        var t = self; let k = (at - from.x) / from.z; t.from.x += u.side; t.from.z += u.away; t.at = t.from.x + (k + u.turn * (1 + k * k)) * t.from.z; return t
    }
}

// MARK: - How far out a face really lies

extension PhotoEdges {
    /// Votes for how far a face lies in front of (+) or behind (-) where it was looked for, every 2 mm.
    struct DepthVotes {
        static let step = 0.002, reach = 0.24
        var v = [Double](repeating: 0, count: Int(2 * reach / step) + 1)
        static func z(_ i: Int) -> Double { Double(i) * step - reach }
        /// One vote, as wide as it is unsure.
        mutating func add(_ z: Double, sure: Double, weight: Double) {
            let s = max(sure, 0.0025), lo = max(0, Int((z - 3 * s + Self.reach) / Self.step)), hi = min(v.count - 1, Int((z + 3 * s + Self.reach) / Self.step) + 1)
            guard lo <= hi else { return }
            for i in lo...hi { let e = (Self.z(i) - z) / s; v[i] += weight / s * exp(-0.5 * e * e) }
        }
        /// The highest place, with how wide its hill is.
        func top() -> (z: Double, wide: Double, height: Double)? {
            var best = -1
            for i in v.indices where (best < 0 || v[i] > v[best]) { best = i }
            guard best > 0, best < v.count - 1, v[best] > 0 else { return nil }
            var a = best, b = best
            while a > 0, v[a] > v[best] * 0.6 { a -= 1 }
            while b < v.count - 1, v[b] > v[best] * 0.6 { b += 1 }
            return (Self.z(best), Double(b - a) * Self.step / 2, v[best])
        }
    }

    /// Two photos that show the same edge from different sides agree on it at one depth only.
    static func pairs(_ traces: [Trace], _ trust: [Int: Double], into votes: inout DepthVotes) {
        let t = traces.filter { abs($0.cover) > 0.45 }.sorted { $0.at < $1.at }
        for i in t.indices {
            let a = t[i], ka = (a.at - a.from.x) / a.from.z, ea = trust[a.shot] ?? 0.004
            var j = i + 1
            while j < t.count, t[j].at - a.at < 0.24 {
                defer { j += 1 }
                let b = t[j]
                guard b.shot != a.shot, (a.cover > 0) == (b.cover > 0) else { continue }
                let kb = (b.at - b.from.x) / b.from.z, dk = kb - ka
                guard abs(dk) > 0.12 else { continue }
                let z = (b.at - a.at) / dk
                guard abs(z) < DepthVotes.reach else { continue }
                let e = (ea * ea + (trust[b.shot] ?? 0.004) * (trust[b.shot] ?? 0.004)).squareRoot() / abs(dk)
                votes.add(z, sure: e, weight: min(1, abs(a.cover)) * min(1, abs(b.cover)) * 0.003)
            }
        }
    }
}

// MARK: - One face: what the photos show of it, and what that says

extension PhotoEdges {
    /// The scan with every photo where it was really taken from.
    final class Placed {
        let shots: [Shot], cameras: [Camera], lens: Lens
        var points: [V3] = [], sure: [M3] = []           // details in the room, and how closely each is known
        var floor = 0.0
        init(shots: [Shot], cameras: [Camera], lens: Lens) { self.shots = shots; self.cameras = cameras; self.lens = lens }

        /// Which details are placed closely enough to measure with, and how closely.
        func learn(_ s: Settling) {
            var info = [M3](repeating: M3(diagonal: V3(repeating: 1)), count: s.points.count), seen = [Int](repeating: 0, count: s.points.count)
            for (k, q) in s.sightings.enumerated() {
                let p = Int(s.pointOf[Int(q.detail)])
                if p >= 0, s.error[k] < 2.5, let e = slopesFull(cameras[Int(q.shot)], lens, s.points[p]) { seen[p] += 1; info[p] += M3(e.px * e.px.x + e.py * e.py.x, e.px * e.px.y + e.py * e.py.y, e.px * e.px.z + e.py * e.py.z) }
            }
            points = []; sure = []
            for i in info.indices where seen[i] >= 3 { points.append(s.points[i]); sure.append(info[i].inverse) }
            floor = fullest(points.map(\.y).filter { abs($0) < 0.1 }, 0.012)
        }
    }

    /// Depth maps read true up to about 2.3 m and about 1.2 % long from 3.2 m on (against details triangulated in two scans).
    @inline(__always) static func trueDepth(_ d: Double) -> Double { d * (1 - 0.012 * max(0, min(1, (d - 2.2) / 1.0))) }

    /// What one photo's depth map says about one face: how far out the face lies, and the wall round it.
    struct View { var shot: Int, from: V3, inside: Double?, around: Double? }

    /// A size, how far off it can be (95 of 100 times it is less), and how many photos show the worse of its two ends.
    struct Size { var m: Double, error: Double, photos: Int }

    struct Measured {
        var id: String, kind: String
        var width: Size?, height: Size?
        var along = 0.0, foot = 0.0                      // how far the middle lies from the scanner's, and how high the lower edge is
        var front = 0.0, frontSure = 0.0, back = 0.0, backSure = 0.0
        var why = ""
    }

    /// Collects what the photos show of one face; `finish` decides.
    final class Work {
        var face: Face, room: Placed, sees: Set<Int> = [], views: [View] = []
        var up: [Trace] = [], level: [Trace] = [], upLooks: [Look] = [], levelLooks: [Look] = []
        let recessed: Bool              // a door or window in its frame, not the front of a box
        var found: [[Line]] = []        // left, right, top and bottom: what `finish` had to choose from
        static let side = 0.28, piece = 0.03

        /// The face, moved to where the photos' true places put it, with the photos that look at it. Nil when none does.
        init?(_ face: Face, _ room: Placed, recessed: Bool) {
            self.face = face; self.room = room; self.recessed = recessed
            var moves: [V3] = []
            for (i, s) in room.shots.enumerated() where s.group >= 0 {
                let c = face.place(s.start.t); guard c.z > 0.4, c.z < 5.5, abs(atan2(c.x, c.z)) < 1.2 else { continue }
                let mid = face.point(0, (face.low + face.high) / 2); guard let q = s.start.pixel(mid, room.lens), q.x > -300, q.y > -300, q.x < 1380, q.y < 1740 else { continue }
                sees.insert(i); moves.append(room.cameras[i].t + room.cameras[i].r * (s.start.r.transpose * (mid - s.start.t)) - mid)
            }
            if sees.isEmpty { return nil }
            self.face.origin += V3(middle(moves.map(\.x)), 0, middle(moves.map(\.z)))
        }

        /// The depth of the surfaces here, from one photo's depth map.
        private func surfaces(_ i: Int, _ map: DepthMap?) -> View {
            let f = face, cam = room.cameras[i], c = f.place(cam.t)
            guard let d = map else { return View(shot: i, from: c, inside: nil, around: nil) }
            var a: [Double] = [], b: [Double] = []
            for v in stride(from: 2, to: d.height - 2, by: 2) { for u in stride(from: 2, to: d.width - 2, by: 2) {
                let m = Double(d.metres[v * d.width + u]); if m == 0 { continue }
                let px = room.shots[i].offDepth(Double(u), Double(v), d), p = f.place(cam.t + cam.ray(px.x, px.y, room.lens) * PhotoEdges.trueDepth(m))
                guard abs(p.z) < 0.28 else { continue }
                if abs(p.x) < f.width / 2 - 0.07, p.y > f.low + 0.12, p.y < f.high - 0.08 { a.append(p.z) }
                else if abs(p.x) > f.width / 2 + 0.13, abs(p.x) < f.width / 2 + 0.5, p.y > 0.25, p.y < 2.3 { b.append(p.z) }
            } }
            return View(shot: i, from: c, inside: a.count > 40 ? middle(a) : nil, around: b.count > 40 ? middle(b) : nil)
        }

        /// Takes the next photo: how deep the surfaces lie in it, and the straight edges of the face.
        func add(_ i: Int, _ g: Gray, _ map: DepthMap?) {
            views.append(surfaces(i, map))
            let f = face, c = f.place(room.cameras[i].t), front = 0.08
            let depth = map.map { ($0, room.shots[i]) }
            for upright in [true, false] {
                guard let b = upright ? band(g, room.cameras[i], room.lens, f, from: f.left - Self.side, to: f.right + Self.side, along: f.low - Self.piece, f.high + 0.18, piece: Self.piece, upright: true, depth: depth, front: front)
                    : band(g, room.cameras[i], room.lens, f, from: f.low - 0.12, to: f.high + 0.25, along: f.left - 0.24, f.right + 0.24, piece: Self.piece, upright: false, depth: depth, front: front) else { continue }
                let from = upright ? c : V3(c.y, c.x, c.z), cols = b.count / 8
                var seen = [Bool](repeating: false, count: cols * b.pieces), any = 0
                for p in 0..<b.pieces { for k in 0..<cols where !b.rows[p * b.count + k * 8 + 4].isNaN { seen[p * cols + k] = true; any += 1 } }
                guard any * 10 > seen.count else { continue }
                let t = traces(b, shot: i, from: from)
                // Hands move: the photo's sharper edges say how much.
                let sharp = t.filter { abs($0.strength) > 1.5 }.map(\.wide).sorted(), blur = sharp.isEmpty ? 3 * b.grain : sharp[sharp.count / 4]
                let look = Look(shot: i, from: from, start: b.start, step: b.step * 8, columns: cols, seen: seen, hidden: b.hidden, pieces: b.pieces, trust: (0.0015 * 0.0015 + 0.16 * b.grain * b.grain + 0.0225 * blur * blur).squareRoot())
                if upright { upLooks.append(look); up += t } else { levelLooks.append(look); level += t }
            }
        }

        // MARK: how deep

        /// How far out the surface lies, inside the scanner's outline or round it: from the depth maps, the details on it and
        /// the edges on it, whichever agree.
        func depth(inside: Bool) -> (z: Double, sure: Double) {
            let f = face, left = f.left, right = f.right, top = f.high
            var v = [Double](repeating: 0.02, count: DepthVotes().v.count)       // a little of everything stays possible
            func fold(_ p: (Double) -> Double, _ weight: Double) { for i in v.indices { v[i] += weight * p(DepthVotes.z(i)) } }
            // depth maps
            let read = views.compactMap { q in (inside ? q.inside : q.around).map { ($0, q.from.z) } }
            if !read.isEmpty {
                let z = middle(read.map(\.0)), far = middle(read.map(\.1)), spread = 1.48 * middle(read.map { abs($0.0 - z) })
                let e = (0.006 * 0.006 + pow(0.004 * far * max(1, far / 2.5), 2) + max(spread * spread, 0.0144 * 0.0144) / Double(read.count)).squareRoot()
                fold({ exp(-0.5 * pow(($0 - z) / e, 2)) }, 1)
            }
            // details
            var d = DepthVotes(), n = 0
            for (p, s) in zip(room.points, room.sure) {
                let q = f.place(p); guard abs(q.z) < DepthVotes.reach, q.y > f.low + 0.05, q.y < top + 0.1 else { continue }
                let isIn = q.x > left + 0.02 && q.x < right - 0.02 && q.y < top - 0.02, isOut = !isIn && q.x > left - 0.3 && q.x < right + 0.3 && (q.x < left - 0.01 || q.x > right + 0.01 || q.y > top + 0.01)
                guard inside ? isIn : isOut else { continue }
                let e = simd_dot(f.out, s * f.out).squareRoot(); if e < 0.03 { d.add(q.z, sure: max(e, 0.004), weight: 0.004); n += 1 }
            }
            // edges
            let t = trust(upLooks), t2 = trust(levelLooks)
            func mine(_ s: Double) -> Bool { inside ? s > left + 0.03 && s < right - 0.03 : (s > left - 0.15 && s < left - 0.004) || (s > right + 0.004 && s < right + 0.15) }
            var e = DepthVotes(), h = DepthVotes()
            pairs(up.filter { mine($0.at) }, t, into: &e); pairs(level.filter { inside ? $0.at < top - 0.03 && $0.at > f.low + 0.05 : $0.at > top + 0.004 && $0.at < top + 0.15 }, t2, into: &h)
            for (q, w, least) in [(d, min(1.2, Double(n) / 10), 0.6), (e, 0.6, 3.0), (h, 0.45, 3.0)] { if let a = q.top(), a.height > least { for i in v.indices { v[i] += w * q.v[i] / a.height } } }
            var best = 0; for i in v.indices where v[i] > v[best] { best = i }
            var a = best, b = best
            while a > 0, v[a] > v[best] * 0.7 { a -= 1 }
            while b < v.count - 1, v[b] > v[best] * 0.7 { b += 1 }
            let wide = Double(b - a) * DepthVotes.step / 2 / 0.85, agree = v[best]
            return v[best] < 0.1 ? (0, 0.03) : (DepthVotes.z(best), max(0.004, wide) * (agree > 1.5 ? 0.8 : agree > 0.9 ? 1 : 1.6))
        }

        private func trust(_ l: [Look]) -> [Int: Double] { Dictionary(uniqueKeysWithValues: l.map { ($0.shot, $0.trust) }) }

        // MARK: which edge is the side

        /// How completely a line runs from `a` to `b`: 1 when every stretch that was seen shows it, near nothing when it
        /// stops short of an end or has a long gap, the way the edges of a panel or a pane do.
        func whole(_ l: Line, _ start: Double, _ a: Double, _ b: Double, _ ends: Double) -> Double {
            var sum = 0.0, seen = 0.0, gap = 0.0, worst = 0.0, first = (0.0, 0.0), last = (0.0, 0.0), all = 0.0
            for (p, v) in l.votes.enumerated() {
                let c = start + (Double(p) + 0.5) * Self.piece; guard c > a, c < b else { continue }
                all += 1; if v.isNaN { continue }
                let s = max(0, min(1, (v - 0.12) / 0.45)); sum += s; seen += 1
                if s < 0.3 { gap += Self.piece; worst = max(worst, gap) } else { gap = 0 }
                if c < a + ends { first.0 += s; first.1 += 1 }; if c > b - ends { last.0 += s; last.1 += 1 }
            }
            guard all > 0, seen / all > 0.3 else { return 0 }
            func end(_ e: (Double, Double)) -> Double { e.1 < 1 ? 0.8 : min(1, 0.15 + e.0 / e.1 / 0.6) }
            return sum / seen * min(1, 0.6 + seen / all) * end(first) * end(last) * max(0.25, min(1, 1.45 - worst / 0.20))
        }

        /// Where one side can be: the odds of every millimetre.
        struct Spot { var start: Double, odds: [Double], at: Double, photos: Int }

        /// Weighs every line at its distance from every place the side could be (see Pattern). `out`: which way is outwards,
        /// `reach`: how far inwards of `around` to begin, `guess`: where the side usually is from the scanner's, and how closely;
        /// `start`, `a`, `b`, `ends`: the stretch the line should run along.
        func spot(_ lines: [Line], _ w: [Double], _ d: Depths, out: Double, around: Double, reach: Int, guess: (Double, Double), start: Double, _ a: Double, _ b: Double, ends: Double) -> Spot {
            let n = 290, from = around - Double(reach) * 0.001, bins = Pattern.bins, nb = bins.count - 1, deep = !recessed || d.front - d.back > 0.018, back = recessed ? d.back : d.front - 0.035
            var z = [Double](repeating: 0, count: n), shown: [(Double, [Int])] = []
            for l in lines {
                var there = whole(l, start, a, b, ends) * min(1, l.support / 0.6)
                if l.photos.count < 2 { there *= 0.6 }
                if l.error > 0.006 { there *= 0.006 / l.error }
                if there < 0.12 || l.strength < 0.8 { continue }
                shown.append((l.at, l.photos))
                // On the wall's face, or deeper?
                let bold = min(1, log2(max(1, l.strength)) / 4), dz = min(l.deep, 0.03), backSure = !recessed ? 0.016 : min(face.kind == "opening" ? 0.02 : 0.012, d.backSure)
                let sf = (0.007 * 0.007 + dz * dz + pow(min(0.012, d.frontSure), 2)).squareRoot(), sb = (0.007 * 0.007 + dz * dz + backSure * backSure).squareRoot()
                var pf = exp(-0.5 * pow((l.z - d.front - 0.004) / sf, 2)), pb = deep ? exp(-0.5 * pow((l.z - back - 0.004) / sb, 2)) : 0
                if deep, pf + pb > 1 { let t = pf + pb; pf /= t; pb /= t }
                for i in 0..<n {
                    let q = (l.at - from - Double(i) * 0.001) * out; guard q > bins[0], q <= bins[nb] else { continue }
                    var k = 0; while bins[k + 1] < q { k += 1 }
                    let j = 2 * k + (l.sign * out < 0 ? 2 * nb : 0)
                    for (c, p) in [(deep ? 1 : 0, pf), (2, pb)] where p >= 0.02 { let o = c * 4 * nb + j; z[i] += there * p * (w[o] + bold * w[o + 1]) }
                }
            }
            z = PhotoEdges.smooth(z, 2.5)
            for i in 0..<n { z[i] -= 0.5 * pow((Double(i - reach) * 0.001 - guess.0) / guess.1, 2) }
            let top = z.max()!, e = z.map { exp($0 - top) }, sum = e.reduce(0, +), odds = e.map { $0 / sum }, best = z.firstIndex(of: top)!
            var at = 0.0, m = 0.0; for i in max(0, best - 11)...min(n - 1, best + 11) { at += odds[i] * Double(i); m += odds[i] }
            at = from + at / m * 0.001
            return Spot(start: from, odds: odds, at: at, photos: Set(shown.filter { abs($0.0 - at) < 0.025 }.flatMap(\.1)).count)
        }

        /// The distance between two sides, with the ± that holds `hold` of the odds. `box`: the scanner's own width, when that is good to a few centimetres.
        private func between(_ a: Spot, _ b: Spot, hold: Double, box: Double? = nil) -> (at: Double, error: Double) {
            let n = a.odds.count; var c = [Double](repeating: 0, count: 2 * n - 1)
            for i in 0..<n where a.odds[i] > 1e-9 { for j in 0..<n { c[j - i + n - 1] += a.odds[i] * b.odds[j] } }
            let start = b.start - a.start - Double(n - 1) * 0.001; var at = b.at - a.at
            if let box { for i in c.indices { c[i] *= exp(-0.5 * pow((start + Double(i) * 0.001 - box) / 0.03, 2)) }; at = start + Double(c.firstIndex(of: c.max()!)!) * 0.001 }
            c = PhotoEdges.smooth(c, max(1, (0.002 * 0.002 + pow(0.004 * face.width, 2)).squareRoot() * 1000))
            return (at, PhotoEdges.holding(c, Int(((at - start) / 0.001).rounded()), hold))
        }

        func finish() -> Measured {
            let f = face, footed = f.low < 0.15
            var out = Measured(id: f.id, kind: f.kind)
            guard !upLooks.isEmpty, let side = Pattern.known[f.kind + " side"] else { out.why = "no photo shows it closely enough"; return out }
            var ls: [Line] = [], rs: [Line] = [], ts: [Line] = [], bs: [Line] = [], d = Depths(front: 0, back: 0, frontSure: 0.03, backSure: 0.03)
            for pass in 0..<2 {
                var back = depth(inside: true); let front = recessed ? depth(inside: false) : back
                // Behind an open doorway comes nothing for a while; its frame's far corner still shows.
                if f.kind == "opening" { back = (front.z - 0.125, 0.018) }
                out.back = back.z; out.backSure = back.sure; out.front = front.z; out.frontSure = front.sure
                // A frame's front corner lies up to a finger's width off the wall. A box's own corners are often a little
                // rounded, or belong to the side of its door.
                d = recessed ? Depths(front: front.z, back: back.z, frontSure: (front.sure * front.sure + 0.007 * 0.007).squareRoot(), backSure: back.sure)
                    : Depths(front: back.z, back: back.z - 0.03, frontSure: (back.sure * back.sure + 0.008 * 0.008).squareRoot(), backSure: 0.025)
                let reach = min(recessed ? Self.side : 0.17, 0.42 * f.width)
                ls = lines(up, upLooks, d, outward: -1, around: f.left, reach: reach, most: 20); rs = lines(up, upLooks, d, outward: 1, around: f.right, reach: reach, most: 20)
                ts = lines(level, levelLooks, d, outward: 1, around: f.high, reach: 0.22, most: 18)
                if pass == 1 { break }
                // Every photo's place is a little off still; the edges they share say how.
                func share(_ l: [Line], _ looks: inout [Look], _ t: inout [Trace]) {
                    guard let j = Joint(l.filter { $0.photos.count > 1 && $0.strength > 0.6 }, d, trust: trust(looks)) else { return }
                    t = t.map { q in j.nudges[q.shot].map { q.moved($0) } ?? q }
                    for i in looks.indices { if let u = j.nudges[looks[i].shot] { looks[i].from.x += u.side; looks[i].from.z += u.away } }
                }
                share(ls + rs, &upLooks, &up); share(ts, &levelLooks, &level)
            }
            if !footed { bs = lines(level, levelLooks, d, outward: -1, around: f.low, reach: 0.16, most: 18) }
            found = [ls, rs, ts, bs]
            // The noise of a depth is what `spot` wants, not the slack the lines were found with.
            d = Depths(front: out.front, back: out.back, frontSure: out.frontSure, backSure: out.backSure)
            var L = f.left, R = f.right, T = f.high, B = footed ? room.floor : f.low, head: Spot?, sill: Spot?, l: Spot!, r: Spot!
            for _ in 0..<2 {
                if let w = Pattern.known[f.kind + " top"] { head = spot(ts, w, d, out: 1, around: f.high, reach: 220, guess: (-0.05, 0.06), start: f.left - 0.24, L + 0.004, R - 0.004, ends: 0.055); if recessed { T = head!.at } }
                if !footed, let w = Pattern.known[f.kind + " sill"] { sill = spot(bs, w, d, out: -1, around: f.low, reach: 145, guess: (0, 0.05), start: f.left - 0.24, L + 0.004, R - 0.004, ends: 0.055); B = sill!.at }
                let (a, b, ends) = recessed ? (B + 0.015, T - 0.01, 0.095) : (room.floor + 0.135, f.high - 0.07, 0.06)
                l = spot(ls, side, d, out: -1, around: f.left, reach: 145, guess: (0, 0.045), start: f.low - Self.piece, a, b, ends: ends)
                r = spot(rs, side, d, out: 1, around: f.right, reach: 145, guess: (0, 0.045), start: f.low - Self.piece, a, b, ends: ends)
                L = l.at; R = r.at
            }
            let most = recessed ? 0.04 : 0.03, w = between(l, r, hold: f.kind == "door" || f.kind == "opening" ? 0.85 : 0.80, box: recessed ? nil : f.width)
            out.why = "the photos do not settle it"
            // A refrigerator's rounded corners and the dark gap beside it fooled the ± too often in made-up rooms: no width for those.
            if w.error <= most, min(l.photos, r.photos) > 1, f.kind != "fridge" { out.width = Size(m: w.at, error: max(0.01, w.error), photos: min(l.photos, r.photos)); out.along = (L + R) / 2; out.why = "" }
            if let head, head.photos > 1 {
                let far = middle(levelLooks.map(\.from.z)); var h = (at: head.at - room.floor, error: 0.0), n = head.photos
                if let sill { h = between(sill, head, hold: 0.8); n = min(n, sill.photos) }
                else { let i = Int(((head.at - head.start) / 0.001).rounded()); h.error = (pow(PhotoEdges.holding(PhotoEdges.smooth(head.odds, 4), i, 0.8), 2) + 0.01 * 0.01 + pow(0.007 * far, 2)).squareRoot() }
                if h.error <= 0.04, n > 1 { out.height = Size(m: h.at, error: max(0.01, h.error), photos: n); out.foot = sill.map { $0.at - room.floor } ?? 0; out.why = "" }
            }
            return out
        }
    }

    /// Spreads numbers out, `sd` steps wide.
    static func smooth(_ a: [Double], _ sd: Double) -> [Double] {
        let r = Int(3 * sd + 0.5); var k = (-r...r).map { exp(-0.5 * pow(Double($0) / sd, 2)) }; let t = k.reduce(0, +); k = k.map { $0 / t }
        return a.indices.map { i in var s = 0.0; for j in -r...r { s += k[j + r] * a[max(0, min(a.count - 1, i + j))] }; return s }
    }

    /// How far to both sides of step `i` one must go to hold `share` of the odds, metres.
    static func holding(_ odds: [Double], _ i: Int, _ share: Double) -> Double {
        let want = share * odds.reduce(0, +), n = odds.count; var h = 4, sum = 0.0
        for j in max(0, i - h)...min(n - 1, i + h) { sum += odds[j] }
        while sum < want, h < 140 { h += 1; if i - h >= 0 { sum += odds[i - h] }; if i + h < n { sum += odds[i + h] } }
        return Double(h) * 0.001
    }

    // MARK: what stands beside a side

    /// Round a door run a dozen parallel lines: the leaf, the gap beside it, the stop, the jamb, the lines of the casing.
    /// Which one is the side? All of them together say it. A table holds how much a line at a given distance from the
    /// supposed side speaks for it or against it; learned from made-up rooms whose true sizes are known (tests/edges/learn.py).
    /// Doors, windows and open doorways are measured between the jambs, at the wall's face; boxes across their front.
    enum Pattern {
        /// Distances outwards from the supposed side, metres.
        static let bins = [-130, -95, -60, -38, -25, -18, -14.5, -11.5, -8.5, -6, -4, -2, 0, 2, 4, 6, 8.5, 12, 17, 24, 34, 48, 66, 95].map { $0 / 1000 }
        /// Level (one level only; the wall's face; deeper) x outwards brighter, darker x distance x (there at all, how bold), in twentieths.
        static let known: [String: [Double]] = tables.compactMapValues { text in
            Data(base64Encoded: text).flatMap { $0.count == 3 * 4 * (bins.count - 1) ? $0.map { Double(Int8(bitPattern: $0)) * 0.05 } : nil }
        }
        private static let tables = [
        "door side": "+Pvd7dfm2OXc5+309v0DDBIcGB4fIiMjJCEiHh4aHhceDyAFGvwZ5xrqEPgH9fv76/bj8uXx4/P3AAMHDg4ODREQDQ4FCP8CAP8FAAgAFggVBxf/FAAY+xsCFxTk99zs5gXqBvUF/AMFCg0UFhkdGCMZJRgkFSISHg0dCSEDIfsc9hnrGO0ODRHo8vrx+fH86PXs+vX9+gH5BfcD+wL+/wX8DPsT/RcBFQIdEB0VHgsaBiXtGw0SLP763PDl7d7w9/sJCAkGDgwLDxASEhQUFBUUFhMXEg8OGBATAhH6C/b+7QDt+fUG/uT13+/j7QXrDfcJAAkNChIOFBAUEBIPDwsKCAUKAQj+DPwD/QL9Avz6DQb9",
        "door top": "Af/w9Onv5+7o7u3x7/P2+wYLERYZHx4lIScgJB0dIRgcCBz8DPMJ8AvvCfL88vr99vrv9uvz6/L+/woHEw8bFBkUGRUSEQoLAwb/AgUCBv4P/gkBFPwV8hD/FhH7/fT78v38/gIG+f/7AQEIDRAQERUUGBQaExoOGggjAiH4HPUG9Qv5BgAD/gD1+fz3/ez09ewBFBAdDxoSGBEOCQMI/wn+DQAQAhAEFAcTBg/+DP4R/BLzGu8TEQUB7PPp8ODq5vD/AgsHGQsZCBUJEw8SFxEfESMSIhEfFRcU/xzuCe7/7QPuAvHw+e/46fTY6QHtHPwXBRATDRsLGAwWCxAKCQwFDgQWCBAICgIB8gD29vz/8Q0F",
        "window side": "/f/8/gEAAAAFAwMBAwACAAEAAAAAAAAAAAAAAAAAAAAAAAAA/wD/AAEA/wAFAP3++vz+/gYG/wD/AP8A/wAAAAAAAAAAAAAAAAAAAAAA/wABAAMCBAX/Afz/Df78/+/37/vw+ff+9/36Af4HBQsHCgkJCAYHAwcACP4O/hQAGgEYAw8LFgYUDBMC9/3u++Dz5fbu9/f89v/3BQILBwwNDQ8LDwkOBw0FFQUW/yH3HPsIAQ/xAwYEIN/sAQktKhsaBQX6/vj98/r0+fj6/PsB/Qb+Cv8MABQCDQAMA/oA6/cLA/79AQXs9+DzAPwE9wcG+//4+/X5+vwB/wYDCwcOChIMFQ0UDBsMDwsHAwD87/YB+/QA",
        "window top": "///9/wAC/gD/AP8A/wD/AAAAAAAAAAAAAAAAAAAAAQECAQMBBAAJAP4A/gD+AP///v7+/v////8AAAAAAAAAAAEBAgIDAwMDAwMCAgEBAAD////////////////2+/wG/wnq+Oj48vr2+/7+CQMSCRoMHg0gDB8KHAgeBxsCFgED/wAC//wIBwH6+v3u+Ov46vj7BQ4OEAwWChIFEAMNAQoACAAHAgcDBwUOCgwEEf4O/A79D/0QGfj76fIWHwcH8fr3/fb99fz4/Pv9/f0A/QT+CQANAxcGHAcfBhkKCQwNAAsD+P37/u747vbu+e348vry+vX7AAENBxkOIhMmFSgWJhUiEBgKA/r9+wT5/fX5+AIA",
        "window sill": "/v/8/ggD/v/+//8A/wD/AP8AAAAAAAEAAgEDAQIBAgEBAP8A/v8BAP8A/v///wAA/wD///7//wAAAAAA/wAAAAAAAAAAAAAAAAAAAP8A/wABAAcCAQAHBgAB/P75/AAJ9QT0//0ABAIKBAsFBAMCAQEABP8I/wz/Df4K/Qj8/vv7/v4ACQATDBgH9/3u+d/y5fXw+Pj79/v1+vf8+wAEBBAIGgwgDSAMIw4hDAwHDggXCg/7CfcCCPL45vEVHfcC6fbz+/X8+v4HAxAHGQohCyULJQoiCSQKEQL3+ub25PXj9un2+gP9//P+/P//APv/+P75/vr+/v8B/wUACgANAA0ACgAGAAMAAQL+AAYH/wIFCf8E",
        "opening side": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADw+Obq2+Tf6erz9f36AgIQESQPJBQpGCkZJRkdFhIcCxb6HfIR6QfyDuoP8AHu8/zv+ur46Pj3/vX97/vq+O/69/z8/AH7BvsK/A3+DwETBBsOHRAWCg76CgcND/Ly4ufw8/gC/P4FAgYBDQUUDBYQGhUbGBsZGRkWFxQWEBcDCPj19PL56eLs6vD+//j8+Pz5/v4AAgAE/wb/BP8E/wQABAEFAgYCBgMFAgYD/AHw+vr9/QMBBP7/",
        "opening top": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD1++r15vP1D/YQ9APz//sBDggaDCQQKRErEigQIQseBRf9E/0H9vv1APT4/Pr8/f8CCfD96vf4/QIB/wD8/gD///4E/wj/CwAMAgsDDAYNCBMCGPgR/AgGDv4KIvv88fLw8urt7/H19vj5AwIQDhYUGxkcGx0eHR4YGRETAQT09vz6CfsA6fz09/P8/QID+/7+BPn+/f/9//3//f/+//7///8AAAEAAgAEAQkCCAIE/gX6EgQF/AkF",
        "fridge side": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD1+enw5PDm8erz8vn4/QQEDgkTDBcOGxAdER8SHhEkFSARGQ0EBPz/8fbo8ebu7fLk7OPs8/j3/QsKEhAbFh4VHxYgFhwUFhAQCwoHAwAHA/n78PTw8ezx7vLn7/v+9vvx+fP6+v3/AQADAgQDAgMBAwADAAQABQEGAgcCCAQGBAoK/gAA/fwCDQTz9/H17PX9/wcGCggICAsNDxAQDxEPDw0MCAgDBP//+v/69/b29vD08Pb1+Pr8",
        "fridge top": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAPf58vb09/f5+vv6/Pz9AQAJBxQQIBoqIS4kKyEoHR4WCQb4+fD07fLs8ejuAAD+//z+/P79/v7//f7//wQCBwQLBg0IDAgKBwYEBAIBAAD/AP/8/vr9+vz3+wAA+fv09/j7+fz7/Pv8/P39/gAAAwIKBxMPHRclHS8jNicpHAIB8fXv9O3y6vAAAP///f/9//7//v/+////AQEEAgYDBwQHBAYDBAICAQMBBQEGAv///P77/vn9",
        "oven side": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADu9Pb74Onq8QH3BPkF+Af6DAAMBA8KExEYGB0cHh0iIR4eFRgGC/j+6fL38vPo+fn96//r5/Ts/PX8+P38/wEBCAQOCBQLGQ4dER0RGxAaEwsMAQz/CPT5B+/s9fX37+7z9fv8CAAHAggDBwMGBAUGCAsMDxAUFBYVFhMSEhMCB/r/9vvw+BzxC+kH/PDy+Pf1+gMLCQ4HCgsMEA8SDhMOEgsPCAoEBQH//fv8+Pz1/Pf99Pgm8ATz",
        "dishwasher side": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD0+OXr4Ofo8O72+wH+BQAIBAkHCwwPExUaGiIeJR8kGSwbHgsR/gH45/EP5vXt+/vx8Orw8fgFCQsPCA0KEQ0SDBAMDgwLDQcNBQ0FDwUUDBEL/P35+wX3Ee335fn78PX3+vX6/f4AAf4A/wEBAwMEBgcKCw8OEhASEBYRDwoHAQUAAP76+QPzAPX6+/v7+/n9AP39/f/9AP8BAwQGBgoJDgsPDQ4MCwoHBwID/P36+/0A+foX/gj2",
        ]
    }
}

// MARK: - The whole way: photos in, sizes out

extension PhotoEdges {
    /// Measures what `job` asks for (roomprint-core.js writes it: `edgesJob`) in the photos of a scan, and gives back the
    /// text of edges.json. Nothing in the folder is changed. It takes seconds: call it off the main thread. `progress`
    /// hears 0 to 1; `stop` is asked before every photo, and answering true ends it with `Failure.cancelled`.
    static func measure(_ folder: URL, job: Data, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws -> Data {
        guard var job = try? JSONDecoder().decode(Job.self, from: job) else { throw Failure.unreadable }
        // A photo that is gone, or breaks off in the middle, is left out as if it had never been taken.
        job.photos.removeAll { !Whole.picture(folder.appendingPathComponent($0.file)) }
        let found = try work(folder, job, progress: progress, stop: stop)
        return Data(text(found, job).utf8)
    }

    /// Everything found in one scan.
    struct Found { var room: Placed, faces: [Work], measured: [Measured], settling: Settling, seconds: [Double] }

    static func work(_ folder: URL, _ job: Job, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws -> Found {
        var clock = Date(), spent: [Double] = []; func lap() { spent.append(Date().timeIntervalSince(clock)); clock = Date() }
        func go(_ done: Double) throws { if stop?() == true { throw Failure.cancelled }; progress?(done) }
        let shots = job.photos.enumerated().compactMap { Shot($1, index: $0, long: 1440) }, count = Double(shots.count)
        guard shots.count == job.photos.count, shots.count > 2 else { throw Failure.unreadable }
        guard shots.contains(where: { $0.depth != nil }) else { throw Failure.noDepth }
        // First time through the photos: where was each one really taken from?
        let known = Lens.known(job.device)
        let s: Settling = try {
            let m = Matcher(shots: shots, lens: known.lens)
            for (j, p) in job.photos.enumerated() {
                try go(0.55 * Double(j) / count)
                autoreleasepool {
                    guard let g = gray(folder.appendingPathComponent(p.file)) else { return }          // it stays where the phone thinks it was, and shows nothing
                    m.add(j, g, p.depth.flatMap { DepthMap.read(folder, $0) })
                }
            }
            lap(); try go(0.55)
            return settle(shots, m.cameras, known.lens, known.sure, m.details, m.found)
        }()
        lap(); try go(0.62)
        let room = Placed(shots: shots, cameras: s.cameras, lens: s.lens)
        room.learn(s)
        // Second time: the edges of everything to be measured.
        var works: [Work] = []
        func face(_ id: String, _ kind: String, _ c: [Double], _ yaw: Double, _ w: Double, _ h: Double, _ d: Double, _ recessed: Bool) {
            guard c.count == 3, w > 0.3, h > 0.3, Pattern.known[kind + " side"] != nil else { return }
            let r = yaw * .pi / 180, n = V3(sin(r), 0, cos(r))
            let f = Face(id: id, kind: kind, origin: V3(c[0], 0, c[2]) + n * d / 2, across: V3(cos(r), 0, -sin(r)), out: n, width: w, low: c[1] - h / 2, high: c[1] + h / 2)
            if let k = Work(f, room, recessed: recessed) { works.append(k) }
        }
        for o in job.openings { face(o.id, o.kind, o.center, o.yaw, o.width, o.height, 0, true) }
        for b in job.boxes where b.size.count == 3 { face(b.id, b.kind, b.center, b.yaw, b.size[0], b.size[1], b.size[2], false) }
        for i in shots.indices {
            try go(0.62 + 0.35 * Double(i) / count)
            let mine = works.filter { $0.sees.contains(i) }; if mine.isEmpty { continue }
            autoreleasepool {
                guard let g = gray(folder.appendingPathComponent(job.photos[i].file)) else { return }
                let d = job.photos[i].depth.flatMap { DepthMap.read(folder, $0) }
                for w in mine { w.add(i, g, d) }
            }
        }
        lap()
        var measured: [Measured] = []
        for (k, w) in works.enumerated() { try go(0.97 + 0.03 * Double(k) / Double(works.count)); measured.append(w.finish()) }
        lap(); progress?(1)
        return Found(room: room, faces: works, measured: measured, settling: s, seconds: spent)
    }

    /// edges.json, always in the same order, lengths to a tenth of a millimetre.
    private static func text(_ f: Found, _ job: Job) -> String {
        func n(_ v: Double, _ places: Int = 4) -> String { let s = String(format: "%.\(places)f", v); return Double(s) == 0 ? "0" : s }
        func size(_ s: Size) -> String { "{\"m\": \(n(s.m)), \"error\": \(n(s.error)), \"photos\": \(s.photos)}" }
        func list(_ ids: Set<String>) -> String {
            let rows = f.measured.filter { ids.contains($0.id) && ($0.width != nil || $0.height != nil) }.map { m -> String in
                var parts: [String] = []
                if let w = m.width { parts += ["\"width\": " + size(w), "\"along\": " + n(m.along)] }
                if let h = m.height { parts += ["\"height\": " + size(h), "\"foot\": " + n(m.foot)] }
                let id = String(decoding: (try? JSONEncoder().encode(m.id)) ?? Data("\"\"".utf8), as: UTF8.self)
                return "    \(id): {" + parts.joined(separator: ", ") + "}"
            }
            return rows.isEmpty ? "{}" : "{\n" + rows.joined(separator: ",\n") + "\n  }"
        }
        let l = f.settling.lens
        return """
        {
          "version": \(version),
          "photos": \(job.photos.count),
          "lens": {"focal": \(n(l.focal, 5)), "x": \(n(l.x, 2)), "y": \(n(l.y, 2)), "bend1": \(n(l.bend1, 5)), "bend2": \(n(l.bend2, 5))},
          "openings": \(list(Set(job.openings.map(\.id)))),
          "boxes": \(list(Set(job.boxes.map(\.id))))
        }

        """
    }
}
