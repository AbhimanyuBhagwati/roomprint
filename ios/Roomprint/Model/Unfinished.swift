import UIKit

/// Each scan is another home, and one day one of them will bring the app down while it is being worked
/// out. That must not happen again at every start. So while such a step is at work a note lies beside the
/// scan. When it was the step itself that brought the app down, it is left out from then on, until there is a
/// newer app, which may have the cure: the scan keeps what the other steps have found. When the app went down somewhere else in
/// that moment, the scan need not be to blame: the step has one more try. An app that was only closed, or
/// replaced by a newer one, simply does it again. Should it be cut off three times running while the app is
/// in front and nobody knows why (the phone may have taken its memory away), it is left out too.
enum Unfinished {
    enum Step: String { case sizes, photos, pictures }
    /// What is said of a scan whose step was left out.
    static let words = "The app was closed in the middle of it, so this step is left out."
    private static let patience = 3
    /// Which build of the app this is: when it was made.
    static let app: String = {
        if Launch.arguments.contains("-newer") { return "newer" }
        let made = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return made.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
    }()

    private struct Note: Codable, Equatable {
        var with: String, front: Bool, run: String
        /// How often before this it was cut off while the app was in front.
        var before: Int
        var cut: Int { before + (front || Crash.ended(run) ? 1 : 0) }
    }
    private struct Place: Hashable { let folder: URL; let step: Step }
    private static let gate = NSLock()
    nonisolated(unsafe) private static var open: [Place: Note] = [:]
    nonisolated(unsafe) private static var front = true

    private static func file(_ folder: URL) -> URL { folder.appendingPathComponent("unfinished.json") }
    private static func read(_ folder: URL) -> [String: Note] { (try? Data(contentsOf: file(folder))).flatMap { try? JSONDecoder().decode([String: Note].self, from: $0) } ?? [:] }
    private static func write(_ note: Note?, _ place: Place) {
        var all = read(place.folder)
        all[place.step.rawValue] = note
        if all.isEmpty { try? FileManager.default.removeItem(at: file(place.folder)) } else { try? JSONEncoder().encode(all).write(to: file(place.folder), options: .atomic) }
    }

    /// Did this step, in this version, bring the app down on this scan?
    static func broke(_ step: Step, _ folder: URL, with version: String) -> Bool {
        let version = version + " " + app
        return gate.withLock {
            guard open[Place(folder: folder, step: step)] == nil, let note = read(folder)[step.rawValue], note.with == version else { return false }
            return Crash.ended(note.run, atWork: true) || note.cut >= (Crash.ended(note.run) ? 2 : patience)
        }
    }
    /// Whatever happened before, the steps are to have another try.
    static func forget(_ folder: URL) { gate.withLock { if !open.keys.contains(where: { $0.folder == folder }) { try? FileManager.default.removeItem(at: file(folder)) } } }
    /// Does the step, with a note beside the scan for as long as it takes.
    static func run<T>(_ step: Step, _ folder: URL, with version: String, _ work: () throws -> T) rethrows -> T {
        _ = watch
        let place = Place(folder: folder, step: step), version = version + " " + app
        gate.withLock {
            let last = read(folder)[step.rawValue]
            let note = Note(with: version, front: front, run: Crash.run, before: last?.with == version ? last?.cut ?? 0 : 0)
            open[place] = note
            write(note, place)
        }
        Crash.atWork(true)
        defer { Crash.atWork(false); gate.withLock { open[place] = nil; write(nil, place) } }
        if Launch.value("-down") == step.rawValue { abort() }
        return try work()
    }
    /// Somebody who leaves the app and swipes it away ends the work too, and that says nothing about the scan.
    private static let watch: Void = {
        for (name, on) in [(UIApplication.willResignActiveNotification, false), (UIApplication.didBecomeActiveNotification, true)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                gate.withLock {
                    front = on
                    for (place, note) in open where note.front != on { var now = note; now.front = on; open[place] = now; write(now, place) }
                }
            }
        }
    }()
}

/// Tells a crash from an app that was closed, replaced by a newer one, or went with the phone's power. Only in a
/// crash does the app get a last word. It is an empty file with the name of this run, beside the notes about hangs,
/// and the name says too whether the crash was in the middle of a step that works a scan out, or anywhere else.
enum Crash {
    static let run = String(UUID().uuidString.prefix(8))
    private static func file(_ run: String, atWork: Bool) -> URL { StallWatch.folder.appendingPathComponent("crashed-" + run + (atWork ? "-at-work" : "")) }
    static func ended(_ run: String, atWork: Bool) -> Bool { FileManager.default.fileExists(atPath: file(run, atWork: atWork).path) }
    static func ended(_ run: String) -> Bool { ended(run, atWork: true) || ended(run, atWork: false) }

    /// The thread that asks begins such a step, or is through with it. (What a step hands to other threads counts as anywhere else.)
    static func atWork(_ on: Bool) {
        let me = pthread_self()
        gate.withLock {
            guard let workers, let i = (0..<places).first(where: { workers[$0] == (on ? nil : me) }) else { return }
            workers[i] = on ? me : nil
        }
    }
    private static let gate = NSLock()

    static func listen() {
        let fm = FileManager.default
        try? fm.createDirectory(at: StallWatch.folder, withIntermediateDirectories: true)
        // After two months a scan may have another try.
        for old in (try? fm.contentsOfDirectory(at: StallWatch.folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] where old.lastPathComponent.hasPrefix("crashed-") {
            if let made = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate, made.timeIntervalSinceNow < -60 * 86400 { try? fm.removeItem(at: old) }
        }
        lastWord = strdup(file(run, atWork: false).path)
        lastWordAtWork = strdup(file(run, atWork: true).path)
        workers = .allocate(capacity: places)
        workers?.initialize(repeating: nil, count: places)
        for kind in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            // Nothing but these few calls is allowed in such a moment. Then the crash takes its course, and iOS writes its report.
            signal(kind) { kind in
                var word = lastWord, i = 0
                let me = pthread_self()
                while let workers, i < places { if workers[i] == me { word = lastWordAtWork }; i += 1 }
                if let word { close(open(word, O_WRONLY | O_CREAT, 0o644)) }
                signal(kind, SIG_DFL)
            }
        }
    }
}
nonisolated(unsafe) private var lastWord: UnsafeMutablePointer<CChar>?
nonisolated(unsafe) private var lastWordAtWork: UnsafeMutablePointer<CChar>?
/// The threads that are in the middle of a step.
nonisolated(unsafe) private var workers: UnsafeMutablePointer<pthread_t?>?
private let places = 8
