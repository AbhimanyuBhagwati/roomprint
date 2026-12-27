import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

// Made-up rooms whose every size is known, photographed by a made-up phone with a phone's faults:
// a bent lens, hand shake, positions that are a little off, depth maps that smear and are fooled by steel.

typealias V3 = SIMD3<Double>
typealias F3 = SIMD3<Float>

/// Dice that always fall the same way for the same seed.
struct Dice {
    var s: UInt64
    init(_ seed: Int) { s = UInt64(truncatingIfNeeded: seed) &* 0x9E3779B97F4A7C15 | 1; for _ in 0..<4 { _ = next() } }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s &* 0x2545F4914F6CDD1D }
    mutating func one() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func from(_ a: Double, _ b: Double) -> Double { a + (b - a) * one() }
    mutating func bell(_ sd: Double) -> Double { (-2 * log(max(1e-12, one()))).squareRoot() * cos(2 * .pi * one()) * sd }
    mutating func yes(_ p: Double) -> Bool { one() < p }
    mutating func pick<T>(_ a: [T]) -> T { a[min(a.count - 1, Int(one() * Double(a.count)))] }
}

@inline(__always) func hash(_ x: Int32, _ y: Int32, _ s: UInt32) -> Float {
    var h = UInt32(bitPattern: x) &* 374761393 &+ UInt32(bitPattern: y) &* 668265263 &+ s &* 2246822519
    h = (h ^ (h >> 13)) &* 1274126177; h ^= h >> 16
    return Float(h & 0xffff) / 65535
}
/// Soft random hills, 0...1.
@inline(__always) func hills(_ x: Float, _ y: Float, _ s: UInt32) -> Float {
    let a = x.rounded(.down), b = y.rounded(.down), i = Int32(a), j = Int32(b); var u = x - a, v = y - b
    u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v)
    let p = hash(i, j, s), q = hash(i + 1, j, s), r = hash(i, j + 1, s), t = hash(i + 1, j + 1, s)
    return (p + (q - p) * u) * (1 - v) + (r + (t - r) * u) * v
}

/// How a surface looks.
struct Paint {
    enum Kind { case plain, planks, patches, steel, granite, louvre, glass, cloth }
    /// A darker or brighter rectangle with soft edges, in metres from the surface's middle.
    struct Mark { var x0: Float, x1: Float, y0: Float, y1: Float, gain: Float, soft: Float }
    var kind = Kind.plain, tone: Float = 200, seed: UInt32 = 1, marks: [Mark] = [], shift = SIMD2<Float>(0, 0), shiny = false, size: Float = 0.06
    @inline(__always) func at(_ x0: Float, _ y0: Float) -> Float {
        let x = x0 + shift.x, y = y0 + shift.y
        var c = tone
        switch kind {
        case .plain: c *= 0.985 + 0.03 * hills(x * 9, y * 9, seed)
        case .planks:
            let k = (x / 0.127).rounded(.down), along = y + 3 * hash(Int32(k), 7, seed), l = (along / 1.1).rounded(.down), q = hash(Int32(k), Int32(l), seed)
            c *= 0.80 + 0.36 * q + 0.10 * (hills(x * 90, y * 5, seed) - 0.5) + 0.10 * (hills(x * 30 + 9, y * 2, seed) - 0.5)
            let e = min(x - k * 0.127, (k + 1) * 0.127 - x), f = min(along - l * 1.1, (l + 1) * 1.1 - along); if e < 0.0012 || f < 0.0012 { c *= 0.62 }
        case .patches:
            let i = Int32((x / size).rounded(.down)), j = Int32((y / size).rounded(.down)); c *= 0.45 + 0.9 * hash(i, j, seed); c *= 0.94 + 0.12 * hills(x * 60, y * 60, seed)
        case .steel: c *= 0.72 + 0.34 * hills(x * 5 + 3, y * 0.8, seed) + 0.22 * hills(x * 14, y * 0.5 + 5, seed) + 0.02 * hash(Int32(x * 700), Int32(y * 40), seed)
        case .granite: c *= 0.86 + 0.20 * hills(x * 55, y * 55, seed) + 0.10 * hills(x * 170, y * 170, seed &+ 5) - (hash(Int32((x * 130).rounded(.down)), Int32((y * 130).rounded(.down)), seed) > 0.93 ? 0.3 : 0)
        case .louvre: let q = (y / 0.032) - (y / 0.032).rounded(.down); c *= 0.80 + 0.24 * q - (q < 0.16 ? 0.22 : 0)
        case .glass: c = min(252, c * (0.75 + 0.35 * hills(x * 2.2, y * 2.2 + 3, seed)) - (hills(x * 7, y * 7, seed &+ 3) > 0.66 ? 60 : 0))
        case .cloth: c *= 0.86 + 0.14 * hills(x * 25, y * 25, seed) + 0.10 * hills(x * 180, y * 180, seed)
        }
        for m in marks where x0 > m.x0 - m.soft && x0 < m.x1 + m.soft && y0 > m.y0 - m.soft && y0 < m.y1 + m.soft {
            let u = min((x0 - m.x0) / m.soft, (m.x1 - x0) / m.soft), v = min((y0 - m.y0) / m.soft, (m.y1 - y0) / m.soft), w = max(0, min(1, (min(u, v) + 1) * 0.5))
            c *= 1 + (m.gain - 1) * w
        }
        return c
    }
}

