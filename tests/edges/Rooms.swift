import Foundation
import simd

/// One wall seen from inside the room: s runs to the right, y up, z out into the room.
struct WallFrame { var o: V3, yaw: Double, length: Double
    var a: V3 { V3(cos(yaw * .pi / 180), 0, -sin(yaw * .pi / 180)) }
    var n: V3 { V3(sin(yaw * .pi / 180), 0, cos(yaw * .pi / 180)) }
    func at(_ s: Double, _ y: Double, _ z: Double) -> V3 { o + a * s + V3(0, y, 0) + n * z }
}

final class Maker {
    var d: Dice, w: World, W: Double, D: Double, H: Double, frames: [WallFrame] = [], holes: [[SIMD4<Double>]] = [[], [], [], []]
    var wallTone: Float, trim: Paint, count: [String: Int] = [:], extra: [(V3, Double)] = []
    init(_ seed: Int) {
        d = Dice(seed * 7 + 3); W = d.from(4.4, 8.6); D = d.from(3.8, 6.8); H = d.from(2.36, 2.62)
        w = World(V3(d.from(-1, 1), d.from(0.4, 1), d.from(-1, 1))); wallTone = Float(d.from(165, 225)); trim = Paint(tone: Float(d.from(212, 236)), seed: 11)
        frames = [WallFrame(o: V3(0, 0, -D / 2), yaw: 0, length: W), WallFrame(o: V3(-W / 2, 0, 0), yaw: 90, length: D), WallFrame(o: V3(0, 0, D / 2), yaw: 180, length: W), WallFrame(o: V3(W / 2, 0, 0), yaw: 270, length: D)]
    }
    func name(_ kind: String) -> String { count[kind, default: 0] += 1; return "\(kind)-\(count[kind]!)" }
    /// A box against a wall: from s0 to s1, y0 to y1, z0 to z1.
    func put(_ f: WallFrame, _ s0: Double, _ s1: Double, _ y0: Double, _ y1: Double, _ z0: Double, _ z1: Double, _ p: Paint, front: Paint? = nil, top: Paint? = nil) {
        w.box(f.at((s0 + s1) / 2, y0, (z0 + z1) / 2), f.yaw, s1 - s0, y1 - y0, z1 - z0, p, front: front, top: top)
    }
    func face(_ f: WallFrame, _ s0: Double, _ s1: Double, _ y0: Double, _ y1: Double, _ z: Double, _ p: Paint) {
        w.sheets.append(Sheet(o: f.at((s0 + s1) / 2, (y0 + y1) / 2, z), u: f.a, v: V3(0, 1, 0), hu: (s1 - s0) / 2, hv: (y1 - y0) / 2, n: f.n, paint: p))
    }
    func opening(_ i: Int, _ kind: String, _ s: Double, _ width: Double, _ y0: Double, _ y1: Double, open: Bool = false, what: String, truth: (Double, Double?), wide: Double) {
        let id = name(kind), f = frames[i], e = d.bell(0.035), c = f.at(s + d.bell(0.025), (y0 + y1) / 2 + d.from(0, 0.04), d.bell(0.015))
        w.truths.append(Truth(id: id, kind: kind, what: what, width: truth.0, height: truth.1, left: f.at(s - truth.0 / 2, y0, 0), right: f.at(s + truth.0 / 2, y1, 0)))
        w.openings.append(["id": id, "kind": kind, "wall": "wall-\(i + 1)", "center": [c.x, c.y, c.z], "yaw": f.yaw + d.bell(0.4), "width": width + wide * d.one() + e, "height": y1 - y0 + d.from(0, 0.10), "open": open])
    }

