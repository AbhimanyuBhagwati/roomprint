import Foundation
import JavaScriptCore

/// The shared room logic (roomprint-core.js), run inside JavaScriptCore.
/// The same file runs in the Mac viewer and the tools, so a room means the same thing everywhere.
final class Core {
    /// For the big jobs, off the screen's thread: a room's files, its measurements, its shapes, a design.
    static let shared = Core()
    /// For the screen's own thread: a size read or written while someone types. It has a machine
    /// of its own, so a tap never waits for a big job to finish.
    static let screen = Core()

    enum Failure: LocalizedError {
        case missingScript, script(String), badResult
        var errorDescription: String? {
            switch self {
            case .missingScript: return "The app is missing its room logic."
            case .script(let message): return "The room could not be worked out: \(message)"
            case .badResult: return "The room logic returned something unreadable."
            }
        }
    }

    /// These change whenever the shared logic changes. A scan keeps the stamps it was last
    /// worked out with, so an older scan is worked out again after the app is updated.
    static let coreStamp = stamp(["roomprint-core"])
    static let lidarStamp = stamp(["roomprint-core", "roomprint-lidar"])
    /// The same for what is measured in the photos: the shared logic says what to measure, PhotoEdges.swift does it.
    static let edgesStamp = lidarStamp + "." + String(PhotoEdges.version)

    private var context: JSContext?
    private var lastError: String?
    private let lock = NSLock()

