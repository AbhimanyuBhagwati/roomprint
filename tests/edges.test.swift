// Photo measuring against made-up rooms whose every size is known (tests/edges/World.swift draws them: textured
// walls, doors with casings, set back or not, clutter, blur, noise, and a phone that is a little wrong about where it is).
// tests/edges.test.sh builds and runs it. By hand, with the same program:
//   make  FOLDER FIRST LAST        rooms number FIRST to LAST, 48 photos each, into FOLDER/rN
//   check FOLDER FIRST LAST [all]  measures them and says how often the truth lies inside the ±
//   lines FOLDER FIRST LAST        writes the lines found into FOLDER/rN/lines.json, for tests/edges/learn.py
import Foundation
import simd

/// Four at a time at most, so that the Mac stays free for other work.
func four(_ n: Int, _ body: @escaping (Int) -> Void) {
    let lock = NSLock(); var next = 0
    DispatchQueue.concurrentPerform(iterations: min(4, max(1, n))) { _ in
        while true { lock.lock(); let k = next; next += 1; lock.unlock(); if k >= n { return }; body(k) }
    }
}

/// One room: its photos, its depth maps, job.json (what to measure, with the scanner's figures) and truth.json.
func makeRoom(_ seed: Int, _ dir: URL, photos: Int) {
    let m = Maker.room(seed), job = try! m.shoot(into: dir, seed: seed, photos: photos)
    try! JSONSerialization.data(withJSONObject: job).write(to: dir.appendingPathComponent("job.json"))
    try! JSONSerialization.data(withJSONObject: m.w.truths.map(\.json)).write(to: dir.appendingPathComponent("truth.json"))
}

struct Row { var room: Int, id: String, kind: String, side: String, truth: Double, got: PhotoEdges.Size?, scan: Double
    var off: Double { abs((got?.m ?? truth) - truth) }
    /// The ± as the app shows it: rounded up to whole centimetres (`plusMinus` in roomprint-core.js).
    var shown: Double { max(1, ((got?.error ?? 0) * 100 - 1e-6).rounded(.up)) / 100 }
    var inside: Bool { off <= shown + 1e-9 }
}

func open(_ dir: URL) -> (job: PhotoEdges.Job, text: Data, truth: [[String: Any]]) {
    let text = try! Data(contentsOf: dir.appendingPathComponent("job.json"))
    return (try! JSONDecoder().decode(PhotoEdges.Job.self, from: text), text, try! JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("truth.json"))) as! [[String: Any]])
}

func measured(_ base: URL, _ rooms: [Int]) -> [Row] {
    let lock = NSLock(); var rows: [Row] = []
    four(rooms.count) { k in
        let (job, _, truth) = open(base.appendingPathComponent("r\(rooms[k])")), f = try! PhotoEdges.work(base.appendingPathComponent("r\(rooms[k])"), job)
        let byId = Dictionary(uniqueKeysWithValues: f.measured.map { ($0.id, $0) })
        for t in truth {
            let id = t["id"] as! String, kind = t["kind"] as! String, o = job.openings.first { $0.id == id }, b = job.boxes.first { $0.id == id }, h = t["height"] as! Double
            lock.lock(); defer { lock.unlock() }
            rows.append(Row(room: rooms[k], id: id, kind: kind, side: "width", truth: t["width"] as! Double, got: byId[id]?.width, scan: o?.width ?? b!.size[0]))
            if h > 0 { rows.append(Row(room: rooms[k], id: id, kind: kind, side: "height", truth: h, got: byId[id]?.height, scan: o?.height ?? b!.size[1])) }
        }
    }
    return rows.sorted { ($0.room, $0.id, $0.side) < ($1.room, $1.id, $1.side) }
}

func table(_ rows: [Row]) {
    print("kind        size     asked  measured  inside the ±   ± middle   off: middle  95 %  worst   the scanner was off: middle  95 %  worst (cm)")
    for kind in ["door", "opening", "window", "fridge", "oven", "dishwasher", "all"] { for side in ["width", "height"] {
        let all = rows.filter { (kind == "all" || $0.kind == kind) && $0.side == side }, g = all.filter { $0.got != nil }; if g.isEmpty { continue }
        func at(_ a: [Double], _ q: Double) -> Double { let s = a.sorted(); return 100 * s[min(s.count - 1, Int(Double(s.count) * q))] }
        let off = g.map(\.off), was = g.map { abs($0.scan - $0.truth) }, pm = g.map(\.shown)
        print(String(format: "%-11@ %-7@  %4d    %4d      %5.1f %%       %4.1f        %4.1f     %4.1f   %4.1f                          %4.1f    %4.1f   %4.1f", kind as NSString, side as NSString, all.count, g.count,
                     100 * Double(g.filter(\.inside).count) / Double(g.count), at(pm, 0.5), at(off, 0.5), at(off, 0.95), at(off, 1), at(was, 0.5), at(was, 0.95), at(was, 1)))
    } }
}

