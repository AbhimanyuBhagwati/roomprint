// Checks the scanner's "is the phone steady enough for a photo?" (ios/Roomprint/Scan/Steady.swift),
// its "does this photo take in the ceiling?" (ios/Roomprint/Scan/CeilingSight.swift)
// on depth maps made here by looking at a plain box of a room from known places, and its "which
// door has nobody looked at from the front yet?" (ios/Roomprint/Scan/DoorSight.swift). When a scan
// folder is named, that real scan is gone through too: which photos take the ceiling in, which
// doors and windows were seen well, and when the scanner would have asked for one.
//   tests/scanner.test.sh                 the checks
//   tests/scanner.test.sh SCAN-FOLDER     the checks, then that scan
import Foundation
import simd

@main
struct ScannerTest {
    static let width = 256, height = 192
    static let focal = SIMD2<Float>(193, 193), centre = SIMD2<Float>(128, 96)

    /// A phone held upright at `eye`, turned `yaw` degrees and tilted `pitch` degrees up.
    static func pose(eye: SIMD3<Float>, yaw: Float, pitch: Float) -> simd_float4x4 {
        let a = yaw * .pi / 180, p = pitch * .pi / 180
        let forward = SIMD3<Float>(sin(a) * cos(p), sin(p), -cos(a) * cos(p))
        let worldUp = SIMD3<Float>(0, 1, 0)
        // Held upright, the sensor's own "right" points up the room.
        let right = simd_normalize(abs(simd_dot(worldUp, forward)) > 0.999 ? SIMD3<Float>(sin(a), 0, -cos(a)) : worldUp - simd_dot(worldUp, forward) * forward)
        let back = -forward, upward = simd_cross(back, right)
        return simd_float4x4(SIMD4(right, 0), SIMD4(upward, 0), SIMD4(back, 0), SIMD4(eye, 1))
    }

    /// The depth map of a box of a room (floor at 0, walls 2.5 m either side and 3 m in front
    /// and behind) seen from `pose`.
    static func depths(_ pose: simd_float4x4, ceiling: Float) -> [Float] {
        let eye = SIMD3<Float>(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z)
        let x = SIMD3<Float>(pose.columns.0.x, pose.columns.0.y, pose.columns.0.z), y = SIMD3<Float>(pose.columns.1.x, pose.columns.1.y, pose.columns.1.z), z = SIMD3<Float>(pose.columns.2.x, pose.columns.2.y, pose.columns.2.z)
        var out = [Float](repeating: 0, count: width * height)
        for v in 0..<height { for u in 0..<width {
            let ray = x * ((Float(u) - centre.x) / focal.x) + y * (-(Float(v) - centre.y) / focal.y) - z
            var nearest = Float.infinity
            func plane(_ axis: Int, _ at: Float) { let t = (at - eye[axis]) / ray[axis]; if ray[axis] != 0, t > 0, t < nearest { nearest = t } }
            plane(1, 0); plane(1, ceiling); plane(0, -2.5); plane(0, 2.5); plane(2, -3); plane(2, 3)
            out[v * width + u] = nearest
        } }
        return out
    }

    static func sees(_ pose: simd_float4x4, ceiling: Float = 2.5, sure: UInt8? = 2) -> Bool {
        let d = depths(pose, ceiling: ceiling)
        return CeilingSight.sees(width: width, height: height, focal: focal, centre: centre, pose: pose,
                                 depth: { u, v in d[v * width + u] }, confidence: sure.map { s in { _, _ in s } })
    }

