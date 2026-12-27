import Foundation
import UIKit

/// One scanned room on this phone: a folder in Documents/scans.
struct Scan: Identifiable, Hashable {
    let id: String
    let folder: URL
    var name: String
    var date: Date?
    var ceiling: Double?
    var floorArea: Double
    var things: Int
    var photos: Int
    var backed = 0                 // sizes the LiDAR points stand behind
    var taped = 0                  // sizes checked with a tape
    var built: Date?               // when its files were last worked out
    var pictured: Date?            // when its real floor and walls were last put together from the photos
    var gap: Gap?

    /// A part of the measuring that did not come to its end. The sizes are rougher for it, and it can be tried again.
    enum Gap { case lidar, photos }

    var planURL: URL { folder.appendingPathComponent("floorplan.png") }
    var modelURL: URL { folder.appendingPathComponent("room.usdz") }
    var drawingURL: URL { folder.appendingPathComponent("drawing.json") }
}

/// The result of applying a list of changes to a room.
struct DesignResult {
    var name: String
    var notes: String?
    var log: [EditLogLine]
    var warnings: [EditWarning]
    var scene: PlanScene
    var roomJSON: String
    var brief: String
    var editsJSON: Data
    /// Its plan as an AI gets to see it.
    var planJSON: Data?
}

/// One lock for each scan folder.
final class FolderLocks: @unchecked Sendable {
    private var all: [String: NSLock] = [:]
    private let gate = NSLock()
    func lock(for key: String) -> NSLock {
        gate.lock(); defer { gate.unlock() }
        if let found = all[key] { return found }
        let made = NSLock()
        all[key] = made
        return made
    }
}

/// built.json: which version of the shared logic a scan's files were worked out with.
struct Built: Codable {
    var core: String
    var lidar: String
    var lidarSeconds: Double?      // how long the LiDAR check took on this phone
    var lidarProblem: String?      // why it could not run, when it could not
    var edges: String?             // the same for what was measured in the photos
    var edgesSeconds: Double?
    var edgesProblem: String?
    var of: String?                // from which raw.json and which sizes by tape: when each was last changed
    var app: String?               // by which build of the app
    var at: String

    /// Something went wrong, and this is a newer app, which may have the cure.
    var deservesAnotherTry: Bool { (lidarProblem != nil || edgesProblem != nil) && app != Unfinished.app }
}

/// The scans on this phone, and the work on them. A screen is drawn again only when something that it
/// shows has changed: while a scan is being worked out that is its progress line and nothing else.
@MainActor @Observable
final class ScanStore {
    struct Work: Equatable {
        /// Over everything that is done for the room now, so it only grows.
        var fraction = 0.0
        var step: String
        var brief: String
        /// Another room has its turn first.
        var waits = false
        /// How much of the way this part of the work takes.
        var stretch = 0.0...1.0
        var words: String { waits ? step : "\(step) · \(Int((fraction * 100).rounded())) %" }
        /// The two parts, the second after the first.
        static let sizes = "Measuring again", look = "Adding the real look"
        /// Where one passes into the other. On an iPhone 17 Pro the first took 17 of 26 seconds, and 5 of 9 for a smaller room.
        static let turn = 0.6
    }

    private(set) var scans: [Scan] = []
    /// Whether the list has been read yet. Until then an empty one means nothing.
    private(set) var loaded = false
    @ObservationIgnored private var asked = 0          // readings of the list: how many were asked for,
    @ObservationIgnored private var shown = 0          // and the newest that is shown
    /// Scans that could not be worked out, and how raw.json was then; tried again only when it changes.
    private(set) var hopeless: [String: Date] = [:]
    @ObservationIgnored private var plain: [String: Date] = [:]     // scans whose floor and walls could not be made from the photos, and when they had been worked out
    /// Scans being worked out again right now, and how far each has got.
    private(set) var working: [String: Work] = [:]
    /// The room that is open on the screen has its turn before the others.
    @ObservationIgnored var front: String?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var wishes = 0         // how often that has been asked for

    @ObservationIgnored private var given: [String: String] = [:]   // new names, from the moment they are typed until they are in the files
    @ObservationIgnored private var writing = 0                     // changes that are being written down
    @ObservationIgnored private var mended = Set<String>()