/// The lines found round every face, with where its true sides lie: what the patterns are learned from.
func lines(_ dir: URL, _ room: Int) {
    let (job, text, truth) = open(dir), f = try! PhotoEdges.work(dir, job), raw = try! JSONSerialization.jsonObject(with: text) as! [String: Any], real = (raw["photos"] as! [[String: Any]]).map { $0["true"] as? [Double] }
    func flat(_ l: PhotoEdges.Line) -> [String: Any] { ["at": l.at, "e": l.error, "z": l.z, "deep": l.deep, "sign": l.sign, "sup": l.support, "n": l.photos.count, "str": l.strength, "v": l.votes.map { $0.isNaN ? -1 : (($0 * 100).rounded() / 100) }] }
    let all: [[String: Any]] = f.faces.compactMap { w in
        guard let t = truth.first(where: { $0["id"] as! String == w.face.id }), w.found.count == 4, let m = f.measured.first(where: { $0.id == w.face.id }) else { return nil }
        // The true places as the photos see them: through the true cameras, back out of the ones that were worked out.
        func place(_ p: [Double]) -> SIMD3<Double> {
            var sum = SIMD3<Double>(), n = 0.0
            for i in w.sees { guard let q = real[i] else { continue }; let d = SIMD3(p[0] - q[9], p[1] - q[10], p[2] - q[11]), c = SIMD3(d.x * q[0] + d.y * q[1] + d.z * q[2], d.x * q[3] + d.y * q[4] + d.z * q[5], d.x * q[6] + d.y * q[7] + d.z * q[8]), cam = f.room.cameras[i]
                sum += w.face.place(cam.t + cam.r * c); n += 1 }
            return sum / max(1, n)
        }
        let a = place(t["left"] as! [Double]), b = place(t["right"] as! [Double])
        return ["room": room, "id": w.face.id, "kind": t["kind"]!, "what": t["what"]!, "tl": a.x, "tr": b.x, "tb": [a.y, b.y], "tw": t["width"]!, "th": t["height"]!, "front": m.front, "frontSure": m.frontSure, "back": m.back, "backSure": m.backSure,
                "low": w.face.low, "left": w.face.left, "right": w.face.right, "high": w.face.high, "floor": f.room.floor, "ls": w.found[0].map(flat), "rs": w.found[1].map(flat), "ts": w.found[2].map(flat), "bs": w.found[3].map(flat)]
    }
    try! JSONSerialization.data(withJSONObject: all).write(to: dir.appendingPathComponent("lines.json"))
}

@main struct EdgesTest {
    static var failed = 0
    static func check(_ name: String, _ ok: Bool, _ more: String = "") { print((ok ? "ok   " : "FAIL ") + name + (ok || more.isEmpty ? "" : ": " + more)); if !ok { failed += 1 } }