    /// The boards round an opening, and what they do to the wall.
    func frame(_ i: Int, _ l: Double, _ r: Double, _ y0: Double, _ y1: Double, deep: Double, cased: Bool, sill: Bool) -> Double {
        let f = frames[i], jamb = 0.019, cw = d.from(0.057, 0.089), ct = d.from(0.010, 0.019), rv = d.from(0.003, 0.009)
        holes[i].append(SIMD4(l - jamb, r + jamb, sill ? y0 - jamb : 0, y1 + jamb))
        let b = cased ? trim : Paint(tone: wallTone, seed: 1)           // without casing the plaster itself turns the corner
        put(f, l - jamb, l, y0, y1 + jamb, -deep, 0, b); put(f, r, r + jamb, y0, y1 + jamb, -deep, 0, b); put(f, l, r, y1, y1 + jamb, -deep, 0, b)
        if sill { put(f, l - 0.03, r + 0.03, y0 - 0.022, y0, -deep, 0.03, trim) }
        guard cased else { return 0 }
        var p = trim; let h = Float(cw / 2)
        for _ in 0..<d.pick([0, 1, 2, 3, 3, 4]) { let q = Float(d.from(-0.92, 0.92)), e = Float(d.from(0.0008, 0.003)); p.marks.append(.init(x0: h * q - e, x1: h * q + e, y0: -9, y1: 9, gain: Float(d.yes(0.8) ? d.from(0.84, 0.97) : d.from(1.02, 1.05)), soft: Float(d.from(0.001, 0.004)))) }
        put(f, l - rv - cw, l - rv, sill ? y0 : 0, y1 + rv, 0, ct, p); put(f, r + rv, r + rv + cw, sill ? y0 : 0, y1 + rv, 0, ct, p)
        var q = trim; for m in p.marks { q.marks.append(.init(x0: -9, x1: 9, y0: m.x0, y1: m.x1, gain: m.gain, soft: m.soft)) }
        put(f, l - rv - cw, r + rv + cw, y1 + rv, y1 + rv + cw, 0, ct, q)
        if sill { put(f, l - rv - cw, r + rv + cw, y0 - 0.022 - cw, y0 - 0.022, 0, ct, q) }
        return cw + rv
    }
    /// A door leaf's own looks: flat, with panels, with louvres or with a pane.
    func leaf(_ f: WallFrame, _ l: Double, _ r: Double, _ y0: Double, _ y1: Double, _ z: Double, _ style: String, _ tone: Float) {
        let hw = Float((r - l) / 2), hh = Float((y1 - y0) / 2), stile = Float(d.from(0.095, 0.125)); var p = Paint(tone: tone, seed: 21)
        func ring(_ a: Float, _ b: Float, _ c: Float, _ e: Float) { let k: Float = 0.012, dark: Float = 0.80, pale: Float = tone > 200 ? 1.03 : 1.15
            p.marks += [.init(x0: a, x1: b, y0: e - k, y1: e, gain: dark, soft: 0.003), .init(x0: a, x1: b, y0: c, y1: c + k, gain: pale, soft: 0.003), .init(x0: a, x1: a + k, y0: c, y1: e, gain: dark + 0.06, soft: 0.003), .init(x0: b - k, x1: b, y0: c, y1: e, gain: pale, soft: 0.003)] }
        switch style {
        case "panels":
            let rows = d.pick([[0.22, 0.80, 1.0, 1.90], [0.22, 0.85, 0.98, 1.45, 1.57, 1.91]]), two = d.yes(0.6)
            for k in stride(from: 0, to: rows.count, by: 2) { let c = Float(rows[k]) / 2.03 * 2 * hh - hh, e = Float(rows[k + 1]) / 2.03 * 2 * hh - hh
                if two { ring(-hw + stile, -0.05, c, e); ring(0.05, hw - stile, c, e) } else { ring(-hw + stile, hw - stile, c, e) } }
        case "louvre":
            put(f, l, r, y0, y1, z - 0.034, z, p)
            for (a, b) in [(0.19, 0.76), (0.88, 1.88)] { face(f, l + 0.055, r - 0.055, y0 + a / 2.03 * (y1 - y0), y0 + b / 2.03 * (y1 - y0), z + 0.0005, Paint(kind: .louvre, tone: tone * 0.97, seed: 5)) }
            return
        case "glass":
            put(f, l, r, y0, y1, z - 0.04, z, p); let g = Paint(kind: .glass, tone: Float(d.from(90, 240)), seed: UInt32(d.from(1, 900))), a = Double(stile) + 0.01
            // the pane lies a little behind the wood round it
            face(f, l + a, r - a, y0 + 0.24, y1 - a, z + 0.0006, Paint(tone: tone * 0.72, seed: 3)); face(f, l + a + 0.012, r - a - 0.012, y0 + 0.252, y1 - a - 0.012, z + 0.0012, g); return
        default: break
        }
        put(f, l, r, y0, y1, z - 0.034, z, p)
        let knob = d.yes(0.5) ? l + 0.065 : r - 0.065; put(f, knob - 0.027, knob + 0.027, 0.90, 0.954, z, z + 0.055, Paint(tone: 90, seed: 4))
    }
    func door(_ i: Int, _ s: Double) {
        let f = frames[i], slab = d.pick([0.61, 0.66, 0.711, 0.762, 0.813, 0.864, 0.914]), high = d.pick([2.032, 2.032, 2.032, 1.98, 2.10]), push = d.yes(0.45)
        let l = s - slab / 2 - 0.003, r = s + slab / 2 + 0.003, top = 0.008 + high + 0.003, tone = d.yes(0.65) ? trim.tone * Float(d.from(0.955, 1.02)) : Float(d.from(45, 150))
        let cw = frame(i, l, r, 0, top, deep: 0.115, cased: true, sill: false), z = push ? -d.from(0.065, 0.095) : d.yes(0.75) ? -d.from(0.001, 0.008) : -d.from(0.008, 0.024)
        face(f, l - 0.01, r + 0.01, 0, top + 0.01, z - 0.03, Paint(tone: 38, seed: 2))
        // The gap round the leaf is in shadow from wherever one looks.
        let gap = Paint(tone: trim.tone * Float(d.from(0.3, 0.7)), seed: 2)
        for (a, b, c, e) in [(l, l + 0.0035, 0.0, top), (r - 0.0035, r, 0.0, top), (l, r, top - 0.0035, top), (l, r, 0.0, 0.009)] { face(f, a, b, c, e, z - 0.002, gap) }
        leaf(f, l + 0.003, r - 0.003, 0.008, 0.008 + high, z, d.pick(["panels", "panels", "flat", "glass"]), tone)
        if push {
            let t = d.from(0.009, 0.0135); put(f, l, l + t, 0, top, z + 0.0015, z + 0.037, trim); put(f, r - t, r, 0, top, z + 0.0015, z + 0.037, trim); put(f, l + t, r - t, top - t, top, z + 0.0015, z + 0.037, trim)
            for (a, b, c, e) in [(l + t, l + t + 0.002, 0.0, top - t), (r - t - 0.002, r - t, 0.0, top - t), (l + t, r - t, top - t - 0.002, top - t)] { face(f, a, b, c, e, z + 0.0008, Paint(tone: tone * Float(d.from(0.55, 0.85)), seed: 2)) }
            opening(i, "door", s, slab, 0, top, what: "set back", truth: (r - l, top), wide: cw)
        } else { opening(i, "door", s, slab, 0, top, what: "flush", truth: (r - l, top), wide: cw) }
    }
    func closet(_ i: Int, _ s: Double) {
        let f = frames[i], wide = d.pick([1.219, 1.143, 1.524, 0.914]), top = d.from(2.0, 2.06), l = s - wide / 2, r = s + wide / 2, tone = trim.tone * Float(d.from(0.95, 1.01)), style = d.pick(["louvre", "panels", "flat"])
        let cw = frame(i, l, r, 0, top, deep: 0.115, cased: true, sill: false)
        face(f, l, r, 0, top, -0.095, Paint(tone: 34, seed: 2))
        if d.yes(0.5) {                       // two that slide past each other
            let gap = d.from(0.004, 0.012), k = d.yes(0.5) ? 1.0 : -1.0, m = 0.0125
            face(f, l, r, top - gap, top, -0.030, Paint(tone: 60, seed: 2)); for q in [l, r - 0.003] { face(f, q, q + 0.003, 0, top, -0.029, Paint(tone: trim.tone * 0.5, seed: 2)) }
            leaf(f, k > 0 ? s - m : l + 0.001, k > 0 ? r - 0.001 : s + m, 0.012, top - gap, -0.028, style, tone); leaf(f, k > 0 ? l + 0.001 : s - m, k > 0 ? s + m : r - 0.001, 0.012, top - gap, -0.068, style, tone)
            opening(i, "door", s, wide, 0, top, what: "sliding", truth: (wide, top), wide: cw)
        } else {
            let n = wide > 1 ? 4 : 2, g = 0.003, one = (wide - Double(n + 1) * g) / Double(n), gap = d.from(0.004, 0.012)
            face(f, l, r, 0, top, -0.032, Paint(tone: trim.tone * Float(d.from(0.3, 0.6)), seed: 2))
            for k in 0..<n { leaf(f, l + g + Double(k) * (one + g), l + g + Double(k) * (one + g) + one, 0.015, top - gap, -0.03, style == "panels" ? "flat" : style, tone) }
            opening(i, "door", s, wide, 0, top, what: "folding", truth: (wide, top), wide: cw)
        }
    }
    func window(_ i: Int, _ s: Double) {
        let f = frames[i], wide = d.from(0.7, 1.5), y0 = d.from(0.75, 1.0), y1 = y0 + d.from(0.85, 1.25), l = s - wide / 2, r = s + wide / 2, z = -d.from(0.045, 0.09), b = d.from(0.04, 0.055)
        let cw = frame(i, l, r, y0, y1, deep: 0.115, cased: d.yes(0.8), sill: true), glass = Paint(kind: .glass, tone: Float(d.from(170, 250)), seed: UInt32(d.from(1, 900)))
        face(f, l, r, y0, y1, z - 0.012, glass); put(f, l, l + b, y0, y1, z - 0.03, z, trim); put(f, r - b, r, y0, y1, z - 0.03, z, trim); put(f, l + b, r - b, y0, y0 + b, z - 0.03, z, trim); put(f, l + b, r - b, y1 - b, y1, z - 0.03, z, trim)
        if d.yes(0.5) { let m = (y0 + y1) / 2; put(f, l + b, r - b, m - b / 2, m + b / 2, z - 0.03, z, trim) } else { put(f, s - b / 2, s + b / 2, y0 + b, y1 - b, z - 0.03, z, trim) }
        opening(i, "window", s, wide, y0, y1, what: "opening", truth: (wide, y1 - y0), wide: cw)
    }
    func doorway(_ i: Int, _ s: Double) {
        let f = frames[i], wide = d.from(0.8, 1.7), top = d.from(2.03, 2.15), l = s - wide / 2, r = s + wide / 2, cw = frame(i, l, r, 0, top, deep: 0.13, cased: d.yes(0.6), sill: false), back = -d.from(1.6, 3)
        face(f, l - 2.5, r + 2.5, 0, 2.5, back, Paint(tone: Float(d.from(70, 200)), seed: 41)); face(f, s - 0.5, s + 0.3, 1.1, 1.8, back + 0.02, Paint(kind: .patches, tone: 170, seed: 42))
        w.sheets.append(Sheet(o: f.at(s, 0, (back - 0.13) / 2), u: f.a, v: f.n, hu: wide / 2 + 2.5, hv: (-back - 0.13) / 2 + 0.14, n: V3(0, 1, 0), paint: Paint(kind: .planks, tone: 120, seed: 77)))
        opening(i, "opening", s, wide, 0, top, open: true, what: "between the jambs", truth: (wide, top), wide: cw)
    }

