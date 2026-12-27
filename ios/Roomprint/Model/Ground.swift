import SceneKit
import UIKit
import simd

/// The floor as somebody who stands on it knows it: where the walls and the furniture are, how
/// far one can see from a place, and where there is room to stand.
struct Ground {
    private struct Side { var a: SIMD2<Float>; var b: SIMD2<Float> }
    private struct Block { var at: SIMD2<Float>; var x: SIMD2<Float>; var z: SIMD2<Float>; var half: SIMD2<Float>; var tall: Float }
    /// Walls and closed doors, and what else nobody can look over.
    private var sides: [Side] = []
    /// Where the floor ends.
    private var rim: [Side] = []
    private var blocks: [Block] = []
    private let outline: [SIMD2<Float>]
    private let bounds: [Float]
    /// How high the eyes of somebody in this room are.
    let eyes: Float
    /// Nobody stands closer to a wall or a cupboard than this.
    static let reach: Float = 0.35

    init(_ shape: RoomShape) {
        outline = shape.floor.outline.filter { $0.count >= 2 }.map { SIMD2(Float($0[0]), Float($0[1])) }
        bounds = shape.bounds
        eyes = max(0.8, min(1.6, shape.top - 0.4))
        rim = outline.indices.map { Side(a: outline[$0], b: outline[($0 + 1) % outline.count]) }
        for wall in shape.walls where wall.y0 < 1 {
            let a = wall.yaw * .pi / 180, along = SIMD2(cos(a), -sin(a)), middle = SIMD2(wall.at[0], wall.at[1])
            var from = wall.x0
            // An open doorway is a gap in it.
            for gap in wall.holes.filter({ $0.fill == nil && $0.y0 < 0.1 && $0.y1 > 1.7 }).sorted(by: { $0.x0 < $1.x0 }) {
                if gap.x0 > from { sides.append(Side(a: middle + along * from, b: middle + along * gap.x0)) }
                from = max(from, gap.x1)
            }
            if from < wall.x1 { sides.append(Side(a: middle + along * from, b: middle + along * wall.x1)) }
        }
        for thing in shape.things where thing.at[1] < 1 {
            let a = thing.yaw * .pi / 180
            let block = Block(at: SIMD2(thing.at[0], thing.at[2]), x: SIMD2(cos(a), -sin(a)), z: SIMD2(sin(a), cos(a)), half: SIMD2(thing.size[0], thing.size[2]) / 2, tall: thing.at[1] + thing.size[1])
            blocks.append(block)
            guard block.tall > eyes - 0.1 else { continue }
            let u = block.x * block.half.x, v = block.z * block.half.y, c = [block.at - u - v, block.at + u - v, block.at + u + v, block.at - u + v]
            for i in 0..<4 { sides.append(Side(a: c[i], b: c[(i + 1) % 4])) }
        }
    }