    private static func source(_ name: String) throws -> (text: String, url: URL) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { throw Failure.missingScript }
        return (text, url)
    }
    private static func stamp(_ names: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for name in names {
            guard let text = try? source(name).text else { return "missing" }
            for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        }
        return String(hash, radix: 16)
    }

    private func ready() throws -> JSContext {
        if let context { return context }
        let script = try Self.source("roomprint-core")
        guard let made = JSContext() else { throw Failure.missingScript }
        made.exceptionHandler = { [weak self] _, error in self?.lastError = error?.toString() }
        made.evaluateScript(script.text, withSourceURL: script.url)
        for name in ["roomprint-shapes", "roomprint-arrange"] {
            let more = try Self.source(name)
            made.evaluateScript(more.text, withSourceURL: more.url)
        }
        if let lastError { throw Failure.script(lastError) }
        context = made
        return made
    }

    /// Reads the shared logic in ahead of time, so the first tap does not wait for it.
    func warm() { lock.withLock { _ = try? ready() } }

    /// Calls `Roomprint.<name>(arguments...)`, which must return a JSON string.
    private func call(_ name: String, _ arguments: [Any]) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let context = try ready()
        lastError = nil
        let result = context.objectForKeyedSubscript("Roomprint")?.invokeMethod(name, withArguments: arguments)
        if let lastError { throw Failure.script(lastError) }
        guard let text = result?.toString(), let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badResult }
        return object
    }

    /// A raw scan (what the scanner wrote) with what is kept beside it (where the photos
    /// belong, what the depth points and the photos measured, the sizes by tape) -> the files of the room,
    /// each as the very text to write. The Mac asks the same function, so both write the
    /// same bytes. `plan` comes with them: the plan as shapes, for the picture.
    func files(rawJSON: String, alignment: String?, lidar: String?, edges: String? = nil, tape: String?) throws -> [String: Any] {
        try call("files", [rawJSON, ["alignment": alignment ?? "", "lidar": lidar ?? "", "edges": edges ?? "", "tape": tape ?? ""]])
    }

    /// The sizes the photos show (PhotoEdges.swift): doors, windows, open doorways and the fronts of kitchen
    /// appliances, as edges.json. It goes by alignment.json, so it comes after the LiDAR check. Nil when the scan
    /// has nothing to measure that way. It takes seconds; `stop` is asked before every photo.
    static func photoCheck(rawJSON: String, alignment: String, folder: URL, progress: @escaping (Double) -> Void, stop: @escaping () -> Bool) throws -> Data? {
        let job = try shared.edgesJob(rawJSON: rawJSON, alignment: alignment)
        return job.isEmpty ? nil : try PhotoEdges.measure(folder, job: Data(job.utf8), progress: progress, stop: stop)
    }
    private func edgesJob(rawJSON: String, alignment: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let context = try ready()
        lastError = nil
        let job = context.objectForKeyedSubscript("Roomprint")?.invokeMethod("edgesJob", withArguments: [rawJSON, alignment])?.toString()
        if let lastError { throw Failure.script(lastError) }
        guard let job else { throw Failure.badResult }
        return job
    }

    /// Every size in a room, with how each one is known.
    func measures(roomJSON: String, tapeJSON: String) throws -> Measurements {
        let result = try call("measuresPackage", [roomJSON, tapeJSON])
        return try JSONDecoder().decode(Measurements.self, from: JSONSerialization.data(withJSONObject: result))
    }

    /// The room in three dimensions: its floor, walls and furniture as simple parts, the same
    /// ones the Mac viewer draws (roomprint-shapes.js). `seen`: the colours the photos show (`RoomSurfaces`).
    func shape(roomJSON: String, seen: String? = nil) throws -> RoomShape {
        lock.lock(); defer { lock.unlock() }
        let context = try ready()
        lastError = nil
        let text = context.objectForKeyedSubscript("Roomprint")?.objectForKeyedSubscript("shapes")?.invokeMethod("sceneText", withArguments: [roomJSON] + (seen.map { [$0] } ?? []))?.toString()
        if let lastError { throw Failure.script(lastError) }
        guard let text else { throw Failure.badResult }
        return try JSONDecoder().decode(RoomShape.self, from: Data(text.utf8))
    }

    /// A size as it is typed from a tape ("208", "6' 9⅞") -> metres, or nil when it is not a size.
    func tapeParse(_ text: String, units: Units) -> Double? {
        (try? ask("tapeParse", [text, units.rawValue]) { $0.isNumber ? $0.toDouble() : nil }) ?? nil
    }
    /// Metres -> the size as it would be typed: "208" in centimetres, "6' 9⅞" in feet and inches.
    func tapeText(_ metres: Double, units: Units) -> String {
        (try? ask("tapeText", [metres, units.rawValue]) { $0.toString() ?? "" }) ?? ""
    }
    /// Whether a typed size is so far from the app's own figure that it is worth asking about.
    func tapeDoubt(_ metres: Double, app: Double) -> Bool {
        (try? ask("tapeDoubt", [metres, app]) { $0.toBool() }) ?? false
    }
    /// Feet and inches the way the rest of the app shows them: to the inch, or to the half inch when `fine`.
    func feet(_ metres: Double, fine: Bool) -> String {
        (try? ask("feet", [metres, fine]) { $0.toString() ?? "" }) ?? ""
    }

    /// Width, depth and height in one line: "2.10 × 0.92 × 0.82 m". A thing's size comes as [width, height, depth].
    func sizeWords(_ size: [Double], units: Units) -> String {
        let all = [size[0], size[2], size[1]]
        return units == .m ? all.map { String(format: "%.2f", $0) }.joined(separator: " × ") + " m" : all.map { feet($0, fine: false) }.joined(separator: " × ")
    }

    /// Calls `Roomprint.<name>(arguments...)` and reads its answer while the machine is still held.
    private func ask<T>(_ name: String, _ arguments: [Any], _ read: (JSValue) -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        let context = try ready()
        lastError = nil
        guard let result = context.objectForKeyedSubscript("Roomprint")?.invokeMethod(name, withArguments: arguments) else { throw Failure.badResult }
        if let lastError { throw Failure.script(lastError) }
        return read(result)
    }

    /// A room plus a model's answer (or a saved design) -> the changed room, or `ok: false` with a reason.
    func applyReply(roomJSON: String, reply: String, tapeJSON: String, earlier: String? = nil) throws -> [String: Any] { try call("applyReply", [roomJSON, reply, tapeJSON, earlier ?? ""]) }

    /// The things that can be added to a room, in groups (roomprint-arrange.js).
    func catalogue() -> [CatalogueGroup] {
        lock.lock(); defer { lock.unlock() }
        guard let text = (try? ready())?.objectForKeyedSubscript("Roomprint")?.objectForKeyedSubscript("arrange")?.invokeMethod("catalogue", withArguments: [])?.toString() else { return [] }
        return (try? JSONDecoder().decode([CatalogueGroup].self, from: Data(text.utf8))) ?? []
    }
    /// Starts arranging a room, going on from a design's changes when there are some.
    func arrange(roomJSON: String, editsJSON: String?) throws -> ArrangeSession {
        lock.lock(); defer { lock.unlock() }
        let context = try ready()
        lastError = nil
        let made = context.objectForKeyedSubscript("Roomprint")?.objectForKeyedSubscript("arrange")?.invokeMethod("begin", withArguments: [roomJSON, editsJSON ?? ""])
        if let lastError { throw Failure.script(lastError) }
        guard let made, made.isObject else { throw Failure.badResult }
        return ArrangeSession(made, in: self)
    }
    /// One call to something the shared logic handed out, under the same lock as every other call.
    fileprivate func ask(_ object: JSValue, _ name: String, _ arguments: [Any]) -> JSValue? {
        lock.lock(); defer { lock.unlock() }
        lastError = nil
        let result = object.invokeMethod(name, withArguments: arguments)
        if let lastError { print("Roomprint.arrange.\(name): \(lastError)"); return nil }
        return result
    }

    /// The LiDAR check (roomprint-lidar.js): lines the photos up with the plan, then measures
    /// the ceiling, the tops of things and the wall surfaces again from the depth maps in
    /// `folder`. Returns the two answers as the text of the files they are kept in beside
    /// the scan, alignment.json and lidar.json. It takes seconds, not milliseconds, so it
    /// gets a JavaScript machine of its own and leaves the one the screens use free. `stop` is asked
    /// after every photo; then it throws `PhotoEdges.Failure.cancelled`.
    static func lidarCheck(rawJSON: String, folder: URL, stop: @escaping () -> Bool = { false }, progress: @escaping (Double, String) -> Void) throws -> (alignment: String, lidar: String) {
        // The machine goes as soon as it is done, with all it has in its memory, and not some time later.
        try autoreleasepool { try lidarRun(rawJSON: rawJSON, folder: folder, stop: stop, progress: progress) }
    }
    private static func lidarRun(rawJSON: String, folder: URL, stop: @escaping () -> Bool, progress: @escaping (Double, String) -> Void) throws -> (alignment: String, lidar: String) {
        let core = try source("roomprint-core"), lidar = try source("roomprint-lidar")
        guard let machine = JSVirtualMachine(), let context = JSContext(virtualMachine: machine) else { throw Failure.missingScript }
        var problem: String?
        context.exceptionHandler = { _, error in problem = error?.toString() }
        context.evaluateScript(core.text, withSourceURL: core.url)
        context.evaluateScript(lidar.text, withSourceURL: lidar.url)
        if let problem { throw Failure.script(problem) }

        // The depth maps are handed over as they are on disk, without being copied into strings.
        let read: @convention(block) (String) -> JSValue? = { name in
            guard let current = JSContext.current() else { return nil }
            guard !name.contains(".."), let data = try? Data(contentsOf: folder.appendingPathComponent(name)), !data.isEmpty else { return JSValue(nullIn: current) }
            let count = data.count
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
            data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: count)
            var exception: JSValueRef?
            guard let buffer = JSObjectMakeArrayBufferWithBytesNoCopy(current.jsGlobalContextRef, bytes, count, { pointer, _ in pointer?.deallocate() }, nil, &exception) else {
                bytes.deallocate()
                return JSValue(nullIn: current)
            }
            return JSValue(jsValueRef: buffer, in: current)
        }
        var told = -1.0, said = "", cleared = 0.0, stopped = false
        let report: @convention(block) (Double, String) -> Bool = { fraction, words in
            // It reports after every photo; the screen hears of each new step and each further hundredth.
            if words != said || fraction - told >= 0.01 || fraction >= 1 { told = fraction; said = words; progress(fraction, words) }
            // The depth maps it has finished with are let go as it goes along. (The machine keeps this block: if the block kept
            // the machine as well, neither would ever go. So it asks which one it is called from.)
            if fraction - cleared > 0.1 { cleared = fraction; JSGarbageCollect(JSContext.current()?.jsGlobalContextRef) }
            if !stopped { stopped = stop() }
            return !stopped
        }
        context.setObject(unsafeBitCast(read, to: AnyObject.self), forKeyedSubscript: "nativeRead" as NSString)
        context.setObject(unsafeBitCast(report, to: AnyObject.self), forKeyedSubscript: "nativeProgress" as NSString)
        context.setObject(rawJSON, forKeyedSubscript: "rawText" as NSString)
        let result = context.evaluateScript("Roomprint.lidar.processFiles(rawText, nativeRead, nativeProgress)")
        if stopped { throw PhotoEdges.Failure.cancelled }
        if let problem { throw Failure.script(problem) }
        guard let text = result?.toString(), let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let alignment = object["alignment.json"] as? String, let lidar = object["lidar.json"] as? String else { throw Failure.badResult }
        return (alignment, lidar)
    }
}