    /// A run of kitchen: refrigerator, cabinets, range, dishwasher.
    func kitchen(_ i: Int) {
        let f = frames[i], cab = Paint(tone: d.yes(0.7) ? Float(d.from(205, 235)) : Float(d.from(60, 130)), seed: 51), granite = Paint(kind: .granite, tone: Float(d.from(110, 215)), seed: 52), deep = 0.60, high = d.from(0.875, 0.89)
        var s = -f.length / 2 + d.from(0.05, 0.25); let end = f.length / 2 - 0.1
        func thing(_ kind: String, _ s0: Double, _ width: Double, _ height: Double, _ front: Double, _ truth: Double?, _ what: String) {
            let id = name(kind), dd = front + d.bell(0.02), c = f.at(s0 + width / 2 + d.bell(0.02), height / 2, (front + d.bell(0.02)) - dd / 2)
            w.truths.append(Truth(id: id, kind: kind, what: what, width: width, height: truth, left: f.at(s0, 0, front), right: f.at(s0 + width, truth ?? 0, front))); w.boxes.append(["id": id, "kind": kind, "label": kind, "center": [c.x, c.y, c.z], "yaw": f.yaw + d.bell(0.5), "size": [width + d.bell(0.025) + 0.01, height + d.from(0, 0.05), dd]])
        }
        func fridge() {
            let wide = d.pick([0.908, 0.832, 0.756]), tall = d.from(1.68, 1.80), front = d.from(0.74, 0.88), thick = 0.06, ch = d.from(0.003, 0.010), steel = Paint(kind: .steel, tone: Float(d.from(120, 185)), seed: 61, shiny: true), side = Paint(tone: Float(d.from(45, 120)), seed: 62)
            put(f, s, s + wide, 0.03, tall + 0.008, 0.05, front - thick, side); face(f, s + 0.01, s + wide - 0.01, 0, 0.08, front - 0.09, Paint(tone: 25, seed: 3))
            let split = d.from(0.6, 0.85), mid = s + wide / 2, g = 0.004, sd = d.yes(0.5) ? side : Paint(tone: steel.tone * 0.8, seed: 9)
            func slab(_ a: Double, _ b: Double, _ y0: Double, _ y1: Double) {      // corners a little rounded
                put(f, a + ch, b - ch, y0, y1, front - thick, front, sd, front: steel); put(f, a, b, y0, y1, front - thick, front - ch, sd, front: steel)
                for (q, k) in [(a + ch / 2, -1.0), (b - ch / 2, 1.0)] { let n = simd_normalize(f.a * k + f.n), u = simd_normalize(f.a - f.n * k); w.sheets.append(Sheet(o: f.at(q, (y0 + y1) / 2, front - ch / 2), u: u, v: V3(0, 1, 0), hu: ch * 0.7072, hv: (y1 - y0) / 2, n: n, paint: steel)) }
            }
            slab(s, s + wide, 0.09, split - g); slab(s, mid - g / 2, split, tall); slab(mid + g / 2, s + wide, split, tall)
            face(f, s + 0.01, s + wide - 0.01, 0.09, tall, front - thick + 0.001, Paint(tone: 22, seed: 3))
            if d.yes(0.7) { for q in [mid - 0.05, mid + 0.02] { put(f, q, q + 0.03, split + 0.1, split + 0.7, front + 0.02, front + 0.055, Paint(kind: .steel, tone: 170, seed: 64)) } }
            thing("fridge", s, wide, tall, front, tall, "front"); s += wide + d.from(0.01, 0.04)
        }
        func cupboard(_ wide: Double) {
            put(f, s, s + wide, 0.10, high, 0, deep - 0.02, cab); put(f, s, s + wide, 0, 0.10, 0, deep - 0.095, Paint(tone: cab.tone * 0.6, seed: 3))
            let n = wide > 0.55 ? 2 : 1, each = wide / Double(n)
            for k in 0..<n { let a = s + Double(k) * each + 0.002, b = a + each - 0.004; var p = cab; let hw = Float((b - a) / 2), t: Float = 0.057
                for (y0, y1) in [(0.105, high - 0.17), (high - 0.165, high - 0.012)] { p.marks = []; let hh = Float((y1 - y0) / 2)
                    p.marks = [.init(x0: -hw + t, x1: hw - t, y0: hh - t - 0.007, y1: hh - t, gain: 0.78, soft: 0.002), .init(x0: -hw + t, x1: -hw + t + 0.006, y0: -hh + t, y1: hh - t, gain: 0.84, soft: 0.002), .init(x0: hw - t - 0.005, x1: hw - t, y0: -hh + t, y1: hh - t, gain: 1.05, soft: 0.002)]
                    put(f, a, b, y0, y1, deep - 0.019, deep, p) }
                put(f, b - 0.04, b - 0.028, 0.5, 0.62, deep, deep + 0.03, Paint(tone: 60, seed: 3)) }
            face(f, s, s + wide, 0.10, high, deep - 0.018, Paint(tone: cab.tone * 0.35, seed: 3)); s += wide
        }
        func dishwasher() {
            let wide = 0.597, front = deep + d.from(-0.002, 0.018), steel = d.yes(0.7) ? Paint(kind: .steel, tone: Float(d.from(110, 180)), seed: 71, shiny: true) : Paint(tone: Float(d.from(30, 230)), seed: 72, shiny: true)
            face(f, s, s + wide + 0.008, 0, high, deep - 0.03, Paint(tone: 22, seed: 3)); put(f, s + 0.004, s + 0.004 + wide, 0.11, high - 0.012, deep - 0.05, front, Paint(tone: 60, seed: 5), front: steel); put(f, s + 0.06, s + wide - 0.05, high - 0.10, high - 0.08, front + 0.02, front + 0.045, Paint(kind: .steel, tone: 160, seed: 9))
            thing("dishwasher", s + 0.004, wide, high + 0.03, front, nil, "front"); s += wide + 0.008
        }
        func range() {
            let wide = d.pick([0.759, 0.759, 0.606]), front = deep + d.from(0.015, 0.05), steel = Paint(kind: .steel, tone: Float(d.from(120, 185)), seed: 81, shiny: true), a = s + 0.003, b = a + wide
            face(f, s, s + wide + 0.006, 0, high, deep - 0.05, Paint(tone: 22, seed: 3)); put(f, a, b, 0.05, 0.90, 0.02, front - 0.03, Paint(tone: 55, seed: 5)); put(f, a, b, 0.05, 0.22, front - 0.04, front, steel); put(f, a, b, 0.225, 0.76, front - 0.04, front, steel)
            face(f, a + 0.09, b - 0.09, 0.30, 0.66, front + 0.001, Paint(tone: 34, seed: 82, shiny: true)); put(f, a, b, 0.765, 0.90, front - 0.04, front - 0.004, steel); put(f, a + 0.05, b - 0.05, 0.70, 0.722, front + 0.025, front + 0.05, Paint(kind: .steel, tone: 180, seed: 9))
            for k in 0..<5 { let q = a + wide * (Double(k) + 0.7) / 5.4; put(f, q - 0.018, q + 0.018, 0.82, 0.856, front - 0.004, front + 0.03, Paint(tone: 200, seed: 4)) }
            put(f, a, b, 0.90, 0.92, 0.02, front - 0.004, Paint(tone: 40, seed: 83, shiny: true))
            thing("oven", a, wide, 0.92, front, nil, "front"); s += wide + 0.006
        }
        func counter(_ a: Double, _ b: Double) { if b > a { put(f, a, b, high, high + 0.032, 0, deep + 0.027, granite, top: granite); face(f, a, b, high + 0.032, high + 0.5, 0.008, Paint(kind: .granite, tone: 200, seed: 54)) } }
        if d.yes(0.5) { fridge() }
        var from = s; cupboard(d.from(0.35, 0.8)); let order = d.yes(0.5)
        if order { counter(from, s); range(); from = s } else { dishwasher() }
        cupboard(d.from(0.3, 0.75))
        if s + 0.8 < end { if order { dishwasher() } else { counter(from, s); range(); from = s } }
        if s + 0.95 < end, w.truths.contains(where: { $0.kind == "fridge" }) == false { if s + 1.4 < end { cupboard(0.4) }; counter(from, s); from = 1e9; s += 0.02; fridge() } else if s + 0.4 < end { cupboard(min(0.7, end - s)) }
        if from < 1e8 { counter(from, s) }
        // cabinets on the wall
        let u0 = -f.length / 2 + 1.25; if d.yes(0.8) { put(f, u0, min(end, u0 + 1.4), 1.40, 2.15, 0, 0.32, cab) }
    }