    /// Goes through a real scan photo by photo, with the doors and walls as they were in the end.
    static func replay(_ raw: [String: Any], _ photos: [[String: Any]], _ folder: URL) {
        func pose(_ d: [String: Any]) -> simd_float4x4? {
            guard let t = (d["transform"] as? [NSNumber])?.map({ $0.floatValue }), t.count == 16 else { return nil }
            return simd_float4x4(SIMD4(t[0], t[1], t[2], t[3]), SIMD4(t[4], t[5], t[6], t[7]), SIMD4(t[8], t[9], t[10], t[11]), SIMD4(t[12], t[13], t[14], t[15]))
        }
        var doors: [DoorSight.Door] = [], walls: [DoorSight.Wall] = [], ids: [String] = []
        for s in raw["surfaces"] as? [[String: Any]] ?? [] {
            guard let kind = s["category"] as? String, let p = pose(s), let size = (s["dimensions"] as? [NSNumber])?.map({ $0.floatValue }), size.count > 1 else { continue }
            if kind == "wall" {
                let mid = SIMD2(p.columns.3.x, p.columns.3.z), half = SIMD2(p.columns.0.x, p.columns.0.z) * size[0] / 2
                walls.append(DoorSight.Wall(a: mid - half, b: mid + half))
            } else if kind == "door" || kind == "window" {
                doors.append(DoorSight.Door(id: UUID(), isWindow: kind == "window", pose: p, size: SIMD2(size[0], size[1]))); ids.append(s["id"] as? String ?? "")
            }
        }
        var names: [String: String] = [:], measured: [String: [String]] = [:]
        if let data = try? Data(contentsOf: folder.appendingPathComponent("room.json")), let room = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for o in room["openings"] as? [[String: Any]] ?? [] {
                guard let id = o["id"] as? String, let scan = o["scanId"] as? String else { continue }
                names[scan] = id
                measured[scan] = (o["measured"] as? [String: [String: Any]] ?? [:]).filter { $0.value["by"] as? String == "photos" }.map(\.key).sorted()
            }
        }
        var sight = DoorSight(), said: [(Double, String)] = [], extra = 0
        sight.learn(doors, walls, now: -10)
        for (n, photo) in photos.enumerated() {
            guard let p = pose(photo), let k = (photo["intrinsics"] as? [NSNumber])?.map({ $0.floatValue }), let size = (photo["imageSize"] as? [NSNumber])?.map({ $0.floatValue }), let time = photo["time"] as? Double else { continue }
            let camera = DoorSight.Camera(pose: p, focal: SIMD2(k[0], k[1]), centre: SIMD2(k[2], k[3]), size: SIMD2(size[0], size[1]))
            if sight.wants(camera) { extra += 1 }
            sight.took(camera)
            let next = n + 1 < photos.count ? photos[n + 1]["time"] as? Double ?? time : time
            for t in stride(from: time, to: next, by: 0.1) { if n >= 10, let tip = sight.tip(camera, now: t), said.last?.1 != tip.words { said.append((t, tip.words)) } }
        }
        print("  doors and windows, and how many photos see each well:")
        for (n, door) in doors.enumerated() { print("    \(names[ids[n]] ?? "?"): \(sight.photos(of: door.id))" + ((measured[ids[n]] ?? []).isEmpty ? "" : ", measured in the photos: " + measured[ids[n]]!.joined(separator: " and "))) }
        print("  \(extra) photos helped one that was short of them. What it would have said:")
        for (t, words) in said { print(String(format: "    %4.0f s  ", t) + words) }
    }

    static func main() {
        var failed = 0, count = 0
        func check(_ name: String, _ got: Bool, _ want: Bool) {
            count += 1
            if got != want { failed += 1 }
            print((got == want ? "  ok   " : "  FAIL ") + name + (got == want ? "" : ": it said \(got)"))
        }
        let middle = SIMD3<Float>(0, 1.5, 0)
        check("held level in the middle of a room, the ceiling is in the top of the picture", sees(pose(eye: middle, yaw: 0, pitch: 0)), true)
        check("the same, turned to each side", [90, 180, 270].allSatisfy { sees(pose(eye: middle, yaw: $0, pitch: 0)) }, true)
        check("close to a wall and held level, only the wall is in the picture", sees(pose(eye: SIMD3(0, 1.5, -2.3), yaw: 0, pitch: 0)), false)
        check("looking down at the floor", sees(pose(eye: middle, yaw: 0, pitch: -35)), false)
        check("looking up", sees(pose(eye: middle, yaw: 40, pitch: 55)), true)
        check("looking straight up", sees(pose(eye: middle, yaw: 0, pitch: 90)), true)
        check("a ceiling the sensor is not sure of does not count", sees(pose(eye: middle, yaw: 0, pitch: 0), sure: 1), false)
        check("a phone that gives no confidence is taken at its word", sees(pose(eye: middle, yaw: 0, pitch: 0), sure: nil), true)
        check("a ceiling too far up for the sensor does not count", sees(pose(eye: middle, yaw: 0, pitch: 60), ceiling: 7), false)
        check("a low ceiling just over the phone does not count as one to measure from here", sees(pose(eye: SIMD3(0, 2.2, 0), yaw: 0, pitch: 0)), false)
        check("no depth at all", CeilingSight.sees(width: width, height: height, focal: focal, centre: centre, pose: pose(eye: middle, yaw: 0, pitch: 0), depth: { _, _ in 0 }, confidence: nil), false)

        // When a photo that is due is taken: frames ten times a second, `turning` in degrees a second.
        func taken(_ frames: [(due: Bool, turning: Float)]) -> [Int] {
            var steady = Steady()
            return frames.enumerated().filter { steady.take(due: $0.element.due, turning: $0.element.turning, now: Double($0.offset) / 10) }.map { $0.offset }
        }
        check("a steady phone takes a photo that is due at once", taken([(true, 5)]) == [0], true)
        check("a photo that is due waits for a calm moment", taken([(true, 45), (true, 38), (true, 12), (false, 8)]) == [2], true)
        check("after a second of steady turning it is taken anyway", taken(Array(repeating: (true, 35), count: 12)) == [10], true)
        check("a turn too fast for a clear picture is never taken", taken(Array(repeating: (true, 80), count: 40)).isEmpty, true)
        check("a view that is no longer wanted starts the wait afresh", taken(Array(repeating: (true, 35), count: 8) + [(false, 35)] + Array(repeating: (true, 35), count: 9)).isEmpty, true)
        check("nothing is taken when nothing is due", taken(Array(repeating: (false, 0), count: 20)).isEmpty, true)

        // Doors and windows. A door in the wall at z = -3 that faces into the room, one behind another wall, and a phone held upright.
        func door(_ x: Float, _ y: Float = 1.02, _ z: Float = -3, yaw: Float = 0, size: SIMD2<Float> = SIMD2(0.8, 2.04), window: Bool = false) -> DoorSight.Door {
            let a = yaw * .pi / 180
            return DoorSight.Door(id: UUID(), isWindow: window, pose: simd_float4x4(SIMD4(cos(a), 0, -sin(a), 0), SIMD4(0, 1, 0, 0), SIMD4(sin(a), 0, cos(a), 0), SIMD4(x, y, z, 1)), size: size)
        }
        func camera(_ x: Float, _ z: Float, yaw: Float = 0, pitch: Float = -8, y: Float = 1.45) -> DoorSight.Camera {
            DoorSight.Camera(pose: pose(eye: SIMD3(x, y, z), yaw: yaw, pitch: pitch), focal: SIMD2(1340, 1340), centre: SIMD2(960, 720), size: SIMD2(1920, 1440))
        }
        let front = door(0)
        check("a door is seen well from two metres in front of it", DoorSight.sees(front, camera(0, -0.9)), true)
        check("not from the side", DoorSight.sees(front, camera(2.2, -2.2, yaw: -70)), false)
        check("not from so near that its top is out of the picture", DoorSight.sees(front, camera(0, -2)), false)
        check("not from six metres away", DoorSight.sees(front, camera(0, 3)), false)
        check("not with the back to it", DoorSight.sees(front, camera(0, -0.9, yaw: 180)), false)
        check("from its other side it can be seen as well", DoorSight.sees(front, camera(0, -5.1, yaw: 180)), true)

        /// Somebody stands somewhere for so many seconds; what the scanner says then, asked ten times a second.
        func said(_ sight: inout DoorSight, _ at: DoorSight.Camera, from: Double, for seconds: Double) -> [DoorSight.Tip?] {
            stride(from: from, to: from + seconds, by: 0.1).map { sight.tip(at, now: $0) }
        }
        var sight = DoorSight()
        sight.learn([front], [], now: 0)
        check("a door that has only just turned up is not asked for yet", said(&sight, camera(1.5, -1.5, yaw: 90), from: 0, for: 2).allSatisfy { $0 == nil }, true)
        check("then it is, and the words say where it is", sight.tip(camera(1.5, -1.5, yaw: 45), now: 5)?.words == "Stand in front of the door on your left for a moment, to measure it.", true)
        check("the same with the phone turned round", [sight.tip(camera(1.5, -1.5, yaw: -45), now: 5.1)?.side == .ahead, sight.tip(camera(1.5, -1.5, yaw: 135), now: 5.2)?.side == .behind, sight.tip(camera(1.5, -1.5, yaw: -135), now: 5.3)?.side == .right].allSatisfy { $0 }, true)
        check("too near, it says to step back", sight.tip(camera(0, -2), now: 5.4)?.words == "Step back until the whole door is in the picture.", true)
        check("a photo of it would help", sight.wants(camera(0, -0.9)), true)
        for _ in 0..<DoorSight.enough { sight.took(camera(0, -0.9)) }
        check("with enough of them it is done", sight.wants(camera(0, -0.9)) || sight.tip(camera(1.5, -1.5, yaw: 90), now: 6) != nil, false)
        var moved = front; moved.pose.columns.3.x += 0.04
        sight.learn([moved], [], now: 7)
        check("the scanner may move it a little: the photos still count", sight.photos(of: front.id) == DoorSight.enough, true)

        sight = DoorSight()
        sight.learn([front], [DoorSight.Wall(a: SIMD2(-3, -3), b: SIMD2(3, -3)), DoorSight.Wall(a: SIMD2(-3, -1.5), b: SIMD2(3, -1.5))], now: 0)
        check("a door behind another wall is not asked for", sight.tip(camera(0, -0.9), now: 10) == nil, true)
        sight.learn([front], [DoorSight.Wall(a: SIMD2(-3, -3), b: SIMD2(3, -3))], now: 0)
        check("its own wall does not hide it", sight.tip(camera(0, -0.9), now: 10) != nil, true)
        check("one that nobody goes to is let be after a while", said(&sight, camera(1.5, -1.5, yaw: 90), from: 11, for: 20).filter { $0 != nil }.count < 130, true)
        check("and it is not asked for again", sight.tip(camera(1.5, -1.5, yaw: 90), now: 60) == nil, true)
        sight = DoorSight()
        sight.learn([front, door(1.6, 1.5, size: SIMD2(1, 1), window: true)], [], now: 0)
        let first = sight.tip(camera(0.5, -0.9), now: 10)
        check("with two of them near it does not hop from one to the other", first?.isWindow == false && sight.tip(camera(1.5, -0.9), now: 10.1)?.isWindow == false, true)
        check("no doors, nothing to ask for", { var none = DoorSight(); return none.tip(camera(0, 0), now: 3) == nil && !none.wants(camera(0, 0)) }(), true)

        // The look up at the ceiling: asked for, then let be.
        var tip = CeilingTip()
        check("no look at the ceiling is asked for in the first nine photos", (0..<10).map { tip.wanted(photos: $0, now: 0) }.contains(true), false)
        check("then it is", tip.wanted(photos: 10, now: 5), true)
        check("and for as long as a person needs", tip.wanted(photos: 14, now: 18), true)
        check("but not for ever: a ceiling too far up never counts", tip.wanted(photos: 20, now: 20), false)
        check("nor again at once", (21..<59).map { tip.wanted(photos: $0, now: Double($0)) }.contains(true), false)
        check("later once more", tip.wanted(photos: 61, now: 90), true)
        tip.took(ceiling: true, walked: 0.4)
        check("one photo of it is enough for now", tip.wanted(photos: 70, now: 92), false)
        for _ in 0..<13 { tip.took(ceiling: false, walked: 0.4) }
        check("after a room's length without it is asked for again", tip.wanted(photos: 83, now: 110), true)

        if CommandLine.arguments.count > 1 {
            // A real scan: the photos that take in the ceiling, next to those the LiDAR check used.
            let folder = URL(fileURLWithPath: CommandLine.arguments[1])
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("raw.json")),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let photos = raw["photos"] as? [[String: Any]] else {
                print("no raw.json in \(folder.path)"); exit(2)
            }
            var seen: [Int] = []
            for (index, photo) in photos.enumerated() {
                guard let depth = photo["depth"] as? [String: Any], let file = depth["file"] as? String, let size = depth["size"] as? [Int],
                      let t = (photo["transform"] as? [NSNumber])?.map({ $0.floatValue }), t.count == 16,
                      let k = (photo["intrinsics"] as? [NSNumber])?.map({ $0.floatValue }), let image = (photo["imageSize"] as? [NSNumber])?.map({ $0.floatValue }),
                      let bytes = try? Data(contentsOf: folder.appendingPathComponent(file)) else { continue }
                let w = size[0], h = size[1]
                let marks = (depth["confidenceFile"] as? String).flatMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
                let sx = image[0] / Float(w), sy = image[1] / Float(h)
                let pose = simd_float4x4(SIMD4(t[0], t[1], t[2], t[3]), SIMD4(t[4], t[5], t[6], t[7]), SIMD4(t[8], t[9], t[10], t[11]), SIMD4(t[12], t[13], t[14], t[15]))
                let yes = bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
                    CeilingSight.sees(width: w, height: h, focal: SIMD2(k[0] / sx, k[1] / sy), centre: SIMD2(k[2] / sx, k[3] / sy), pose: pose,
                                      depth: { u, v in buffer.loadUnaligned(fromByteOffset: (v * w + u) * 4, as: Float32.self) },
                                      confidence: marks.map { m in { u, v in m[m.startIndex + v * w + u] } })
                }
                if yes { seen.append(index + 1) }
            }
            var used = "no lidar.json beside it"
            if let l = try? Data(contentsOf: folder.appendingPathComponent("lidar.json")), let lidar = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] {
                used = (lidar["ceiling"] as? [String: Any]).flatMap { $0["photos"] as? Int }.map { "the LiDAR check used the ceiling in \($0)" } ?? "the LiDAR check found no ceiling"
            }
            print("\n\(folder.lastPathComponent): \(seen.count) of \(photos.count) photos take in the ceiling; \(used)")
            print("  photos " + seen.map(String.init).joined(separator: " "))
            replay(raw, photos, folder)
        }
        print(failed == 0 ? "\nAll \(count) checks passed" : "\n\(failed) of \(count) checks FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
