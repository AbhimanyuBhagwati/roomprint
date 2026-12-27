// Checks the pictures of a room's real surfaces (ios/Roomprint/Scan/Surfaces.swift) and the 3D room
// that wears them (ios/Roomprint/Model/RoomShape.swift) on the sample room. Its photos were ray-traced
// by tools/make-sample.js from colours and places written down there, so the right answer is known:
// a red rug that is in no table, planks 14 cm wide, four walls in the same paint under light of
// different strength, a brown door, a blue sky in the windows.
//   tests/surfaces.test.sh
import AppKit
import JavaScriptCore
import SceneKit

extension NSColor { convenience init(hex: UInt32) { self.init(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) } }

/// A picture as plain numbers.
struct Picture {
    let w: Int, h: Int, dots: [UInt8]
    init?(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var dots = [UInt8](repeating: 0, count: w * h * 4)
        dots.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.w = w; self.h = h; self.dots = dots
    }
    func at(_ x: Int, _ y: Int) -> SIMD3<Double> { let i = (y * w + x) * 4; return SIMD3(Double(dots[i]), Double(dots[i + 1]), Double(dots[i + 2])) }
    /// The usual colour of a part of it.
    func middle(_ xs: Range<Int>, _ ys: Range<Int>) -> SIMD3<Double> {
        var c: [[Double]] = [[], [], []]
        for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 2) { for x in stride(from: xs.lowerBound, to: xs.upperBound, by: 2) { let v = at(x, y); for k in 0..<3 { c[k].append(v[k]) } } }
        return SIMD3(c[0].sorted()[c[0].count / 2], c[1].sorted()[c[1].count / 2], c[2].sorted()[c[2].count / 2])
    }
}