    func finish() {
        for (i, f) in frames.enumerated() {
            let p = Paint(tone: wallTone * Float(d.from(0.95, 1.03)), seed: UInt32(i + 1)), hs = holes[i].sorted { $0.x < $1.x }; var s = -f.length / 2
            func piece(_ a: Double, _ b: Double, _ y0: Double, _ y1: Double) { guard b > a + 1e-4, y1 > y0 + 1e-4 else { return }; var q = p; q.shift = SIMD2(Float((a + b) / 2), Float((y0 + y1) / 2)); face(f, a, b, y0, y1, 0, q) }
            for h in hs { piece(s, h.x, 0, H); piece(h.x, h.y, h.w, H); piece(h.x, h.y, 0, h.z); s = h.y }
            piece(s, f.length / 2, 0, H)
            // skirting boards between the openings
            var a = -f.length / 2; for h in hs where h.z < 0.1 { if h.x - 0.08 > a { put(f, a, h.x - 0.08, 0, 0.09, 0, 0.012, trim) }; a = h.y + 0.08 }; put(f, a, f.length / 2, 0, 0.09, 0, 0.012, trim)
            // pictures and switches where there is room
            for _ in 0..<5 { let c = d.from(-f.length / 2 + 0.3, f.length / 2 - 0.3), wide = d.from(0.2, 0.55), y = d.from(1.2, 1.6)
                if hs.allSatisfy({ c + wide / 2 + 0.12 < $0.x || c - wide / 2 - 0.12 > $0.y }) { put(f, c - wide / 2, c + wide / 2, y - wide * 0.4, y + wide * 0.4, 0, 0.02, Paint(tone: 40, seed: 3), front: Paint(kind: .patches, tone: Float(d.from(110, 200)), seed: UInt32(d.from(1, 9000)), size: Float(d.from(0.02, 0.06)))) } }
            w.walls.append(["id": "wall-\(i + 1)", "center": [f.o.x, H / 2, f.o.z], "yaw": f.yaw, "width": f.length, "height": H, "curved": false])
        }
        w.sheets.append(Sheet(o: V3(0, 0, 0), u: V3(1, 0, 0), v: V3(0, 0, -1), hu: W / 2 + 0.01, hv: D / 2 + 0.01, n: V3(0, 1, 0), paint: Paint(kind: .planks, tone: Float(d.from(95, 185)), seed: UInt32(d.from(1, 900)))))
        w.sheets.append(Sheet(o: V3(0, H, 0), u: V3(1, 0, 0), v: V3(0, 0, 1), hu: W / 2, hv: D / 2, n: V3(0, -1, 0), paint: Paint(tone: 235, seed: 9)))
        // a table with things on it, a rug, and clutter by the walls
        let tw = d.from(0.9, 1.5), td = d.from(0.6, 0.85), yaw = d.from(-20, 20), wood = Paint(kind: .planks, tone: Float(d.from(70, 190)), seed: 91), c = V3(0, 0, 0)
        w.box(c, yaw + 5, tw + 0.9, 0.006, td + 0.7, Paint(kind: .patches, tone: 150, seed: 93, size: 0.09)); w.box(c + V3(0, 0.71, 0), yaw, tw, 0.03, td, wood); w.box(c, yaw, 0.12, 0.71, 0.12, wood)
        for _ in 0..<4 { let p = V3(d.from(-tw / 3, tw / 3), 0.74, d.from(-td / 3, td / 3)); w.box(p, d.from(0, 90), d.from(0.06, 0.25), d.from(0.02, 0.25), d.from(0.06, 0.2), Paint(kind: .patches, tone: Float(d.from(70, 200)), seed: UInt32(d.from(1, 9000)), size: 0.03)) }
        for _ in 0..<8 { let i = Int(d.from(0, 3.99)), f = frames[i], s = d.from(-f.length / 2 + 0.3, f.length / 2 - 0.3), size = d.from(0.12, 0.45), z = d.from(0.05, 0.6) + size / 2
            if i == 0 { continue }; w.box(f.at(s, 0, z), f.yaw + d.from(-30, 30), size, d.from(0.15, 1.25), size, Paint(kind: d.pick([.patches, .cloth]), tone: Float(d.from(50, 200)), seed: UInt32(d.from(1, 9000)), size: 0.05)) }
    }

