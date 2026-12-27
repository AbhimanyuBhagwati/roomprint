// Makes the pictures of a scan's real surfaces on the Mac, and shows a room in 3D the way the
// phone draws it, without a phone. tools/surfaces.sh builds it from the app's own files and runs it.
//
//   make SCAN [INTO]             the pictures, into the scan's folder or another one
//        --talk            says what is found
//        --room FILE       the plan to make them for, instead of the scan's own room.json (- reads it from the input)
//        --if-wanted       only when there are none yet, or they are of another plan or an older version
//        --steps           a line now and then that says how far it is: a number from 0 to 1
//   picture SCAN OUT.png         the room in 3D
//        --with FOLDER     take surfaces.json from there instead of the scan's folder
//        --plain           without the photos
//        --dark            on the dark page
//        --turn DEGREES    from where round it (0 is the front of the plan; 32)
//        --tilt DEGREES    down from straight above (43.5)
//        --near FACTOR     closer than the whole room (1), and --at X,Z to look at that place
//        --size WxH        (1206x1400)
//        --mark ID         with this thing picked
//        --time            how long each step takes
//   model SCAN OUT.usdz          the room as a model for other programs, with its photos on it (--with as above)
//
// A folder without room.json (the sample room) is worked out from raw.json by the app's own logic.
import AppKit
import JavaScriptCore
import Metal
import SceneKit

extension NSColor { convenience init(hex: UInt32) { self.init(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) } }

func fail(_ words: String) -> Never { FileHandle.standardError.write(Data((words + "\n").utf8)); exit(1) }

/// The app's own logic, asked the way the app asks it.
struct Logic {
    let context = JSContext()!
    init(_ resources: URL) {
        context.exceptionHandler = { fail($1?.toString() ?? "The room logic stopped.") }
        for name in ["roomprint-core.js", "roomprint-shapes.js"] {
            guard let text = try? String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8) else { fail("\(name) is missing in \(resources.path)") }
            context.evaluateScript(text)
        }
    }
    /// The room of a scan folder: its room.json, or worked out from what the phone measured.
    func room(_ folder: URL) -> String {
        func text(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        if let have = text("room.json") { return have }
        guard let raw = text("raw.json") else { fail("There is no room.json and no raw.json in \(folder.path)") }
        let parts = ["alignment": text("alignment.json") ?? "", "lidar": text("lidar.json") ?? ""]
        guard let made = context.objectForKeyedSubscript("Roomprint")?.invokeMethod("files", withArguments: [raw, parts])?.toString(),
              let files = try? JSONSerialization.jsonObject(with: Data(made.utf8)) as? [String: Any], let room = files["room.json"] as? String else { fail("The room could not be worked out.") }
        return room
    }
    /// The room as shapes. `seen` holds the colours found in the photos.
    func shape(_ room: String, seen: String?) -> RoomShape {
        guard let text = context.objectForKeyedSubscript("Roomprint")?.objectForKeyedSubscript("shapes")?.invokeMethod("sceneText", withArguments: [room, seen ?? ""])?.toString(),
              let made = try? JSONDecoder().decode(RoomShape.self, from: Data(text.utf8)) else { fail("The room could not be read.") }
        return made
    }
}

func picture(_ folder: URL, _ out: URL, _ rest: [String], _ logic: Logic) {
    func after(_ name: String) -> String? { rest.firstIndex(of: name).flatMap { $0 + 1 < rest.count ? rest[$0 + 1] : nil } }
    func number(_ name: String, _ usual: Float) -> Float { after(name).flatMap(Float.init) ?? usual }
    let dark = rest.contains("--dark"), wh = (after("--size") ?? "1206x1400").split(separator: "x").compactMap { Double($0) }, size = CGSize(width: wh[0], height: wh[1])
    var clock = Date()
    func lap(_ what: String) { if rest.contains("--time") { print(String(format: "%.3f s  %@", Date().timeIntervalSince(clock), what)); clock = Date() } }
    let surfaces = rest.contains("--plain") ? nil : RoomSurfaces(after("--with").map { URL(fileURLWithPath: $0) } ?? folder)
    lap("pictures read")
    let shape = logic.shape(logic.room(folder), seen: surfaces?.seen)
    lap("shapes")
    let room = RoomModel(shape, surfaces: surfaces)
    lap("model")
    let scene = SCNScene(), eye = SCNNode(), lens: Float = 42 * .pi / 180
    scene.lightingEnvironment.contents = RoomLight.sky
    scene.lightingEnvironment.intensity = CGFloat(number("--sky", 0.66))
    scene.rootNode.addChildNode(RoomLight.sun(reach: simd_length(SIMD2(shape.width, shape.depth)), middle: shape.middle))
    scene.background.contents = dark ? NSColor(hex: 0x0E1113) : NSColor(hex: 0xF6F5F1)
    scene.rootNode.addChildNode(room.node)
    let camera = SCNCamera(); camera.fieldOfView = 42; camera.projectionDirection = .vertical; camera.zNear = 0.05; camera.zFar = 400
    eye.camera = camera
    // The same place the app's own stage would look from.
    let turn = number("--turn", 32) * .pi / 180, tilt = number("--tilt", 43.5) * .pi / 180
    let back = SIMD3(sin(tilt) * sin(turn), cos(tilt), sin(tilt) * cos(turn)), right = SIMD3(cos(turn), 0, -sin(turn)), up = simd_cross(back, right)
    var target = shape.middle + SIMD3(0, shape.top * 0.3, 0), far: Float = 1
    let ty = tan(lens / 2) * 0.94, tx = tan(lens / 2) * Float(size.width / size.height) * 0.94
    for x in [shape.bounds[0], shape.bounds[2]] { for y in [Float(0), shape.top] { for z in [shape.bounds[1], shape.bounds[3]] {
        let c = SIMD3(x, y, z) - target
        far = max(far, max(abs(simd_dot(c, right)) / tx, abs(simd_dot(c, up)) / ty) + simd_dot(c, back))
    } } }
    far /= number("--near", 1)
    if let at = after("--at")?.split(separator: ",").compactMap({ Float($0) }), at.count == 2 { target = SIMD3(at[0], 0.6, at[1]) }
    let place = target + back * far
    eye.simdTransform = simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(place, 1))
    scene.rootNode.addChildNode(eye)
    room.see(from: place, after: 100)
    if let id = after("--mark") { room.mark(id) }
    let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    renderer.scene = scene; renderer.pointOfView = eye
    let shot = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    lap("picture")
    guard let image = shot.cgImage(forProposedRect: nil, context: nil, hints: nil), let target = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) else { fail("No picture was made.") }
    CGImageDestinationAddImage(target, image, nil)
    if !CGImageDestinationFinalize(target) { fail("\(out.path) could not be written.") }
}