@main
struct SurfacesTest {
    static var passed = 0, failed = 0
    static func check(_ what: String, _ ok: Bool, _ more: String = "") { if ok { passed += 1 } else { failed += 1 }; print((ok ? "  ok   " : "  FAIL ") + what + (more.isEmpty ? "" : ": " + more)) }
    static func colour(_ css: String?) -> SIMD3<Double>? { css.flatMap { UInt32($0.dropFirst(), radix: 16) }.map { SIMD3(Double($0 >> 16 & 255), Double($0 >> 8 & 255), Double($0 & 255)) } }
    static func far(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a - b).max() > -(a - b).min() ? (a - b).max() : -(a - b).min() }
    static func say(_ c: SIMD3<Double>?) -> String { c.map { "\(Int($0.x)) \(Int($0.y)) \(Int($0.z))" } ?? "none" }

    static let work = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
    static let context: JSContext = {
        let context = JSContext()!
        context.exceptionHandler = { print("  the room logic: \($1?.toString() ?? "")") }
        for name in ["roomprint-core.js", "roomprint-shapes.js"] { context.evaluateScript(try? String(contentsOfFile: "ios/Roomprint/Resources/" + name, encoding: .utf8)) }
        return context
    }()
    static func shape(_ room: String, _ seen: String?) -> RoomShape? {
        (context.objectForKeyedSubscript("Roomprint")?.objectForKeyedSubscript("shapes")?.invokeMethod("sceneText", withArguments: [room, seen ?? ""])?.toString()).flatMap { try? JSONDecoder().decode(RoomShape.self, from: Data($0.utf8)) }
    }
    static func json(_ url: URL) -> [String: Any] { (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
    static func list(_ folder: URL) -> [String: Int] {
        var all: [String: Int] = [:]
        for name in (try? fm.subpathsOfDirectory(atPath: folder.path)) ?? [] { all[name] = ((try? Data(contentsOf: folder.appendingPathComponent(name))) ?? Data()).hashValue }
        return all
    }

    static func main() throws {
        // A copy of the sample room as a scan folder on the phone is: with its room.json.
        let sample = URL(fileURLWithPath: "tests/room"), scan = work.appendingPathComponent("scan")
        try fm.createDirectory(at: scan, withIntermediateDirectories: true)
        for name in ["raw.json", "photos", "depth"] { try fm.copyItem(at: sample.appendingPathComponent(name), to: scan.appendingPathComponent(name)) }
        let raw = try String(contentsOf: scan.appendingPathComponent("raw.json"), encoding: .utf8)
        let files = context.objectForKeyedSubscript("Roomprint")?.invokeMethod("files", withArguments: [raw, [String: String]()])?.toString() ?? ""
        guard let room = (try JSONSerialization.jsonObject(with: Data(files.utf8)) as? [String: Any])?["room.json"] as? String else { print("  FAIL the room logic gave no room"); exit(1) }
        try Data(room.utf8).write(to: scan.appendingPathComponent("room.json"))

        // MARK: Making them
        let before = list(scan)
        check("a scan without pictures wants some", Surfaces.wanted(scan))
        final class Told: @unchecked Sendable { var parts: [Double] = []; let lock = NSLock() }
        let told = Told(), began = Date()
        let made = try Surfaces.build(folder: scan) { part in told.lock.lock(); told.parts.append(part); told.lock.unlock(); return true }
        print(String(format: "       12 photos in %.1f s, at most %d MB of memory in all", Date().timeIntervalSince(began), Surfaces.memory().most))
        check("it tells how far it is, up to the end", told.parts.last == 1 && told.parts.count > 6 && zip(told.parts, told.parts.dropFirst()).allSatisfy { $1 >= $0 - 0.05 }, "\(told.parts.count) times")
        check("once they are made it wants no others", !Surfaces.wanted(scan))
        for (spoil, words) in [({ (data: Data) -> Data? in data.prefix(data.count / 2) }, "breaks off in the middle"), ({ _ in Data() }, "is empty"), ({ _ in nil }, "is gone")] {
            let picture = scan.appendingPathComponent("surfaces/floor.jpg"), good = try Data(contentsOf: picture)
            if let left = spoil(good) { try left.write(to: picture) } else { try fm.removeItem(at: picture) }
            check("a picture that \(words) is wanted again, and not shown", Surfaces.wanted(scan) && RoomSurfaces(scan)?.floor?.picture == nil && RoomSurfaces(scan)?.floor != nil)
            try good.write(to: picture)
        }
        check("and with the whole one back it wants no others", !Surfaces.wanted(scan) && RoomSurfaces(scan)?.floor?.picture != nil)
        let after = list(scan), new = after.keys.filter { before[$0] == nil }.sorted()
        check("nothing the scanner wrote is changed", before.allSatisfy { after[$0.key] == $0.value })
        check("only the pictures and their list are new", new == ["surfaces", "surfaces.json", "surfaces/floor.jpg", "surfaces/fronts.jpg"] + (1...4).map { "surfaces/wall-\($0).jpg" }, new.joined(separator: " "))
        let size = new.reduce(0) { $0 + ((try? Data(contentsOf: scan.appendingPathComponent($1)).count) ?? 0) }
        check("a room is a small file to keep", size < 600_000, "\(size / 1000) KB")

        // MARK: The floor
        guard let sheet = made.floor, let floor = Picture(scan.appendingPathComponent("surfaces/floor.jpg")) else { print("  FAIL there is no floor"); exit(1) }
        let k = Double(floor.w) / sheet.size[0], corner = sheet.at ?? [0, 0]          // dots to a metre
        check("the floor's picture is as large as the room", abs(sheet.size[0] - 5.2) < 0.01 && abs(sheet.size[1] - 3.8) < 0.01 && corner == [0, 0], "\(sheet.size)")
        func dot(_ x: Double, _ z: Double) -> SIMD3<Double> { floor.at(max(0, min(floor.w - 1, Int((x - corner[0]) * k))), max(0, min(floor.h - 1, Int((z - corner[1]) * k)))) }
        func isRug(_ c: SIMD3<Double>) -> Bool { c.x - c.z > 90 && c.x - c.y > 80 || c.z > 165 }          // its red, or its light border
        /// Where the rug ends, going from the middle of it.
        func end(_ from: (Double, Double), _ step: (Double, Double)) -> Double {
            var last = 0.0, r = 0.0
            while from.0 + step.0 * r > 0.01, from.0 + step.0 * r < 5.19, from.1 + step.1 * r > 0.01, from.1 + step.1 * r < 3.79 { if isRug(dot(from.0 + step.0 * r, from.1 + step.1 * r)) { last = r }; r += 0.005 }
            return last
        }
        func usual(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let left = 2.3 - usual(stride(from: 1.7, to: 2.8, by: 0.05).map { end((2.3, $0), (-1, 0)) }), right = 2.3 + usual(stride(from: 1.7, to: 2.8, by: 0.05).map { end((2.3, $0), (1, 0)) })
        let top = 2.25 - usual(stride(from: 1.3, to: 3.3, by: 0.05).map { end(($0, 2.25), (0, -1)) }), bottom = 2.25 + usual(stride(from: 1.3, to: 3.3, by: 0.05).map { end(($0, 2.25), (0, 1)) })
        let edges = String(format: "x %.2f to %.2f, z %.2f to %.2f; painted at 1.10 to 3.50 and 1.50 to 3.00", left, right, top, bottom)
        check("the rug, which is in no table, lies where it was painted", abs(right - 3.5) < 0.02 && abs(top - 1.5) < 0.02 && abs(left - 1.1) < 0.06 && abs(bottom - 3) < 0.06, edges)          // the armchair and the sofa hide its other two edges
        var off = 0.0, all = 0.0, wrong = 0.0
        for z in stride(from: 0.02, to: 3.78, by: 0.01) { for x in stride(from: 0.02, to: 5.18, by: 0.01) where !(x > 1.05 && x < 3.55 && z > 1.45 && z < 3.05) {
            let plank = (z / 0.14).rounded(.down), seam = (z / 0.14).truncatingRemainder(dividingBy: 1) < 0.06 || ((x + plank * 0.37) / 1.2).truncatingRemainder(dividingBy: 1) < 0.012
            let c = far(dot(x, z), SIMD3(176, 138, 94) * (seam ? 0.72 : 0.94 + 0.06 * (plank * 7).truncatingRemainder(dividingBy: 3) / 2)); off += c; all += 1; if c > 40 { wrong += 1 }
        } }
        // Under the furniture nobody saw where one plank ends and the next begins; their lines, 6 % of the floor, may be elsewhere there.
        check("the wood has its colour, under the furniture too", off / all < 16 && wrong / all < 0.09, String(format: "off by %.0f of 255 on average, by more than 40 on %.1f %% of it", off / all, wrong / all * 100))
        let red = floor.middle(Int(1.4 * k)..<Int(3.2 * k), Int(1.75 * k)..<Int(2.7 * k))
        check("the rug has its red", far(red, SIMD3(178, 62, 60)) < 28, say(red) + ", painted 178 62 60")
        // Where the photos saw the floor well, a dark line runs between two planks every 14 cm.
        var lines = 0, places = 0
        for x in stride(from: 1.0, to: 3.6, by: 0.02) { for n in 3..<10 {
            let z = Double(n) * 0.14 + 0.004, on = stride(from: -0.01, through: 0.01, by: 0.005).map { dot(x, z + $0).sum() }.min()!, beside = (dot(x, z - 0.05).sum() + dot(x, z + 0.05).sum()) / 2
            places += 1; if on < beside * 0.92 { lines += 1 }
        } }
        check("one can count the planks", lines * 10 > places * 8, "\(lines * 100 / places) % of the lines are within 1 cm of their place")

        // MARK: The walls, doors and windows
        let walls = made.walls.compactMap { colour($0.color) }
        check("all four walls are the same paint, though the light on them was not", walls.count == 4 && walls.allSatisfy { a in walls.allSatisfy { far(a, $0) < 8 } }, walls.map(say).joined(separator: ", "))
        check("it is the off-white it was painted", walls.allSatisfy { far($0, SIMD3(233, 228, 216)) < 16 }, "painted 233 228 216")
        for w in made.walls { if let id = w.id, let p = Picture(scan.appendingPathComponent("surfaces/\(id).jpg")), let c = colour(w.color) {
            var stained = 0; for y in stride(from: 4, to: p.h - 4, by: 3) { for x in stride(from: 4, to: p.w - 4, by: 3) where far(p.at(x, y), c) > 45 { stained += 1 } }
            // Its doors, windows and doorways are of another colour, and nothing else is.
            let holes = (json(scan.appendingPathComponent("room.json"))["openings"] as? [[String: Any]] ?? []).filter { $0["wall"] as? String == id }.reduce(0) { $0 + ($1["width"] as? Double ?? 0) * ($1["height"] as? Double ?? 0) } / (w.size[0] * w.size[1])
            let other = Double(stained) / Double(((p.h - 8 + 2) / 3) * ((p.w - 8 + 2) / 3))
            check("\(id) shows no furniture", other < holes + 0.015, String(format: "%.1f %% is of another colour, its doors and windows are %.1f %%", other * 100, holes * 100))
        } }
        let door = made.openings.first { $0.id == "door-1" }, windows = made.openings.filter { $0.id.hasPrefix("window") }
        check("the door is brown", colour(door?.color).map { far($0, SIMD3(122, 84, 52)) < 16 } ?? false, say(colour(door?.color)) + ", painted 122 84 52")
        check("the sky is in the windows", windows.count == 3 && windows.allSatisfy { w in colour(w.color).map { far($0, SIMD3(176, 214, 240)) < 10 } ?? false }, windows.map { say(colour($0.color)) }.joined(separator: ", ") + ", painted 176 214 240")

        // MARK: The furniture
        let painted: [String: SIMD3<Double>] = ["sofa": SIMD3(127, 156, 192), "table": SIMD3(185, 141, 90), "storage": SIMD3(143, 178, 135), "tv": SIMD3(29, 32, 38), "chair": SIMD3(217, 192, 140), "armchair": SIMD3(127, 156, 192)]
        // Drawn at 0.82 to 1.08 of that: a thing's top is lighter than its sides.
        let worst = made.things.compactMap { t -> (String, Double)? in painted[String(t.id.split(separator: "-")[0])].flatMap { p in colour(t.color).map { c in (t.id, stride(from: 0.82, through: 1.08, by: 0.02).map { far(c, p * $0) }.min()!) } } }.max { $0.1 < $1.1 }
        check("every thing has its own colour", made.things.count == 11 && (worst?.1 ?? 99) < 16, "\(made.things.count) things, the worst \(worst?.0 ?? "") off by \(Int(worst?.1 ?? 0)) of 255")

        // MARK: The room in 3D
        guard let real = RoomSurfaces(scan), let shape = shape(room, real.seen), let bare = Self.shape(room, nil) else { print("  FAIL the pictures cannot be read again"); exit(1) }
        func floorOf(_ m: RoomModel) -> Any? { m.node.childNode(withName: "floor", recursively: false)?.geometry?.materials.first { $0.diffuse.contents is MTLTexture }?.diffuse.contents }
        let worn = RoomModel(shape, surfaces: real), plain = RoomModel(bare)
        check("the 3D room wears its floor, and without pictures it does not", floorOf(worn) != nil && floorOf(plain) == nil)
        check("both have the same walls and things", worn.things.keys.sorted() == plain.things.keys.sorted() && worn.node.childNodes.count == plain.node.childNodes.count)
        check("the pictures are read once and shared", RoomSurfaces.of(scan) === RoomSurfaces.of(scan).map { a in withExtendedLifetime(a) { RoomSurfaces.of(scan) ?? a } })
        let design = context.objectForKeyedSubscript("Roomprint")?.invokeMethod("applyReply", withArguments: [room, "{\"edits\":[{\"op\":\"set\",\"id\":\"floor\",\"color\":\"#336699\"},{\"op\":\"set\",\"id\":\"wall-1\",\"color\":\"#cc0000\"}]}"])?.toString() ?? ""
        if let changed = (try? JSONSerialization.jsonObject(with: Data(design.utf8)) as? [String: Any])?["room"], let text = try? JSONSerialization.data(withJSONObject: changed), let s = Self.shape(String(decoding: text, as: UTF8.self), real.seen) {
            let m = RoomModel(s, surfaces: real), wall = m.node.childNode(withName: "wall-1", recursively: false)?.geometry?.materials ?? []
            check("a floor and a wall that a design coloured show that colour, not the photo", floorOf(m) == nil && !wall.contains { $0.diffuse.contents is MTLTexture })
        } else { check("a design can be put on the room", false) }
        for (m, name) in [(worn, "with photos"), (plain, "plain")] {
            var ids = shape.things.map(\.id) + shape.walls.map(\.id) + shape.walls.flatMap { $0.holes.filter { $0.fill != nil }.map(\.id) }
            ids.removeAll { m.node.childNode(withName: $0, recursively: true)?.geometry == nil }
            check("everything can be picked and lit up, \(name)", ids.count == 11 + 4 + 4, "\(ids.count) of 19")
            for id in ids { m.mark(id) }; m.mark(nil)
            _ = m.see(from: SIMD3(2.6, 5, 9), after: 100)
            check("the wall in the way fades, the one behind stays, \(name)", m.node.childNodes.filter { $0.name?.hasPrefix("wall") == true && $0.opacity < 0.5 }.count == 1)
        }

        // MARK: When things go wrong
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count(), second = work.appendingPathComponent("second")
        try fm.copyItem(at: scan, to: second)
        var end = ""
        do { try Surfaces.build(folder: second) { _ in count.n += 1; return count.n < 4 } } catch { end = "\(error)" }
        check("it stops when it is told to, and the old pictures stay", end == "stopped" && list(second) == after, end)
        var moved = json(second.appendingPathComponent("room.json")); moved["name"] = "Another name"
        try JSONSerialization.data(withJSONObject: moved).write(to: second.appendingPathComponent("room.json"))
        check("a new name asks for no new pictures", !Surfaces.wanted(second))
        var plan = moved["walls"] as? [[String: Any]] ?? []; plan[0]["width"] = 5.25; moved["walls"] = plan
        try JSONSerialization.data(withJSONObject: moved).write(to: second.appendingPathComponent("room.json"))
        check("a wall that has become longer does", Surfaces.wanted(second))
        try fm.removeItem(at: second.appendingPathComponent("photos/03.png")); try Data(repeating: 9, count: 999).write(to: second.appendingPathComponent("photos/05.png")); try fm.removeItem(at: second.appendingPathComponent("depth/07.f32"))
        let rest = try? Surfaces.build(folder: second)
        check("a lost photo, a spoilt one and a lost depth map do not stop it", rest?.photos == 9 && !Surfaces.wanted(second), "made from \(rest?.photos ?? 0) of 12")
        try fm.removeItem(at: second.appendingPathComponent("depth"))
        do { try Surfaces.build(folder: second); end = "made" } catch { end = "\(error)" }
        check("without any depth there is nothing to see, and it is not tried again", end == "nothingSeen" && !Surfaces.wanted(second) && RoomSurfaces(second) == nil && !fm.fileExists(atPath: second.appendingPathComponent("surfaces").path), end)
        // A home full of corners: two hundred wall pieces, many of them narrower than a hand is long.
        let maze = work.appendingPathComponent("maze"); try fm.copyItem(at: scan, to: maze)
        var home = json(maze.appendingPathComponent("room.json")), pieces = home["walls"] as? [[String: Any]] ?? []
        for k in 0..<196 {
            var piece = pieces[k % 4]; piece["id"] = "wall-\(k + 5)"; piece["width"] = [0.12, 0.2, 0.31, 0.03, 0.55, 0.16, 0.41][k % 7]; piece["height"] = k % 11 == 0 ? 0.04 : 2.5
            if var middle = piece["center"] as? [Double] { middle[0] += 0.05 * Double(k % 9); middle[2] += 0.05 * Double(k % 5); piece["center"] = middle }
            pieces.append(piece)
        }
        home["walls"] = pieces
        try JSONSerialization.data(withJSONObject: home).write(to: maze.appendingPathComponent("room.json"))
        let many = try? Surfaces.build(folder: maze)
        check("two hundred pieces of wall, some a few centimetres wide, get their pictures too", many?.photos == 12 && RoomSurfaces(maze) != nil, "made from \(many?.photos ?? 0) of 12")

        // Walls 6 m by 2.4 m of which the photos showed a part, drawn dot by dot (2 cm each): which of the things on them are only the torn half of something?
        func torn(_ draw: (Int, Int) -> (kind: UInt8, light: Float), hidden: (Int, Int) -> Bool = { _, _ in false }) -> (Int, Int) -> Bool {
            let w = 300, h = 120, kind = Surfaces.Grid<UInt8>(w, h, 0), broad = Surfaces.Grid<SIMD4<Float>>(w, h, .zero), stands = Surfaces.Grid<Bool>(w, h, false)
            for y in 0..<h { for x in 0..<w { let d = draw(x, y), i = y * w + x; kind.at[i] = d.kind; stands.at[i] = hidden(x, y); if d.kind > 0 { broad.at[i] = SIMD4(d.light, d.light, d.light, 1) } } }
            let half = Surfaces.halfSeen(kind, broad, hidden: stands)
            return { x, y in half.at[y * w + x] < 2.6 }
        }
        // Paint, then paint in the shade, then a door in a white frame whose edge has a gap; past the door nothing was seen.
        let halfDoor = torn { x, y in
            if x < 90 { return (1, 200) }
            if x < 168 { return (2, 165) }
            if x >= 200 || y < 16 || y > 108 { return (0, 0) }
            return x < 172 ? (2, y == 60 ? 166 : 225) : (2, 120)
        }
        check("half a door at the end of what was seen is left out, the shaded wall beside it stays", halfDoor(186, 60) && halfDoor(195, 30) && !halfDoor(120, 60) && !halfDoor(160, 100) && !halfDoor(40, 60))
        let cupboard = torn { x, y in x < 200 ? (1, 200) : x < 232 && y > 10 && y < 110 ? (2, 70) : (0, 0) }
        check("so is the inside of a cupboard one looked into", cupboard(216, 60) && !cupboard(150, 60))
        let hung = torn { x, y in x > 60 && x < 110 && y > 30 && y < 70 ? (2, 60) : x > 150 && x < 250 && y > 8 ? (2, Float(150 + x % 9)) : x < 280 ? (1, 200) : (0, 0) }
        check("a picture and a curtain that reaches the floor stay", !hung(85, 50) && !hung(200, 60) && !hung(248, 110))
        let shelf: (Int, Int) -> (kind: UInt8, light: Float) = { x, y in x > 100 && x < 160 && y > 50 && y < 72 ? (2, 90) : y < 72 || x < 60 || x > 200 ? (1, 200) : (0, 0) }, tiles = torn({ x, y in y >= 50 && x > 60 && x < 200 && !(x > 100 && x < 160 && y < 72) ? (0, 0) : shelf(x, y) })
        let covered = torn({ x, y in y >= 50 && x > 60 && x < 200 && !(x > 100 && x < 160 && y < 72) ? (0, 0) : shelf(x, y) }, hidden: { x, y in x > 58 && x < 202 && y >= 48 })
        check("what ends at a cabinet that stands before the wall is no torn half", tiles(130, 60) && !covered(130, 60))

        // A curtain 2 m wide of which a table hid the lower part, with one fold in the light, as bright as the wall. And the frame of a door, 48 cm wide, with lines from top to bottom too.
        func hangs(_ from: Int, _ to: Int, bright: Range<Int>) -> Surfaces.Grid<UInt8>? {
            let w = 300, h = 120, kind = Surfaces.Grid<UInt8>(w, h, 1), broad = Surfaces.Grid<SIMD4<Float>>(w, h, SIMD4(210, 208, 204, 1))
            for y in 0..<h { for x in 0..<w where x >= from && x < to && y > 8 {
                let light = bright.contains(x) ? 206 : 140 + 26 * Float(sin(Double(x) * 0.9)), hidden = y > 70 && x < to - 30 && to - from > 40
                kind.at[y * w + x] = hidden ? 0 : bright.contains(x) ? 1 : 2; broad.at[y * w + x] = hidden ? .zero : SIMD4(light, light, light, 1)
            } }
            return Surfaces.hanging(kind, broad, Surfaces.ln(SIMD4(210, 208, 204, 1)))
        }
        let curtain = hangs(80, 180, bright: 128..<133)
        check("a curtain goes on behind what stood before it, below a fold as bright as the wall too", curtain.map { c in [90, 130, 140].allSatisfy { c.at[90 * 300 + $0] == 2 } && c.at[90 * 300 + 170] == 1 && c.at[90 * 300 + 40] == 0 } ?? false)
        check("the frame of a door is no curtain", hangs(80, 104, bright: 0..<0) == nil)
        // A picture that is darker to the right, and beside it a piece copied from its left: how much of the border is left?
        let sheet2 = Surfaces.Sheet(id: "wall-1", kind: .wall, index: 0, corner: .zero, across: [1, 0, 0], down: [0, -1, 0], normal: [0, 0, 1], wide: 4, high: 2, finest: 0.01)
        let lit = Surfaces.Grid<Surfaces.Dot>(400, 200, .zero), marks = Surfaces.Grid<UInt16>(200, 100, 1)
        for y in 0..<200 { for x in 0..<200 { let v = UInt8(180 - 60 * x / 199 + (x / 3 + y / 5) % 2 * 4); lit.at[y * 400 + x] = Surfaces.Dot(v, v, v, 255) } }
        for y in 0..<100 { for x in 100..<200 { marks.at[y * 200 + x] = 2 } }
        let even = Surfaces.evened(lit, sheet2, marks, [Surfaces.Copy(dx: -200, dy: 0, times: SIMD4(1, 1, 1, 0))])
        let there = 180 * exp(Double(even.at[50 * 200 + 100].x)), away = abs(Double(even.at[50 * 200 + 180].x)), own = (0..<100).map { abs(even.at[50 * 200 + $0].x) }.max() ?? 1
        check("a copied piece begins as bright as the picture ends, and is its own again farther on", abs(there - 122) < 9 && away < 0.02 && own == 0, String(format: "%.0f beside 120, was 180; 1.6 m on it is off by %.1f %%", there, away * 100))

        let gone = work.appendingPathComponent("gone")
        do { try Surfaces.build(folder: scan, into: gone); end = "made" } catch { end = "\(error)" }
        check("a scan that was deleted meanwhile does not come back", end == "unwritable" && !fm.fileExists(atPath: gone.path), end)

        print(failed > 0 ? "\n\(failed) checks FAILED" : "\(passed) checks passed")
        exit(failed > 0 ? 1 : 0)
    }
}