    static func room(_ seed: Int) -> Maker {
        let m = Maker(seed); m.kitchen(0)
        for i in 1...3 { let l = m.frames[i].length
            let spots = l > 6.2 ? [-l / 3 + m.d.bell(0.05), m.d.bell(0.05), l / 3 + m.d.bell(0.05)] : l > 3.6 ? [-l / 4 + m.d.bell(0.05), l / 4 + m.d.bell(0.05)] : [m.d.bell(0.2)]
            for s in spots { switch m.d.pick(i == 1 ? ["door", "door", "closet"] : i == 2 ? ["door", "window", "doorway", "closet"] : ["door", "window", "doorway"]) {
                case "door": m.door(i, s); case "closet": m.closet(i, s); case "window": m.window(i, s); default: m.doorway(i, s) } } }
        m.finish(); return m
    }

    /// Walks the phone through the room, writes the photos and what a scan says about them.
    func shoot(into dir: URL, seed: Int, photos n: Int) throws -> [String: Any] {
        var d = Dice(seed * 31 + 17); let own = d.yes(0.7)          // most rooms: the phone this file knows; the others: one it does not
        let phone = own ? Phone(focal: 0.0085 + d.bell(0.0015), x: d.bell(1.5), y: 1 + d.bell(1.5), bend1: 0.067 + d.bell(0.004), bend2: -0.092 + d.bell(0.006), k: [1335, 1335, 960, 722], device: "iPhone18,1")
            : Phone(focal: d.bell(0.005), x: d.bell(3), y: d.bell(3), bend1: d.bell(0.03), bend2: d.bell(0.04), k: [1360, 1360, 958, 719], device: "iPhone")
        let rays = phone.rays(), rx = W / 2 - 1.1, rz = D / 2 - 1.05, turn = d.yes(0.5) ? 1.0 : -1.0, start = d.from(0, 6.28), a1 = d.from(0, 6), a2 = d.from(0, 6), a3 = d.from(0, 6), near = d.from(0.45, 0.88)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); var list: [[String: Any]] = []
        for i in 0..<n {
            let q = Double(i) / Double(n), f = start + turn * q * 2 * .pi * 1.35, rad = near + 0.12 * sin(9 * q + a1), t = V3(rx * rad * cos(f) + d.bell(0.04), 1.48 + 0.07 * sin(20 * q + a2), rz * rad * sin(f) + d.bell(0.04))
            // looks outwards, swings to both sides, and across the room every now and then
            let swing = 1.15 * sin(q * 2 * .pi * 4 + a3) + (sin(q * 2 * .pi * 2 + a2) > 0.55 ? 2.6 : 0), head = atan2(sin(f) / rx, cos(f) / rz) + swing, pitch = -0.28 + 0.24 * sin(q * 2 * .pi * 5 + a1) + d.bell(0.03), roll = d.bell(0.025)
            let ahead = simd_normalize(V3(cos(pitch) * cos(head), sin(pitch), cos(pitch) * sin(head))), side = simd_normalize(simd_cross(ahead, V3(0, 1, 0))), under = simd_cross(ahead, side)
            let right = side * cos(roll) + under * sin(roll), down = under * cos(roll) - side * sin(roll), pose = Pose(right: right, down: down, ahead: ahead, t: t)
            let hand = min(9, -log(max(1e-6, d.one())) * 1.9), way = d.from(0, 6.28), id = String(format: "%03d", i + 1)
            photograph(w, phone, rays, pose, shake: SIMD2(Float(hand * cos(way)), Float(hand * sin(way))), blur: Float(d.from(0.5, 0.85)), gain: Float(exp(d.bell(0.16))), curve: Float(d.from(0.85, 1.25)), dice: &d, to: dir.appendingPathComponent("\(id).jpg"), dir.appendingPathComponent("\(id).f32"), dir.appendingPathComponent("\(id).u8"))
            // Where the phone thinks it was: a slow drift and a small error of each photo's own.
            let drift = V3(0.012 * sin(5 * q + a1), 0.006 * sin(4 * q + a2), 0.012 * sin(6 * q + a3)), dy = 0.005 * sin(4.5 * q + a2) + d.bell(0.0013), dr = V3(d.bell(0.0013), dy, d.bell(0.0013)), te = t + drift + V3(d.bell(0.004), d.bell(0.003), d.bell(0.004))
            func rot(_ v: V3) -> V3 { v + simd_cross(dr, v) + 0.5 * simd_cross(dr, simd_cross(dr, v)) }
            let R = rot(right), U = rot(down), A = rot(ahead)
            list.append(["id": id, "file": "\(id).jpg", "size": [1920, 1440], "k": phone.k, "m": [U.x, U.y, U.z, 0, R.x, R.y, R.z, 0, -A.x, -A.y, -A.z, 0, te.x, te.y, te.z, 1], "time": Double(i) * 0.6, "group": 0,
                         "true": [right, down, ahead, t].flatMap { [$0.x, $0.y, $0.z] }, "depth": ["file": "\(id).f32", "sure": "\(id).u8", "size": [256, 192], "offset": [-0.8, -0.1]]])
        }
        return ["version": 1, "device": phone.device, "ceiling": H, "photos": list, "walls": w.walls, "openings": w.openings, "boxes": w.boxes]
    }
}
