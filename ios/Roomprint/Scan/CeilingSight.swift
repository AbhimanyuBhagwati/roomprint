import Foundation
import simd

/// Tells whether one depth map takes in the ceiling, while the scan is still running.
///
/// The ceiling's height is measured afterwards from the photos that saw it, so the scanner
/// counts them and asks for a look up only when none has for a while. A photo counts when
/// enough of its depth map lies on a surface that faces down, well above the camera: a wall
/// reaches as high but faces sideways, so it does not.
///
/// Tried on two real scans of 47 and 160 photos: this picks out 31 and 26 of them, and the
/// LiDAR check then used the ceiling in 31 and 27. (The rule before it, "the phone is tilted
/// up 25 degrees", found 0 and 4, and kept asking for a look up that was not needed.)
enum CeilingSight {
    /// The share of the depth map that has to be ceiling.
    static let share: Float = 0.04
    /// How far above the camera a surface has to be, in metres.
    static let above: Float = 0.5

    /// - Parameters:
    ///   - width, height: the depth map's size, as the sensor gives it (lying down)
    ///   - focal, centre: the camera's focal lengths and centre, in depth-map pixels
    ///   - pose: the camera in the scan's coordinates, y up; it looks along its own -z
    ///   - depth: metres at column u, row v
    ///   - confidence: 0 low, 1 medium, 2 high at column u, row v, when the phone gave one
    static func sees(width: Int, height: Int, focal: SIMD2<Float>, centre: SIMD2<Float>, pose: simd_float4x4,
                     depth: (Int, Int) -> Float, confidence: ((Int, Int) -> UInt8)?) -> Bool {
        let step = 8
        guard width > 2 * step, height > 2 * step, focal.x > 0, focal.y > 0 else { return false }
        // The world's "up" as the camera sees it: a point's height above the camera is its dot product with this.
        let up = SIMD3<Float>(pose.columns.0.y, pose.columns.1.y, pose.columns.2.y)
        func point(_ u: Int, _ v: Int) -> SIMD3<Float>? {
            let d = depth(u, v)
            // The same points the LiDAR check trusts: near enough, and the sensor sure of them.
            guard d > 0.2, d < 4.5, confidence.map({ $0(u, v) >= 2 }) ?? true else { return nil }
            return SIMD3((Float(u) - centre.x) / focal.x * d, -(Float(v) - centre.y) / focal.y * d, -d)
        }
        var sampled = 0, facingDown = 0
        var v = step / 2
        while v + step < height {
            var u = step / 2
            while u + step < width {
                sampled += 1
                if let here = point(u, v), simd_dot(here, up) >= above, let across = point(u + step, v), let down = point(u, v + step) {
                    let normal = simd_cross(across - here, down - here), length = simd_length(normal)
                    if length > 0, abs(simd_dot(normal, up)) / length >= 0.8 { facingDown += 1 }
                }
                u += step
            }
            v += step
        }
        return sampled > 0 && Float(facingDown) >= share * Float(sampled)
    }
}

/// When to ask for a look up at the ceiling: none of the first ten photos took it in, or about a room's
/// length has been walked since one last did. Nobody is asked for ever: under a ceiling that is too far
/// up for the sensor no photo will ever count, and other advice has to have its turn.
struct CeilingTip {
    /// Kept photos that take in the ceiling.
    private(set) var seen = 0
    private var walked: Float = 0
    private var asked: TimeInterval?          // since when it has been asked for
    private var rest = 0                      // not again before there are this many photos
    static let patience: TimeInterval = 14

    /// A photo was kept, `walked` metres on from the one before it.
    mutating func took(ceiling: Bool, walked far: Float) {
        if ceiling { seen += 1; walked = 0; asked = nil } else { walked += far }
    }
    /// Call only when the answer is shown: it keeps count of how long.
    mutating func wanted(photos: Int, now: TimeInterval) -> Bool {
        guard photos >= rest, seen == 0 ? photos >= 10 : walked > 5 else { asked = nil; return false }
        if let asked, now - asked > Self.patience {
            self.asked = nil
            walked = 0
            rest = photos + 40
            return false
        }
        if asked == nil { asked = now }
        return true
    }
}