/// Whether the pictures in a folder are of this plan, made by this version of the code, and all there.
func good(_ into: URL, for plan: Data) -> Bool {
    guard let room = try? JSONDecoder().decode(Surfaces.RoomFile.self, from: plan), let data = try? Data(contentsOf: into.appendingPathComponent("surfaces.json")),
          let made = try? JSONSerialization.jsonObject(with: data) as? [String: Any], made["version"] as? Int == Surfaces.version, made["of"] as? String == Surfaces.stamp(room) else { return false }
    return ([made["floor"], made["fronts"]] + (made["walls"] as? [Any] ?? [])).compactMap { ($0 as? [String: Any])?["file"] as? String }.allSatisfy { Whole.picture(into.appendingPathComponent($0)) }
}

@main
enum Tool {
    static func main() {
        // The first word is where the app's logic lies; tools/surfaces.sh puts it in.
        let words = Array(CommandLine.arguments.dropFirst())
        guard words.count > 2 else { fail("tools/surfaces.sh make SCAN [INTO], picture SCAN OUT.png or model SCAN OUT.usdz") }
        let logic = Logic(URL(fileURLWithPath: words[0])), folder = URL(fileURLWithPath: words[2]), rest = Array(words.dropFirst(3))
        switch words[1] {
        case "make":
            Surfaces.talk = rest.contains("--talk")
            let into = rest.first.flatMap { $0.hasPrefix("--") ? nil : URL(fileURLWithPath: $0) } ?? folder
            var plan: Data
            if let at = rest.firstIndex(of: "--room"), at + 1 < rest.count {
                plan = rest[at + 1] == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: rest[at + 1]))) ?? Data()
            } else { plan = Data(logic.room(folder).utf8) }
            if rest.contains("--if-wanted"), good(into, for: plan) { print("still good"); return }
            try? FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            let steps = rest.contains("--steps")
            do {
                let made = try Surfaces.build(folder: folder, room: plan, into: into) { part in
                    if steps { FileHandle.standardOutput.write(Data(String(format: "%.2f\n", part).utf8)) }
                    return true
                }
                print("\(made.photos) photos, \(made.seconds) s, at most \(Surfaces.memory().most) MB of memory")
            } catch { fail(error.localizedDescription) }
        case "picture":
            guard let out = rest.first else { fail("Where to?") }
            picture(folder, URL(fileURLWithPath: out), rest, logic)
        case "model":
            guard let out = rest.first else { fail("Where to?") }
            // The pictures stay files, so that they go into the model as they are.
            let from = rest.firstIndex(of: "--with").flatMap { $0 + 1 < rest.count ? URL(fileURLWithPath: rest[$0 + 1]) : nil } ?? folder
            let surfaces = RoomSurfaces(from, files: true), scene = SCNScene(), room = RoomModel(logic.shape(logic.room(folder), seen: surfaces?.seen), surfaces: surfaces)
            room.withoutShadows()
            room.node.simdPosition = SIMD3(-room.shape.middle.x, 0, -room.shape.middle.z)
            scene.rootNode.addChildNode(room.node)
            if !scene.write(to: URL(fileURLWithPath: out), options: nil, delegate: nil, progressHandler: nil) { fail("The model could not be written.") }
        default: fail("make, picture or model?")
        }
    }
}