/// A flat rectangle in the room.
struct Sheet { var o: V3, u: V3, v: V3, hu: Double, hv: Double, n: V3, paint: Paint }

/// What the test asks about.
struct Truth { var id: String, kind: String, what: String, width: Double, height: Double?, left = V3.zero, right = V3.zero
    var json: [String: Any] { ["id": id, "kind": kind, "what": what, "width": width, "height": height ?? 0, "left": [left.x, left.y, left.z], "right": [right.x, right.y, right.z]] } }

final class World {
    var sheets: [Sheet] = [], truths: [Truth] = [], openings: [[String: Any]] = [], boxes: [[String: Any]] = [], walls: [[String: Any]] = []
    var solid: [(V3, Double)] = []          // where the camera must not stand: centre and radius
    let light: V3
    init(_ light: V3) { self.light = simd_normalize(light) }

    /// A box, turned about the upright: centre of its foot, how its width runs, how far it comes out. `faces`: which to draw.
    func box(_ c: V3, _ yaw: Double, _ w: Double, _ h: Double, _ d: Double, _ p: Paint, front: Paint? = nil, top: Paint? = nil) {
        let r = yaw * .pi / 180, a = V3(cos(r), 0, -sin(r)), n = V3(sin(r), 0, cos(r)), y = V3(0, 1, 0), m = c + y * (h / 2)
        sheets.append(Sheet(o: m + n * (d / 2), u: a, v: y, hu: w / 2, hv: h / 2, n: n, paint: front ?? p))
        sheets.append(Sheet(o: m - n * (d / 2), u: -a, v: y, hu: w / 2, hv: h / 2, n: -n, paint: p))
        sheets.append(Sheet(o: m + a * (w / 2), u: -n, v: y, hu: d / 2, hv: h / 2, n: a, paint: p))
        sheets.append(Sheet(o: m - a * (w / 2), u: n, v: y, hu: d / 2, hv: h / 2, n: -a, paint: p))
        sheets.append(Sheet(o: m + y * (h / 2), u: a, v: -n, hu: w / 2, hv: d / 2, n: y, paint: top ?? p))
        sheets.append(Sheet(o: m - y * (h / 2), u: a, v: n, hu: w / 2, hv: d / 2, n: -y, paint: p))
    }
}

/// The made-up phone.
struct Phone {
    var focal: Double, x: Double, y: Double, bend1: Double, bend2: Double       // what the lens does beyond the filed numbers
    var k: [Double]                                                              // the filed numbers, for the 1920 x 1440 sensor
    var device: String
    static let w = 1080, h = 1440
    var fx: Double { 0.75 * k[1] * (1 + focal) }
    var fy: Double { 0.75 * k[0] * (1 + focal) }
    var cx: Double { 0.75 * (1440 - k[3]) + x }
    var cy: Double { 0.75 * k[2] + y }
    /// The direction every half pixel looks in.
    func rays() -> [SIMD2<Float>] {
        let w = Self.w * 2, h = Self.h * 2; var out = [SIMD2<Float>](repeating: .zero, count: w * h)
        for j in 0..<h { for i in 0..<w {
            let a = ((Double(i) + 0.5) / 2 - cx) / fx, b = ((Double(j) + 0.5) / 2 - cy) / fy; var x = a, y = b
            for _ in 0..<5 { let r = x * x + y * y, s = 1 + r * (bend1 + r * bend2); x = a / s; y = b / s }
            out[j * w + i] = SIMD2(Float(x), Float(y))
        } }
        return out
    }
    func pixel(_ x: Double, _ y: Double) -> SIMD2<Double> { let r = x * x + y * y, s = 1 + r * (bend1 + r * bend2); return SIMD2(cx + fx * x * s, cy + fy * y * s) }
}

struct Pose { var right: V3, down: V3, ahead: V3, t: V3 }