/// One sitting of moving things about in the shared logic. It keeps the room, what has been
/// done to it and what can be undone; what it says comes back as JSON.
final class ArrangeSession {
    private let object: JSValue
    private let core: Core
    fileprivate init(_ object: JSValue, in core: Core) { self.object = object; self.core = core }

    func text(_ name: String, _ arguments: Any...) -> String? { core.ask(object, name, arguments).flatMap { $0.isString ? $0.toString() : nil } }
    @discardableResult
    func does(_ name: String, _ arguments: Any...) -> Bool { core.ask(object, name, arguments)?.toBool() ?? false }
    func read<T: Decodable>(_ name: String, _ arguments: Any..., as type: T.Type) -> T? {
        guard let text = core.ask(object, name, arguments)?.toString() else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(text.utf8))
    }
}

extension Dictionary where Key == String, Value == Any {
    /// One part of a JSON result, decoded into a Swift type.
    func decode<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        guard let part = self[key], JSONSerialization.isValidJSONObject(part),
              let data = try? JSONSerialization.data(withJSONObject: part) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    func json(_ key: String, pretty: Bool = false) -> Data? {
        guard let part = self[key], JSONSerialization.isValidJSONObject(part) else { return nil }
        return try? JSONSerialization.data(withJSONObject: part, options: pretty ? [.prettyPrinted, .sortedKeys] : [])
    }
}