    /// Why the slow work has to wait: the camera needs the memory, somebody has changed something and wants to see it, or the app has been left for too long.
    enum Hold { case camera, change, away }
    @ObservationIgnored private var holds: Set<Hold> = []
    /// Nothing at all is worked out meanwhile. (After the app has been left, what is under way may still come to its end.)
    private var isBusy: Bool { holds.contains(.camera) || holds.contains(.change) }
    private let halt = Halt(), busy = Halt()
    /// A word to the work on another thread that it is to stop.
    private final class Halt: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool { get { lock.lock(); defer { lock.unlock() }; return on } set { lock.lock(); on = newValue; lock.unlock() } }
    }
    @ObservationIgnored private var comeback: NSObjectProtocol?

    init() {
        comeback = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hold(.away, false) } }
    }
    func hold(_ why: Hold, _ on: Bool) {
        guard on != holds.contains(why) else { return }
        if on { holds.insert(why) } else { holds.remove(why) }
        if why == .camera { Easel.camera(on); if on { RoomPictures.rest() } }
        halt.isOn = !holds.isEmpty
        busy.isOn = isBusy
        if holds.isEmpty { refreshStale() }
    }

    nonisolated static let locks = FolderLocks()
    nonisolated static let sampleID = "sample-living-room"

    nonisolated static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("scans", isDirectory: true)
    }

    /// Reads the list again. What the list shows afterwards is at least as new as this call.
    func reload() async {
        asked += 1
        let mine = asked
        let found = await Task.detached(priority: .userInitiated) { Self.list() }.value
        guard mine > shown else { return }          // a later reading was quicker
        shown = mine
        let named = found.map { scan in var scan = scan; if let name = given[scan.id] { scan.name = name }; return scan }
        if scans != named { scans = named }
        if !loaded { loaded = true }
    }
    nonisolated private static func list() -> [Scan] {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { scan(at: $0) }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
    /// While a scan is being made, what there is of it is written down every few seconds (`underway.json`). One that was broken
    /// off, by a flat battery or because the app went down, goes on from there. Answers how many there were.
    /// Asked once, at the start: no scan is being made then.
    nonisolated static func rescue() -> Int {
        let fm = FileManager.default
        var saved = 0
        for folder in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let note = folder.appendingPathComponent("underway.json"), raw = folder.appendingPathComponent("raw.json")
            guard fm.fileExists(atPath: note.path) else { continue }
            if fm.fileExists(atPath: raw.path) { try? fm.removeItem(at: note); continue }
            guard let data = try? Data(contentsOf: note), var room = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let photos = (room["photos"] as? [[String: Any]] ?? []).filter { ($0["file"] as? String).map { fm.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? false }
            let walls = (room["surfaces"] as? [[String: Any]] ?? []).filter { $0["category"] as? String == "wall" }.count
            // Barely begun: nobody would know it again.
            guard walls >= 2, photos.count >= 5 else { try? fm.removeItem(at: folder); continue }
            room["photos"] = photos
            guard let whole = try? JSONSerialization.data(withJSONObject: room), (try? whole.write(to: raw, options: .atomic)) != nil else { continue }
            try? fm.removeItem(at: note)
            saved += 1
        }
        return saved
    }
    /// What else a broken-off scan has left behind: photos without a room, which nobody would ever get to see.
    /// Only from more than a week ago, so it is never one that is just being copied in.
    nonisolated static func sweep() {
        let fm = FileManager.default
        for folder in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where folder.lastPathComponent.hasPrefix("room-") {
            let raw = folder.appendingPathComponent("raw.json").path, date = (try? fm.attributesOfItem(atPath: folder.appendingPathComponent("photos").path))?[.modificationDate] as? Date
            guard !fm.fileExists(atPath: raw), !fm.fileExists(atPath: folder.appendingPathComponent("room.json").path), let date, date.timeIntervalSinceNow < -7 * 86_400 else { continue }
            try? fm.removeItem(at: folder)
        }
    }
    func scan(_ id: String) -> Scan? { scans.first { $0.id == id } }

    nonisolated private static func scan(at folder: URL) -> Scan? {
        guard let room = try? Data(contentsOf: folder.appendingPathComponent("room.json")),
              let doc = try? JSONDecoder().decode(RoomDoc.self, from: room) else {
            // Scanned but never worked out: the app was closed in the middle, or the folder was
            // copied in. It is listed all the same, and `refreshStale` works it out.
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("raw.json")),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return Scan(id: folder.lastPathComponent, folder: folder, name: raw["name"] as? String ?? "Room",
                        date: (raw["capturedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                        floorArea: 0, things: (raw["objects"] as? [Any])?.count ?? 0, photos: (raw["photos"] as? [Any])?.count ?? 0)
        }
        let summary = (try? Data(contentsOf: folder.appendingPathComponent("summary.json"))).flatMap { try? JSONDecoder().decode(RoomSummary.self, from: $0) }
        let stamp = folder.appendingPathComponent(FileManager.default.fileExists(atPath: folder.appendingPathComponent("built.json").path) ? "built.json" : "room.json"), built = built(in: folder)
        // Renamed, and the app closed before the room's files were written again: the new name stands in raw.json already.
        let renamed = built.map { $0.of != inputs(folder) } == true ? (try? Data(contentsOf: folder.appendingPathComponent("raw.json"))).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["name"] as? String : nil
        return Scan(id: folder.lastPathComponent, folder: folder, name: renamed ?? summary?.title ?? doc.name,
                    date: doc.capturedAt.flatMap { ISO8601DateFormatter().date(from: $0) },
                    ceiling: summary?.ceilingHeight, floorArea: summary?.floorArea ?? 0, things: doc.objects.count, photos: doc.photos.count,
                    backed: summary?.sizes?.backed ?? 0, taped: summary?.sizes?.checked ?? 0,
                    built: (try? stamp.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, pictured: RoomSurfaces.made(in: folder),
                    gap: built?.lidarProblem != nil ? .lidar : built?.edgesProblem != nil ? .photos : nil)
    }

    /// A fresh folder for a scan that is about to start.
    nonisolated static func newFolder(date: Date = Date()) -> URL {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        stamp.locale = Locale(identifier: "en_US_POSIX")
        return root.appendingPathComponent("room-" + stamp.string(from: date), isDirectory: true)
    }

    // MARK: From what the scanner wrote to what the screens show

    nonisolated static func built(in folder: URL) -> Built? {
        (try? Data(contentsOf: folder.appendingPathComponent("built.json"))).flatMap { try? JSONDecoder().decode(Built.self, from: $0) }
    }
    /// Were this scan's files made by an older version of the shared logic, or before its sizes were measured again? Is one of them gone, or half gone?
    /// Or did an older app not get to the end of it?
    nonisolated static func needsBuild(_ folder: URL) -> Bool {
        guard let built = built(in: folder), ["room.json", "drawing.json", "summary.json"].allSatisfy({ Whole.json(folder.appendingPathComponent($0)) }) else { return true }
        return built.core != Core.coreStamp || built.lidar != Core.lidarStamp || built.edges != Core.edgesStamp || built.of != inputs(folder) || built.deservesAnotherTry
    }
    /// When what a person can change was last changed: the name, in raw.json, and the sizes by tape.
    nonisolated private static func inputs(_ folder: URL) -> String {
        ["raw.json", "tape.json"].map { name in
            let date = (try? folder.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return date.map { String(Int(($0.timeIntervalSince1970 * 1000).rounded())) } ?? "-"
        }.joined(separator: " ")
    }

    /// When what the scanner wrote was last changed. Nil when it is not there.
    nonisolated private static func rawDate(_ folder: URL) -> Date? {
        (try? folder.appendingPathComponent("raw.json").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// raw.json and the depth maps -> alignment.json and lidar.json (the LiDAR check), these and
    /// the photos -> edges.json (doors, windows and appliances, measured in the photos), then
    /// room.json, ROOM.md, floorplan.svg, floorplan.png, drawing.json, summary.json,
    /// share.json and built.json. raw.json itself is never changed.
    ///
    /// The LiDAR check is the slow part. It runs when the scan has depth maps and has not
    /// been checked by this version of the logic; `lidar: false` leaves it for later.
    /// `stop` is asked now and then while it measures: then it throws, and is begun again another time.
    nonisolated static func build(folder: URL, lidar: Bool = true, stop: @escaping () -> Bool = { false }, progress: ((Double, String) -> Void)? = nil) throws {
        // One at a time for each scan, so two writers never leave half of each other's files.
        let turn = locks.lock(for: folder.lastPathComponent)
        turn.lock(); defer { turn.unlock() }
        let fm = FileManager.default
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func text(_ name: String) -> String? { try? String(contentsOf: file(name), encoding: .utf8) }

        // The camera needs the phone for itself, or the scan has been deleted meanwhile.
        func gone() -> Bool { stop() || !fm.fileExists(atPath: file("raw.json").path) }
        let of = inputs(folder)          // before they are read: what changes from now on is for the next time
        let rawData = try Data(contentsOf: file("raw.json")), rawText = String(decoding: rawData, as: UTF8.self)
        guard let raw = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else { throw Core.Failure.badResult }
        let hasDepth = (raw["photos"] as? [[String: Any]] ?? []).contains { $0["depth"] != nil }
        let before = built(in: folder)
        var stamp = Core.lidarStamp, seconds = before?.lidarSeconds, problem = before?.lidarProblem
        // Checked already by this version of the logic? A check that failed is not tried again until there is a newer app.
        let again = before?.deservesAnotherTry == true
        let checked = before?.lidar == Core.lidarStamp && (problem != nil && !again || fm.fileExists(atPath: file("lidar.json").path))
        if hasDepth, !checked {
            if lidar, Unfinished.broke(.sizes, folder, with: Core.lidarStamp) {
                try? fm.removeItem(at: file("alignment.json"))
                try? fm.removeItem(at: file("lidar.json"))
                seconds = nil
                problem = Unfinished.words
            } else if lidar {
                let started = Date()
                do {
                    let got = try Unfinished.run(.sizes, folder, with: Core.lidarStamp) {
                        if Launch.fails("sizes") { throw Core.Failure.badResult }
                        return try Core.lidarCheck(rawJSON: rawText, folder: folder, stop: gone) { fraction, words in progress?(fraction * 0.45, words) }
                    }
                    try Data(got.alignment.utf8).write(to: file("alignment.json"), options: .atomic)
                    try Data(got.lidar.utf8).write(to: file("lidar.json"), options: .atomic)
                    seconds = Date().timeIntervalSince(started)
                    problem = nil
                } catch PhotoEdges.Failure.cancelled {
                    throw PhotoEdges.Failure.cancelled
                } catch {
                    // The scan is still good without the check: it keeps the scanner's own figures.
                    try? fm.removeItem(at: file("alignment.json"))
                    try? fm.removeItem(at: file("lidar.json"))
                    seconds = nil
                    problem = error.localizedDescription
                }
            } else {
                // What an older version measured is not shown beside what this one worked out.
                try? fm.removeItem(at: file("alignment.json"))
                try? fm.removeItem(at: file("lidar.json"))
                stamp = "pending"
            }
        }
        // Then the sizes the photos show. They go by how the photos were lined up, so when that is new they are measured anew.
        var edges = Core.edgesStamp, edgesSeconds = before?.edgesSeconds, edgesProblem = before?.edgesProblem
        if hasDepth, !checked || before?.edges != Core.edgesStamp || edgesProblem != nil && again {
            try? fm.removeItem(at: file("edges.json"))
            edgesSeconds = nil; edgesProblem = nil
            if !lidar { edges = "pending" } else if Unfinished.broke(.photos, folder, with: Core.edgesStamp) { edgesProblem = Unfinished.words } else if let lined = text("alignment.json") {
                let started = Date()
                do {
                    let got = try Unfinished.run(.photos, folder, with: Core.edgesStamp) {
                        if Launch.fails("photos") { throw Core.Failure.badResult }
                        return try Core.photoCheck(rawJSON: rawText, alignment: lined, folder: folder, progress: { progress?(0.45 + $0 * 0.45, "Measuring in the photos") }, stop: gone)
                    }
                    try got?.write(to: file("edges.json"), options: .atomic)
                    edgesSeconds = Date().timeIntervalSince(started)
                } catch PhotoEdges.Failure.cancelled {
                    throw PhotoEdges.Failure.cancelled          // the scan has been deleted meanwhile, or the camera needs the phone for itself
                } catch {
                    edgesProblem = error.localizedDescription          // the scan is still good without them
                }
            }
        }
        progress?(0.92, "Writing the room down")
        // The shared logic hands back each file as the text to write, the same text the Mac writes.
        let package = try Core.shared.files(rawJSON: rawText, alignment: text("alignment.json"), lidar: text("lidar.json"), edges: text("edges.json"), tape: tapeJSON(in: folder))
        guard let plan = package.decode("plan", as: Plan.self) else { throw Core.Failure.badResult }
        for name in ["room.json", "ROOM.md", "floorplan.svg", "drawing.json", "summary.json", "share.json"] {
            guard let written = package[name] as? String else { throw Core.Failure.badResult }
            try Data(written.utf8).write(to: file(name), options: .atomic)
        }
        if let png = PlanRenderer.image(plan).pngData() { try png.write(to: file("floorplan.png"), options: .atomic) }
        let done = Built(core: Core.coreStamp, lidar: stamp, lidarSeconds: seconds, lidarProblem: problem,
                         edges: edges, edgesSeconds: edgesSeconds, edgesProblem: edgesProblem, of: of, app: Unfinished.app, at: ISO8601DateFormatter().string(from: Date()))
        try JSONEncoder().encode(done).write(to: file("built.json"), options: .atomic)
        progress?(1, "Writing the room down")
    }

    /// Works out again, off the main thread, every scan whose files were made by an older version of
    /// the shared logic or without the LiDAR check, and puts the real floor and walls together for
    /// those that are without them. The open room has its turn first, then the newest, and each is
    /// finished before the next begins.
    func refreshStale() {
        wishes += 1
        guard !refreshing else { return }
        refreshing = true
        Task {
            // Left for longer than the phone lets it work, it stops and gives its memory back.
            let rest = Rest { self.hold(.away, true) }
            defer { rest.end(); refreshing = false; if !working.isEmpty { working = [:] } }
            var rounds: [String: Int] = [:], measured: String?
            // After each piece of work it looks at all of them again: one may have been added meanwhile, or changed, or opened.
            while !isBusy {
                let wish = wishes, (stale, bare) = await toDo()
                rest.begin()
                let left = scans.filter { stale.contains($0.id) || holds.isEmpty && bare.contains($0.id) }
                guard !isBusy, let next = left.first(where: { $0.id == front }) ?? left.first else {
                    if wish != wishes { continue }          // somebody has asked while it was looking
                    break
                }
                // All the lines change over in one go: none goes for a moment and comes back.
                var lines: [String: Work] = [:]
                for scan in left { lines[scan.id] = Work(step: "Waiting its turn", brief: stale.contains(scan.id) ? Work.sizes : Work.look, waits: true) }
                if stale.contains(next.id) {
                    lines[next.id] = Work(step: "Reading the scan", brief: Work.sizes, stretch: 0...(next.photos > 0 && holds.isEmpty ? Work.turn : 1))
                } else {
                    let from = measured == next.id ? Work.turn : 0
                    lines[next.id] = Work(fraction: from, step: "Putting the real floor and walls together", brief: Work.look, stretch: from...1)
                }
                if working != lines { working = lines }
                if stale.contains(next.id) {
                    rounds[next.id, default: 0] += 1
                    await measure(next, round: rounds[next.id, default: 1])
                    measured = next.id
                } else { await addLook(to: next) }
                await reload()          // the new figures first, and then the lines
            }
        }
    }
    /// The scans that have to be worked out again, and those that only lack their real floor and walls.
    private func toDo() async -> (Set<String>, Set<String>) {
        let all = scans, hopeless = hopeless, plain = plain
        return await Task.detached(priority: .userInitiated) {
            var stale = Set<String>(), bare = Set<String>()
            for scan in all {
                let folder = scan.folder
                if scan.built == nil || Self.needsBuild(folder) || Self.isOldSample(folder), hopeless[scan.id] != Self.rawDate(folder) { stale.insert(scan.id) }
                else if scan.built != nil, plain[scan.id] != scan.built, Surfaces.wanted(folder), !Unfinished.broke(.pictures, folder, with: String(Surfaces.version)) { bare.insert(scan.id) }
            }
            return (stale, bare)
        }.value
    }
    private func measure(_ scan: Scan, round: Int) async {
        let folder = scan.folder, id = scan.id, busy = busy
        let still = await Task.detached(priority: .userInitiated) { () -> Date? in
            if Self.isOldSample(folder) { Self.layOutSample() }
            do {
                try Self.build(folder: folder, stop: { busy.isOn }) { fraction, step in
                    Task { @MainActor in self.tell(id, fraction, step) }
                }
                return round >= 3 && Self.needsBuild(folder) ? Self.rawDate(folder) : nil
            } catch PhotoEdges.Failure.cancelled { return nil } catch { return Self.rawDate(folder) }
        }.value
        // The same raw.json would fail the same way again, for ever. (Nil when it went well, or when the scan has been deleted meanwhile.)
        if hopeless[id] != still { hopeless[id] = still }
    }
    /// Puts the real floor and walls of one scan together from its photos.
    private func addLook(to scan: Scan) async {
        let folder = scan.folder, id = scan.id, halt = halt
        let done = await Task.detached(priority: .userInitiated) {
            // It stops when it has to wait, and when the scan has been deleted meanwhile.
            Self.paint(folder) { part in
                Task { @MainActor in self.tell(id, part) }
                return !halt.isOn && FileManager.default.fileExists(atPath: folder.path)
            }
        }.value
        // What could not be done is not tried again before the scan itself has changed, or the app is opened anew.
        if done == .failed { plain[id] = scan.built }
    }
    /// How far the work on a scan has got. It is news only when the figure on the screen changes. A word from the measuring (it
    /// names its step) that comes late does not count for the pictures.
    private func tell(_ id: String, _ fraction: Double, _ step: String? = nil) {
        guard let was = working[id], (was.brief == Work.look) == (step == nil) else { return }
        var now = was
        now.waits = false
        now.step = step ?? was.step
        now.fraction = max(was.fraction, ((was.stretch.lowerBound + min(1, fraction) * (was.stretch.upperBound - was.stretch.lowerBound)) * 100).rounded() / 100)
        if now != was { working[id] = now }
    }
    /// One that was told to stop is begun again another time; what was there before stays until then.
    private enum Painted { case done, stopped, failed }
    nonisolated private static func paint(_ folder: URL, _ progress: @escaping (Double) -> Bool) -> Painted {
        let turn = locks.lock(for: folder.lastPathComponent)
        turn.lock(); defer { turn.unlock() }
        do { try Unfinished.run(.pictures, folder, with: String(Surfaces.version)) { _ = try Surfaces.build(folder: folder, progress: progress) } } catch Surfaces.Problem.stopped { return .stopped } catch { return .failed }
        // If they were wanted all the same, they would be made over and over.
        return Surfaces.wanted(folder) ? .failed : .done
    }
    /// Lets the work go on for the half minute that the phone allows after the app has been left.
    @MainActor private final class Rest {
        private var id = UIBackgroundTaskIdentifier.invalid
        private let over: () -> Void
        init(over: @escaping () -> Void) { self.over = over }
        func begin() {
            guard id == .invalid else { return }
            id = UIApplication.shared.beginBackgroundTask(withName: "Working a room out") { [weak self] in MainActor.assumeIsolated { self?.over(); self?.end() } }
        }
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    /// After a change the description and the plan must carry (a new name, a size by tape):
    /// writes them again off the main thread, then tells the screens. What takes long makes way for it.
    func rewrite(_ scan: Scan) async {
        let folder = scan.folder
        writing += 1
        hold(.change, true)
        await Task.detached(priority: .userInitiated) { try? Self.build(folder: folder, lidar: false) }.value
        await reload()
        writing -= 1
        if writing == 0 { hold(.change, false) }
    }
    /// The files of a scan say that they are in order, and yet its plan cannot be read. It is worked out once more; when that does not help, nothing will.
    func mend(_ scan: Scan) {
        guard scan.built != nil, working[scan.id].map({ $0.brief == Work.look }) ?? true, hopeless[scan.id] == nil else { return }
        guard mended.insert(scan.id).inserted else { hopeless[scan.id] = Self.rawDate(scan.folder); return }
        try? FileManager.default.removeItem(at: scan.folder.appendingPathComponent("built.json"))
        refreshStale()
    }

    /// Somebody wants a part of the measuring tried again that did not come to its end.
    func again(_ scan: Scan) {
        guard working[scan.id] == nil else { return }
        Unfinished.forget(scan.folder)
        hopeless[scan.id] = nil
        try? FileManager.default.removeItem(at: scan.folder.appendingPathComponent("built.json"))
        refreshStale()
    }

    /// On every screen it has the new name at once; in its files a moment later.
    func rename(_ scan: Scan, to name: String) async {
        given[scan.id] = name
        defer { given[scan.id] = nil }
        if let i = scans.firstIndex(where: { $0.id == scan.id }) { scans[i].name = name }
        let url = scan.folder.appendingPathComponent("raw.json")
        let written = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let data = try? Data(contentsOf: url), var raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            raw["name"] = name
            guard let out = try? JSONSerialization.data(withJSONObject: raw) else { return false }
            return (try? out.write(to: url, options: .atomic)) != nil
        }.value
        if written { await rewrite(scan) } else { given[scan.id] = nil; await reload() }
    }

    /// It leaves the list at once; its files, hundreds of them, go a moment later.
    func delete(_ scan: Scan) {
        scans.removeAll { $0.id == scan.id }
        working[scan.id] = nil
        let folder = scan.folder
        Task {
            await Task.detached(priority: .userInitiated) {
                // Out of the list's folder first, in one step: nothing half deleted is ever found there, whatever happens next.
                let bin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let away = (try? FileManager.default.moveItem(at: folder, to: bin)) != nil
                try? FileManager.default.removeItem(at: away ? bin : folder)
            }.value
            await reload()
        }
    }

    /// Adds the made-up sample room, pictures and depth maps included, so the app can be
    /// tried on a device that cannot scan. It opens at once; the LiDAR check follows.
    @discardableResult
    func addSample() async -> Scan? {
        let have = scan(Self.sampleID), folder = Self.root.appendingPathComponent(Self.sampleID, isDirectory: true)
        let new = await Task.detached(priority: .userInitiated) {
            if have?.built != nil, !Self.needsBuild(folder), !Self.isOldSample(folder) { return false }
            Self.layOutSample()
            try? Self.build(folder: folder, lidar: false)
            if Launch.copies > 0 { Self.copySample(Launch.copies) }
            return true
        }.value
        guard new else { return have }
        await reload()
        refreshStale()
        return scan(Self.sampleID)
    }
    /// The made-up room as the app carries it, and as it lies in a folder.
    nonisolated private static func sample(_ folder: URL? = nil) -> (data: Data, raw: [String: Any])? {
        guard let url = folder?.appendingPathComponent("raw.json") ?? Bundle.main.url(forResource: "sample-raw", withExtension: "json"), let data = try? Data(contentsOf: url),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (data, raw)
    }
    /// Its shapes, without putting it on the list.
    nonisolated static func sampleShape() -> RoomShape? {
        guard let raw = sample()?.data, let made = try? Core.shared.files(rawJSON: String(decoding: raw, as: UTF8.self), alignment: nil, lidar: nil, tape: nil), let room = made["room.json"] as? String else { return nil }
        return try? Core.shared.shape(roomJSON: room)
    }
    /// Is this the made-up room, but not the one the app carries now? Then an older version of the app put it there.
    nonisolated private static func isOldSample(_ folder: URL) -> Bool {
        guard folder.lastPathComponent == sampleID, let new = sample(), let old = sample(folder) else { return false }
        return new.raw["fingerprint"] as? String != old.raw["fingerprint"] as? String
    }
    /// Copies the made-up room out of the app. What somebody added to an older one stays: its name, sizes by tape, designs.
    nonisolated private static func layOutSample() {
        guard let new = sample() else { return }
        let turn = locks.lock(for: sampleID)
        turn.lock(); defer { turn.unlock() }
        let fm = FileManager.default, folder = root.appendingPathComponent(sampleID, isDirectory: true), name = sample(folder)?.raw["name"] as? String
        for old in ["photos", "depth", "surfaces", "surfaces.json", "alignment.json", "lidar.json", "edges.json", "built.json"] { try? fm.removeItem(at: folder.appendingPathComponent(old)) }
        for part in ["photos", "depth"] { try? fm.createDirectory(at: folder.appendingPathComponent(part), withIntermediateDirectories: true) }
        func copy(_ name: String, _ ending: String, to path: String) {
            guard let from = Bundle.main.url(forResource: name, withExtension: ending) else { return }
            try? fm.copyItem(at: from, to: folder.appendingPathComponent(path))
        }
        // The pictures and depth maps travel in the app under their own endings (see tools/make-sample.js).
        for photo in new.raw["photos"] as? [[String: Any]] ?? [] {
            guard let path = photo["file"] as? String else { continue }
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            copy("sample-" + stem, "photo", to: path)
            if let depth = (photo["depth"] as? [String: Any])?["file"] as? String { copy("sample-" + stem, "depth", to: depth) }
        }
        var data = new.data
        if let name, name != new.raw["name"] as? String {
            var raw = new.raw
            raw["name"] = name
            data = (try? JSONSerialization.data(withJSONObject: raw)) ?? data
        }
        try? data.write(to: folder.appendingPathComponent("raw.json"), options: .atomic)
    }

    /// For a scripted run: other rooms beside the made-up one, each a minute newer than the last.
    nonisolated private static func copySample(_ count: Int) {
        let fm = FileManager.default, from = root.appendingPathComponent(sampleID, isDirectory: true), clock = ISO8601DateFormatter()
        guard let date = (sample(from)?.raw["capturedAt"] as? String).flatMap(clock.date) else { return }
        for n in 1...count {
            let to = root.appendingPathComponent(sampleID + "-copy-\(n)", isDirectory: true)
            guard (try? fm.copyItem(at: from, to: to)) != nil else { continue }
            for file in ["raw.json", "room.json"].map(to.appendingPathComponent) {
                guard let data = try? Data(contentsOf: file), var room = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                room["name"] = "Copy \(n)"
                room["capturedAt"] = clock.string(from: date.addingTimeInterval(Double(n) * 60))
                try? JSONSerialization.data(withJSONObject: room).write(to: file, options: .atomic)
            }
        }
    }

    /// Throws the made-up room away, with any sizes and designs added to it, and the copies of it that a scripted run has made.
    func removeSample() async {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            for folder in (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? [] where folder.lastPathComponent == Self.sampleID || folder.lastPathComponent.hasPrefix(Self.sampleID + "-copy-") { try? fm.removeItem(at: folder) }
        }.value
        await reload()
    }

    // MARK: What a scan folder holds

    nonisolated static func room(of scan: Scan) -> RoomDoc? {
        (try? Data(contentsOf: scan.folder.appendingPathComponent("room.json"))).flatMap { try? JSONDecoder().decode(RoomDoc.self, from: $0) }
    }
    nonisolated static func summary(of scan: Scan) -> RoomSummary? {
        (try? Data(contentsOf: scan.folder.appendingPathComponent("summary.json"))).flatMap { try? JSONDecoder().decode(RoomSummary.self, from: $0) }
    }
    /// The plan for the screen. Nil for a scan that has not been worked out by this version yet.
    nonisolated static func scene(of scan: Scan) -> PlanScene? {
        (try? Data(contentsOf: scan.drawingURL)).flatMap { try? JSONDecoder().decode(Drawing.self, from: $0) }.map(PlanScene.init)
    }
    nonisolated static func brief(of scan: Scan) -> String {
        (try? String(contentsOf: scan.folder.appendingPathComponent("ROOM.md"), encoding: .utf8)) ?? ""
    }
    /// The description, the plan picture and a spread of photos: what a chat app can take.
    nonisolated static func filesForAI(of scan: Scan) -> [URL] {
        var files = [scan.folder.appendingPathComponent("ROOM.md"), scan.planURL]
        if let data = try? Data(contentsOf: scan.folder.appendingPathComponent("share.json")),
           let photos = try? JSONDecoder().decode([String].self, from: data) {
            files += photos.map { scan.folder.appendingPathComponent($0) }
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    /// The whole folder as one .zip, for sending to the Mac.
    nonisolated static func zip(of scan: Scan) -> URL? {
        var result: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: scan.folder, options: [.forUploading], error: &error) { zipped in
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(scan.id + ".zip")
            try? FileManager.default.removeItem(at: target)
            if (try? FileManager.default.copyItem(at: zipped, to: target)) != nil { result = target }
        }
        return result
    }

    // MARK: Designs (lists of changes on top of the scan)

    nonisolated static func designs(of scan: Scan) -> [String] {
        let folder = scan.folder.appendingPathComponent("designs")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// Applies a model's answer, or the text of a saved design, to the scan. `earlier`: the changes of
    /// the design that the answer is about, when it is not about the room as scanned. They come first.
    nonisolated static func apply(reply: String, to scan: Scan, over earlier: Data? = nil) -> Result<DesignResult, Core.Failure> {
        guard let room = try? String(contentsOf: scan.folder.appendingPathComponent("room.json"), encoding: .utf8) else { return .failure(.badResult) }
        do {
            let r = try Core.shared.applyReply(roomJSON: room, reply: reply, tapeJSON: tapeJSON(in: scan.folder), earlier: earlier.map { String(decoding: $0, as: UTF8.self) })
            guard r["ok"] as? Bool == true else { return .failure(.script(r["message"] as? String ?? "The changes could not be read.")) }
            guard let drawing = r.decode("drawing", as: Drawing.self), let edits = r.json("edits", pretty: true), let changed = r.json("room") else { return .failure(.badResult) }
            return .success(DesignResult(
                name: r["name"] as? String ?? "Design", notes: r["notes"] as? String,
                log: r.decode("log", as: [EditLogLine].self) ?? [], warnings: r.decode("warnings", as: [EditWarning].self) ?? [],
                scene: PlanScene(drawing), roomJSON: String(decoding: changed, as: UTF8.self), brief: r["brief"] as? String ?? "", editsJSON: edits, planJSON: r.json("plan")))
        } catch let failure as Core.Failure { return .failure(failure) } catch { return .failure(.badResult) }
    }

    /// Keeps a design beside the scan and hands back the name it can be found under: without the
    /// signs a file's name cannot have, and with a number behind it when there is one of that name
    /// already, unless that is the one it takes the place of. Nil when it could not be written.
    @discardableResult
    nonisolated static func save(_ design: DesignResult, for scan: Scan, inPlaceOf old: String? = nil) -> String? {
        let folder = scan.folder.appendingPathComponent("designs")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = design.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines)).joined(separator: " ")
            .split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let safe = clean.isEmpty ? "Design" : String(clean.prefix(60)), taken = Set(designs(of: scan).map { $0.lowercased() })
        let isFree = { (name: String) in name.lowercased() == old?.lowercased() || !taken.contains(name.lowercased()) }
        let name = isFree(safe) ? safe : (2...).lazy.map { "\(safe) \($0)" }.first(where: isFree) ?? safe
        guard let edits = try? JSONSerialization.jsonObject(with: design.editsJSON) else { return nil }
        var file: [String: Any] = ["roomprintEdits": "0.1", "name": name, "edits": edits, "savedAt": ISO8601DateFormatter().string(from: Date())]
        if let notes = design.notes { file["notes"] = notes }
        guard let data = try? JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted]),
              (try? data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)) != nil else { return nil }
        return name
    }
    nonisolated static func design(named name: String, of scan: Scan) -> DesignResult? {
        guard let text = try? String(contentsOf: scan.folder.appendingPathComponent("designs/\(name).json"), encoding: .utf8) else { return nil }
        return try? apply(reply: text, to: scan).get()
    }
    nonisolated static func deleteDesign(named name: String, of scan: Scan) {
        try? FileManager.default.removeItem(at: scan.folder.appendingPathComponent("designs/\(name).json"))
    }

    // MARK: An arrangement that is not finished

    /// Written down with every step, so it can be gone on with when the phone has closed the app meanwhile.
    struct Draft: Codable, Equatable {
        /// The design it began with; nil for the room as scanned.
        var design: String?
        var changes: Int
        /// The list of changes, as a design keeps it.
        var edits: String
    }
    /// One after the other, so an older step never lands on top of a newer one.
    nonisolated private static let desk = DispatchQueue(label: "app.roomprint.draft", qos: .userInitiated)
    nonisolated private static func draftURL(_ scan: Scan) -> URL { scan.folder.appendingPathComponent("arranging.json") }
    nonisolated static func draft(of scan: Scan) -> Draft? {
        desk.sync { (try? Data(contentsOf: draftURL(scan))).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) } }
    }
    /// Nil: it is finished, or thrown away.
    nonisolated static func keep(_ draft: Draft?, of scan: Scan) {
        desk.async {
            if let draft { try? JSONEncoder().encode(draft).write(to: draftURL(scan), options: .atomic) } else { try? FileManager.default.removeItem(at: draftURL(scan)) }
        }
    }
}

extension RoomModel {
    /// A scan in 3D, or a version of it that has been changed (`json`), with its real floor and walls
    /// once they are there. Takes a moment, so it is not for the main thread. `files`: for a model that
    /// is written into a file. `plain`: in plain colours, as before the photos have been worked out.
    static func of(_ scan: Scan, _ json: String? = nil, files: Bool = false, plain: Bool = false) throws -> RoomModel {
        let surfaces = plain ? nil : files ? RoomSurfaces(scan.folder, files: true) : RoomSurfaces.of(scan.folder)
        let text = try json ?? String(contentsOf: scan.folder.appendingPathComponent("room.json"), encoding: .utf8)
        return RoomModel(try Core.shared.shape(roomJSON: text, seen: surfaces?.seen), surfaces: surfaces)
    }
}