    /// Whether a place is on this floor.
    func has(_ p: SIMD2<Float>) -> Bool {
        var inside = false, j = outline.count - 1
        for i in outline.indices {
            let a = outline[i], b = outline[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
    /// How far it is from here to the nearest wall or piece of furniture.
    func room(at p: SIMD2<Float>) -> Float {
        var best = Float.greatestFiniteMagnitude
        for s in sides {
            let d = s.b - s.a, t = min(1, max(0, simd_dot(p - s.a, d) / max(1e-6, simd_length_squared(d))))
            best = min(best, simd_distance(p, s.a + d * t))
        }
        for b in blocks {
            let d = p - b.at, q = simd_max(simd_abs(SIMD2(simd_dot(d, b.x), simd_dot(d, b.z))) - b.half, .zero)
            best = min(best, simd_length(q))
        }
        return best
    }
    /// How far one can see from here, at the height of the eyes. Through a doorway that leads out of the scan there is nothing to see.
    func sight(from p: SIMD2<Float>, toward d: SIMD2<Float>, upTo most: Float = 12) -> Float {
        var best = most
        for s in sides + rim {
            let e = s.b - s.a, w = s.a - p, cross = d.x * e.y - d.y * e.x
            guard abs(cross) > 1e-6 else { continue }
            let t = (w.x * e.y - w.y * e.x) / cross, u = (w.x * d.y - w.y * d.x) / cross
            if t > 0, u >= 0, u <= 1 { best = min(best, t) }
        }
        return best
    }
    /// How far one can go from here before something stands in the way, high or low.
    private func way(from p: SIMD2<Float>, toward d: SIMD2<Float>, upTo most: Float) -> Float {
        var best = most
        for b in blocks {
            let w = p - b.at, o = SIMD2(simd_dot(w, b.x), simd_dot(w, b.z)), v = SIMD2(simd_dot(d, b.x), simd_dot(d, b.z))
            var near: Float = 0, far = best, met = true
            for a in 0..<2 {
                if abs(v[a]) < 1e-6 { if abs(o[a]) > b.half[a] { met = false; break }; continue }
                let s = (-b.half[a] - o[a]) / v[a], t = (b.half[a] - o[a]) / v[a]
                near = max(near, min(s, t)); far = min(far, max(s, t))
                if near > far { met = false; break }
            }
            if met { best = min(best, near) }
        }
        return best
    }
    /// Whether nothing stands between two places.
    func open(from a: SIMD2<Float>, to b: SIMD2<Float>) -> Bool {
        let far = simd_distance(a, b)
        return far < 0.01 || sight(from: a, toward: (b - a) / far, upTo: far + 1) >= far - 0.01
    }

    /// Where to stand first, and which way to look, to see the most of the place: `wide` is how much
    /// one sees at once, in radians. There is floor in front of one there, and not the back of a
    /// cupboard. Of two places that are as good, the one that looks the way `turn` does.
    func best(seeing wide: Float, turn: Float) -> (at: SIMD2<Float>, turn: Float) {
        let steps = 48, each = 2 * Float.pi / Float(steps), reach = max(1, Int((wide / 2 / each).rounded()))
        let ways = (0..<steps).map { SIMD2(-sin(Float($0) * each), -cos(Float($0) * each)) }
        var best: (score: Float, at: SIMD2<Float>, turn: Float)?
        for grid in [Float(0.35), 0.15] where best == nil {
            for x in stride(from: bounds[0] + grid / 2, to: bounds[2], by: grid) {
                for z in stride(from: bounds[1] + grid / 2, to: bounds[3], by: grid) {
                    let p = SIMD2(x, z)
                    guard has(p), room(at: p) >= Self.reach else { continue }
                    let far = ways.map { sight(from: p, toward: $0, upTo: 7) }, clear = ways.map { self.way(from: p, toward: $0, upTo: 1.8) }
                    // What stands where it can be seen.
                    var seen = [Float](repeating: 0, count: steps)
                    for b in blocks {
                        let d = b.at - p, l = simd_length(d)
                        guard l > 0.9, l < 7 else { continue }
                        let way = Int((atan2(-d.x, -d.y) / each).rounded() + Float(steps)) % steps
                        if far[way] > l - max(b.half.x, b.half.y) - 0.1 { seen[way] += 1 }
                    }
                    for way in 0..<steps {
                        var score: Float = 0, front: Float = 1.8
                        for i in -reach...reach { let k = (way + i + steps) % steps; score += far[k] * far[k] * each / 2 + seen[k] * 1.4; front = min(front, clear[k]) }
                        score *= 0.25 + 0.75 * front / 1.8
                        var off = abs(Float(way) * each - turn).truncatingRemainder(dividingBy: 2 * .pi)
                        if off > .pi { off = 2 * .pi - off }
                        score *= 1 - 0.18 * off / .pi
                        if score > best?.score ?? -1 { best = (score, p, Float(way) * each) }
                    }
                }
            }
        }
        guard let best else { return (SIMD2((bounds[0] + bounds[2]) / 2, (bounds[1] + bounds[3]) / 2), turn) }
        return (best.at, best.turn)
    }
    /// The place nearest to `p` where one can stand.
    func free(near p: SIMD2<Float>) -> SIMD2<Float>? {
        if has(p), room(at: p) >= Self.reach { return p }
        for r in stride(from: Float(0.1), through: 1.6, by: 0.1) {
            let n = max(8, Int(r * 40))
            var best: (SIMD2<Float>, Float)?
            for i in 0..<n {
                let a = Float(i) / Float(n) * 2 * .pi, q = p + SIMD2(cos(a), sin(a)) * r
                guard has(q) else { continue }
                let space = room(at: q)
                if space >= Self.reach, space > best?.1 ?? 0 { best = (q, space) }
            }
            if let best { return best.0 }
        }
        return nil
    }
}

extension RoomModel {
    /// Every wall there, as somebody among them sees them. Returns whether any is still on its way.
    func close(after seconds: Float) -> Bool {
        var moving = false
        let step = CGFloat(1 - exp(-seconds * 11))
        for wall in shape.walls {
            guard let part = node.childNode(withName: wall.id, recursively: false), part.opacity < 1 else { continue }
            if part.renderingOrder > 0 { part.renderingOrder = 0; for pane in part.childNodes { pane.renderingOrder = 0 } }
            part.opacity = 1 - part.opacity < 0.004 ? 1 : part.opacity + (1 - part.opacity) * step
            moving = true
        }
        return moving
    }
}