    static func main() throws {
        let a = CommandLine.arguments
        if a.count >= 5, let first = Int(a[3]), let last = Int(a[4]) {
            let base = URL(fileURLWithPath: a[2]), rooms = Array(first...last), started = Date()
            switch a[1] {
            case "make": four(rooms.count) { makeRoom(rooms[$0], base.appendingPathComponent("r\(rooms[$0])"), photos: 48) }
            case "lines": four(rooms.count) { lines(base.appendingPathComponent("r\(rooms[$0])"), rooms[$0]) }
            default:
                let rows = measured(base, rooms)
                for r in rows { guard let g = r.got, a.contains("all") || !r.inside else { continue }; print(String(format: "%@ r%d %@ %@: true %.1f, measured %.1f ±%.1f (shown as ±%.0f) in %d photos, the scanner said %.1f", r.inside ? "    " : "MISS", r.room, r.id, r.side, r.truth * 100, g.m * 100, g.error * 100, r.shown * 100, g.photos, r.scan * 100)) }
                table(rows)
            }
            print(String(format: "%d rooms, %.0f s", rooms.count, Date().timeIntervalSince(started)))
            return
        }
        // The test: a few rooms that nothing was learned from (that was done with numbers below 1000).
        let base = URL(fileURLWithPath: a[1]), rooms = Array(2001...2006)
        four(rooms.count) { makeRoom(rooms[$0], base.appendingPathComponent("r\(rooms[$0])"), photos: 48) }
        let rows = measured(base, rooms), got = rows.filter { $0.got != nil }; table(rows)
        let inside = got.filter(\.inside).count
        check("at least 95 of 100 true sizes lie inside the ± that is shown", inside * 100 >= got.count * 95, "\(inside) of \(got.count)")
        check("no size is more than 5 cm off", got.allSatisfy { $0.off < 0.05 })
        check("the ± is 1 cm at least and 4 cm at most", got.allSatisfy { $0.got!.error >= 0.01 && $0.got!.error <= 0.04 })
        check("more than half of the sizes asked for are measured", got.count * 2 > rows.count, "\(got.count) of \(rows.count)")
        let better = got.filter { $0.off < abs($0.scan - $0.truth) }.count
        check("the photos are nearer the truth than the scanner nearly always", better * 100 >= got.count * 85, "\(better) of \(got.count)")

        let dir = base.appendingPathComponent("r\(rooms[0])"), job = open(dir).text, fm = FileManager.default
        func files() -> [String] { (try! fm.subpathsOfDirectory(atPath: dir.path)).sorted().map { "\($0) \((try? fm.attributesOfItem(atPath: dir.appendingPathComponent($0).path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)" } }
        let before = files(); var told: [Double] = []
        let one = try PhotoEdges.measure(dir, job: job, progress: { told.append($0) }), two = try PhotoEdges.measure(dir, job: job)
        check("the same photos give the same file", one == two)
        check("the scan's folder is left as it was", files() == before)
        check("the progress runs from 0 to 1 without going back", told.first == 0 && told.last == 1 && zip(told, told.dropFirst()).allSatisfy { $0 <= $1 })
        let read = try JSONSerialization.jsonObject(with: one) as? [String: Any]
        check("the file can be read, with its version and the lens", read?["version"] as? Int == PhotoEdges.version && read?["lens"] is [String: Any] && read?["openings"] is [String: Any] && read?["boxes"] is [String: Any])

        func ends(_ stop: @escaping () -> Bool, _ job: Data) -> (PhotoEdges.Failure?, Double) {
            let t = Date(); do { _ = try PhotoEdges.measure(dir, job: job, stop: stop); return (nil, 0) } catch { return (error as? PhotoEdges.Failure, Date().timeIntervalSince(t)) }
        }
        // A scan of a few photos has little to go by. It may come to nothing, but it must come to an end. One or two are refused.
        let list = try JSONSerialization.jsonObject(with: job) as! [String: Any], photos = list["photos"] as! [[String: Any]]
        var few = 0
        for (count, from) in [(1, 0), (2, 7), (3, 0), (3, 20), (3, 33), (4, 11), (5, 30), (6, 40), (6, 3), (8, 12)] {
            var short = list; short["photos"] = Array(photos[from..<(from + count)])
            let data = try JSONSerialization.data(withJSONObject: short)
            if count < 3 { if case .unreadable? = ends({ false }, data).0 { few += 1 } } else { _ = try PhotoEdges.measure(dir, job: data); few += 1 }
        }
        check("scans of one to eight photos come to an end", few == 10, "\(few) of 10")

        // The equations behind the photos' places, with an answer that is known. The upper half is never looked at.
        var seed: UInt64 = 7
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) - 0.5 }
        let worst = [1, 5, 63, 64, 65, 321, 700].map { n -> Double in
            var h = [Double](repeating: .nan, count: n * n), b = [Double](repeating: 0, count: n); let x = (0..<n).map { _ in random() }
            for i in 0..<n { for j in 0..<i { h[i * n + j] = random() * 0.5 }; h[i * n + i] = Double(n) * 0.3 + 1 }
            for i in 0..<n { b[i] += h[i * n + i] * x[i]; for j in 0..<i { b[i] += h[i * n + j] * x[j]; b[j] += h[i * n + j] * x[i] } }
            return PhotoEdges.solve(&h, &b, n) ? zip(x, b).map { abs($0 - $1) }.max()! : 1
        }.max()!
        var no = [1.0, 0, 2, 1], one1 = [1.0, 1]
        check("equations of every size are solved, and impossible ones refused", worst < 1e-8 && !PhotoEdges.solve(&no, &one1, 2), "\(worst) off")

        var asked = 0; let ended = ends({ asked += 1; return asked > 5 }, job)
        if case .cancelled? = ended.0 { check("it stops when told to, within a photo or so", asked == 6 && ended.1 < 1.5, "\(ended.1) s") } else { check("it stops when told to", false) }
        if case .unreadable? = ends({ false }, Data("{}".utf8)).0 { check("a list it cannot read is an error, not a crash", true) } else { check("a list it cannot read is an error, not a crash", false) }
        // Photos that are gone, empty or break off in the middle, and one that is something else altogether.
        let pictures = open(dir).job.photos.map { dir.appendingPathComponent($0.file) }
        try fm.removeItem(at: pictures[30]); try Data().write(to: pictures[31])
        let half = try Data(contentsOf: pictures[12]); try half.prefix(half.count / 2).write(to: pictures[12]); try Data(repeating: 7, count: 5000).write(to: pictures[20])
        let rest = try? JSONSerialization.jsonObject(with: PhotoEdges.measure(dir, job: job)) as? [String: Any], sizes = (rest?["openings"] as? [String: Any])?.count ?? 0
        let without = measured(base, [rooms[0]]).filter { $0.got != nil }
        check("spoilt photos are left out, and the others are measured", rest?["photos"] as? Int == pictures.count - 3 && sizes * 2 > ((read?["openings"] as? [String: Any])?.count ?? 0), "\(rest?["photos"] ?? "none") photos, \(sizes) doors and windows")
        check("and the sizes from them still lie inside their ±", without.count > 5 && without.filter(\.inside).count * 10 >= without.count * 9, "\(without.filter(\.inside).count) of \(without.count)")
        for picture in pictures { try? fm.removeItem(at: picture) }
        if case .unreadable? = ends({ false }, job).0 { check("no photo at all is an error, not a crash", true) } else { check("no photo at all is an error, not a crash", false) }
        print(failed == 0 ? "\nall well" : "\n\(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