/// One photo and its depth map.
func photograph(_ world: World, _ phone: Phone, _ rays: [SIMD2<Float>], _ pose: Pose, shake: SIMD2<Float>, blur: Float, gain: Float, curve: Float, dice: inout Dice, to photo: URL, _ depth: URL, _ sure: URL) {
    let W = Phone.w * 2, H = Phone.h * 2, n = W * H
    let z = UnsafeMutablePointer<Float>.allocate(capacity: n), who = UnsafeMutablePointer<Int16>.allocate(capacity: n); defer { z.deallocate(); who.deallocate() }
    z.initialize(repeating: 50, count: n); who.initialize(repeating: -1, count: n)
    func cam(_ v: V3) -> F3 { F3(Float(simd_dot(v, pose.right)), Float(simd_dot(v, pose.down)), Float(simd_dot(v, pose.ahead))) }
    struct Seen { var p: F3, u: F3, v: F3, n: F3, d: Float, light: Float }
    var seen: [Seen] = []; seen.reserveCapacity(world.sheets.count)
    rays.withUnsafeBufferPointer { ray in
        for (i, s) in world.sheets.enumerated() {
            let p = cam(s.o - pose.t), u = cam(s.u), v = cam(s.v), nn = cam(s.n), d = simd_dot(p, nn)
            seen.append(Seen(p: p, u: u, v: v, n: nn, d: d, light: Float(0.87 + 0.13 * simd_dot(s.n, world.light))))
            guard d < -0.001 else { continue }                  // turned away
            // Which part of the picture it can be in.
            var x0 = Double(W), x1 = 0.0, y0 = Double(H), y1 = 0.0, behind = 0
            for a in [-1.0, 1] { for b in [-1.0, 1] {
                let c = p + u * Float(a * s.hu) + v * Float(b * s.hv)
                if c.z < 0.08 { behind += 1; continue }
                let X = Double(c.x / c.z), Y = Double(c.y / c.z), q = X * X + Y * Y > 1.6 ? SIMD2(X * 3000, Y * 3000) : phone.pixel(X, Y)
                x0 = min(x0, q.x * 2); x1 = max(x1, q.x * 2); y0 = min(y0, q.y * 2); y1 = max(y1, q.y * 2)
            } }
            if behind == 4 { continue }
            if behind > 0 { x0 = 0; x1 = Double(W); y0 = 0; y1 = Double(H) }
            let i0 = max(0, Int(x0) - 50), i1 = min(W - 1, Int(x1) + 50), j0 = max(0, Int(y0) - 50), j1 = min(H - 1, Int(y1) + 50)
            guard i0 < i1, j0 < j1 else { continue }
            let pu = simd_dot(p, u), pv = simd_dot(p, v), hu = Float(s.hu), hv = Float(s.hv), id = Int16(i)
            for j in j0...j1 { let row = j * W; for k in i0...i1 {
                let r = ray[row + k], den = r.x * nn.x + r.y * nn.y + nn.z
                if den > -1e-6 { continue }
                let t = d / den
                if t >= z[row + k] || t < 0.05 { continue }
                let a = t * (r.x * u.x + r.y * u.y + u.z) - pu, b = t * (r.x * v.x + r.y * v.y + v.z) - pv
                if abs(a) <= hu && abs(b) <= hv { z[row + k] = t; who[row + k] = id }
            } }
        }
        // Colour, four looks a pixel.
        let w = Phone.w, h = Phone.h
        var g = [Float](repeating: 0, count: w * h)
        let rx = Float(pose.right.x), ry = Float(pose.right.y), rz = Float(pose.right.z), dx = Float(pose.down.x), dy = Float(pose.down.y), dz = Float(pose.down.z), ax = Float(pose.ahead.x), ay = Float(pose.ahead.y), az = Float(pose.ahead.z), tx = Float(pose.t.x), ty = Float(pose.t.y), tz = Float(pose.t.z)
        for j in 0..<h { for i in 0..<w {
            var sum: Float = 0
            for dj in 0...1 { for di in 0...1 {
                let q = (2 * j + dj) * W + 2 * i + di, k = Int(who[q]); if k < 0 { sum += 30; continue }
                let r = ray[q], t = z[q], e = seen[k], P = F3(r.x * t, r.y * t, t) - e.p
                // Light falls unevenly across a room, but without a step where two boards meet.
                let X = tx + r.x * t * rx + r.y * t * dx + t * ax, Y = ty + r.x * t * ry + r.y * t * dy + t * ay, Z = tz + r.x * t * rz + r.y * t * dz + t * az
                sum += world.sheets[k].paint.at(simd_dot(P, e.u), simd_dot(P, e.v)) * e.light * (0.84 + 0.30 * hills(X * 0.9 + Z * 0.55, Y * 1.1 + Z * 0.35, 4711))
            } }
            g[j * w + i] = sum / 4
        } }
        // The lens is never quite sharp, and hands are never quite still.
        func soften(_ a: inout [Float], _ s: Float) {
            let r = 2, k = (-r...r).map { exp(-Float($0 * $0) / (2 * s * s)) }, t = k.reduce(0, +); var b = a
            for j in 0..<h { for i in r..<(w - r) { var q: Float = 0; for m in -r...r { q += k[m + r] * a[j * w + i + m] }; b[j * w + i] = q / t } }
            for j in r..<(h - r) { for i in 0..<w { var q: Float = 0; for m in -r...r { q += k[m + r] * b[(j + m) * w + i] }; a[j * w + i] = q / t } }
        }
        soften(&g, blur)
        let len = simd_length(shake)
        if len > 0.4 {
            let steps = min(15, Int(len * 1.5) + 2), b = g
            for j in 8..<(h - 8) { for i in 8..<(w - 8) {
                var q: Float = 0
                for m in 0..<steps { let f = Float(m) / Float(steps - 1) - 0.5, x = Float(i) + shake.x * f, y = Float(j) + shake.y * f, a = Int(x), c = Int(y), u = x - Float(a), v = y - Float(c), o = c * w + a
                    q += (b[o] * (1 - u) + b[o + 1] * u) * (1 - v) + (b[o + w] * (1 - u) + b[o + w + 1] * u) * v }
                g[j * w + i] = q / Float(steps)
            } }
        }
        // Every photo is exposed a little differently, and phones squeeze the bright end.
        for q in g.indices { var x = pow(max(0, g[q]) / 255 * gain, curve); if x > 0.72 { x = 0.72 + 0.28 * (1 - exp(-(x - 0.72) / 0.28)) }; g[q] = 255 * x }
        var noise = dice.next() | 1, bytes = [UInt8](repeating: 0, count: w * h)
        for q in g.indices { noise ^= noise << 13; noise ^= noise >> 7; noise ^= noise << 17; let e = Float(noise & 1023) + Float((noise >> 10) & 1023) + Float((noise >> 20) & 1023) + Float((noise >> 30) & 1023) - 2046; bytes[q] = UInt8(max(0, min(255, g[q] + e * 0.0034 + 0.5))) }
        bytes.withUnsafeMutableBytes { raw in
            let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            let out = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(out, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary); CGImageDestinationFinalize(out)
        }
        // The depth map: coarse, smeared across edges, long far away, wrong on steel and black glass.
        let dw = 256, dh = 192; var m = [Float](repeating: 0, count: dw * dh), c = [UInt8](repeating: 2, count: dw * dh)
        let scale = Float(1 + dice.bell(0.005)), s1 = UInt32(truncatingIfNeeded: dice.next()), fault = Float(-0.035 + dice.bell(0.02)), slide: [Float] = [0.04, 0.12, 0.68, 0.12, 0.04]
        func at(_ u: Double, _ v: Double) -> (Float, Bool) {
            let x = Int((1440 - (v + 0.5 - 0.10) * 7.5) * 1.5), y = Int((u + 0.5 - 0.80) * 7.5 * 1.5), q = max(0, min(H - 1, y)) * W + max(0, min(W - 1, x))
            return (z[q], who[q] >= 0 && world.sheets[Int(who[q])].paint.shiny)
        }
        for v in 0..<dh { for u in 0..<dw {
            var a: Float = 0, lo: Float = 99, hi: Float = 0, shiny = false
            for (i, s) in slide.enumerated() { let p = at(Double(u + i - 2), Double(v)), q = at(Double(u), Double(v + i - 2)); a += s * (p.0 + q.0) / 2; lo = min(lo, p.0, q.0); hi = max(hi, p.0, q.0); shiny = shiny || p.1 }
            let far = max(0, min(1, (a - 2.2) / 1.0)), x = Float(u), y = Float(v)
            var e = a * scale * (1 + 0.012 * far) + 0.016 * (hills(x / 25, y / 25, s1) - 0.5) + a * 0.006 * (hills(x / 9, y / 9, s1 &+ 9) - 0.5)
            if shiny { e -= fault * (0.4 + 1.2 * hills(x / 30, y / 30, s1 &+ 3)) }
            m[v * dw + u] = e
            if a > 49 || a > 5 { c[v * dw + u] = 0 } else if hi - lo > 0.08 * a { c[v * dw + u] = hash(Int32(u), Int32(v), s1) < 0.6 ? 0 : 2 } else if shiny, hills(x / 12, y / 12, s1 &+ 7) > 0.55 { c[v * dw + u] = 1 }
        } }
        try! m.withUnsafeBytes { Data($0) }.write(to: depth); try! Data(c).write(to: sure)
    }
}
