import MetricKit
import QuartzCore
import SwiftUI
import UIKit

/// Notices when the screen stops answering, and writes down when, for how long, on which
/// screen, with how much memory in use, and what the app was doing meanwhile. iOS adds its own
/// reports of hangs and crashes.
///
/// The notes stay on this phone, in Documents/debug: stalls.txt, stalls-where.txt and hang-*.json
/// from iOS. They are there so that a hang someone felt can be found afterwards instead of
/// guessed at: tools/stalls.sh fetches them and puts names to the calls.
final class StallWatch: NSObject, MXMetricManagerSubscriber {
    static let shared = StallWatch()
    /// Shorter waits than this are not noted. (`-stalls 100` in a test run: milliseconds.)
    static let limit = (Launch.value("-stalls").flatMap(Double.init) ?? 300) / 1000
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug", isDirectory: true)

    private let gate = NSLock(), pen = NSLock()
    private var places = ["start"]       // the screens that are up, the front one last, as the notes call them
    private var round = 0                // goes up whenever the app leaves the front or comes back
    private var inFront = false
    private var started = false

    /// Told by each screen as it comes up and as it goes.
    static func came(_ name: String) { shared.gate.withLock { shared.places.append(name) } }
    static func went(_ name: String) { shared.gate.withLock { if let i = shared.places.lastIndex(of: name) { shared.places.remove(at: i) } } }

    func start() {
        guard !started else { return }
        started = true
        Calls.screen = pthread_mach_thread_np(pthread_self())          // it is started on the screen's own thread
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in self.gate.withLock { self.round += 1; self.inFront = true } }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in self.gate.withLock { self.round += 1; self.inFront = false } }
        MXMetricManager.shared.add(self)
        let thread = Thread { self.watch() }
        thread.name = "app.roomprint.stalls"
        thread.qualityOfService = .userInteractive
        thread.start()
        // `-freeze 1.2`: stands still for that long, to try all this out.
        if let long = Launch.value("-freeze").flatMap(Double.init) { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Thread.sleep(forTimeInterval: long) } }
    }

    /// Four times a second it asks the screen's thread for a sign of life.
    private func watch() {
        let answer = DispatchSemaphore(value: 0)
        while true {
            Thread.sleep(forTimeInterval: min(0.25, Self.limit))
            let (before, front, screen) = gate.withLock { (round, inFront, places.last ?? "") }
            guard front else { continue }
            let asked = CACurrentMediaTime()
            DispatchQueue.main.async { answer.signal() }
            if answer.wait(timeout: .now() + Self.limit) == .success { continue }
            // What it is doing is looked at several times: one hang may have more than one reason.
            var looks = [Calls.now()], told = false
            // A hang that never ends would leave no note at all, so it gets one while it lasts.
            while answer.wait(timeout: .now() + (told ? 60 : 0.3)) == .timedOut {
                if looks.count < 8 { looks.append(Calls.now()) }
                if !told, CACurrentMediaTime() - asked > 3 { told = true; note("still stuck after \(Int(CACurrentMediaTime() - asked)) s", screen, looks) }
            }
            // Time spent asleep in the background is not a hang.
            guard gate.withLock({ round }) == before else { continue }
            note(String(format: "stuck for %.2f s", CACurrentMediaTime() - asked), screen, looks)
        }
    }

    private func note(_ words: String, _ screen: String, _ looks: [[UInt]] = []) {
        pen.lock(); defer { pen.unlock() }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(words)  \(screen)  \(Self.memory) MB  \(Self.version)"
        Self.add(line, to: "stalls.txt", keeping: 200)
        if !looks.isEmpty { Self.add(([line] + looks.map { "  in: " + Calls.words($0) }).joined(separator: "\r"), to: "stalls-where.txt", keeping: 30) }
    }
    /// One more entry at the end of a file, which keeps only the newest.
    private static func add(_ entry: String, to name: String, keeping most: Int) {
        let file = folder.appendingPathComponent(name)
        let old = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").suffix(most - 1).map(String.init)
        try? (old + [entry]).joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// Writes a line of another kind, some seconds from now: what a screen gave back when it closed.
    static func remark(after seconds: Double, _ words: @escaping () -> String) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { shared.note(words(), shared.gate.withLock { shared.places.last ?? "" }) }
    }

    /// Reports from iOS itself, with the code that was running. They come some time after the event.
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        for payload in payloads where !(payload.hangDiagnostics ?? []).isEmpty || !(payload.crashDiagnostics ?? []).isEmpty {
            let name = "hang-" + ISO8601DateFormatter().string(from: payload.timeStampEnd).replacingOccurrences(of: ":", with: "") + ".json"
            try? payload.jsonRepresentation().write(to: Self.folder.appendingPathComponent(name), options: .atomic)
        }
    }

    /// When this copy of the app was built, so a note can be matched to the code it is about.
    static let version: String = {
        let made = (try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "app of " + (made.map { ISO8601DateFormatter().string(from: $0) } ?? "?")
    }()

    /// What the app holds in memory, the way iOS counts it when it decides which app to close.
    static var memory: Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let got = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return got == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }
}

/// The calls the screen's thread is in at one moment, the innermost first. Only one thread may ask.
private enum Calls {
    nonisolated(unsafe) static var screen = thread_t()
    private static let most = 60, found = UnsafeMutablePointer<UInt>.allocate(capacity: most)
    #if arch(arm64)
    private static let state = UnsafeMutablePointer<arm_thread_state64_t>.allocate(capacity: 1), size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / 4)
    private static let count = UnsafeMutablePointer<mach_msg_type_number_t>.allocate(capacity: 1), copied = UnsafeMutablePointer<vm_size_t>.allocate(capacity: 1)
    private static let pair = UnsafeMutablePointer<UInt>.allocate(capacity: 2)          // where the calls before go on, and where this one goes back to
    #endif

    /// Holds the thread for some millionths of a second to look at it.
    static func now() -> [UInt] {
        #if arch(arm64)
        guard screen != 0 else { return [] }
        // From here until it goes on nothing may ask for memory or for a lock: the thread that is held may have that very one.
        let thread = screen, found = found, state = state, count = count, pair = pair, copied = copied, most = most, me = mach_task_self_
        count.pointee = size
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        var n = 0
        if thread_get_state(thread, ARM_THREAD_STATE64, UnsafeMutableRawPointer(state).assumingMemoryBound(to: natural_t.self), count) == KERN_SUCCESS {
            found[0] = UInt(state.pointee.__pc)
            found[1] = UInt(state.pointee.__lr)
            n = 2
            var frame = UInt(state.pointee.__fp)
            while n < most, frame != 0, frame & 7 == 0, vm_read_overwrite(me, vm_address_t(frame), 16, vm_address_t(UInt(bitPattern: pair)), copied) == KERN_SUCCESS, pair[1] != 0 {
                found[n] = pair[1]
                n += 1
                if pair[0] <= frame { break }
                frame = pair[0]
            }
        }
        thread_resume(thread)
        return (0..<n).map { found[$0] & 0x7f_ffff_ffff }          // without the seal some addresses carry
        #else
        return []
        #endif
    }

    /// Each as the part of iOS or of the app it belongs to and how far into it, with the name of the call where the phone knows it.
    static func words(_ calls: [UInt]) -> String {
        var said: [String] = []
        for call in calls {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: call), &info) != 0, let path = info.dli_fname, let base = info.dli_fbase else { said.append("?+" + String(call, radix: 16)); continue }
            let part = (String(cString: path) as NSString).lastPathComponent, name = info.dli_sname.map { String(cString: $0) } ?? ""
            // From here down it is the same for every app at every moment.
            if part == "GraphicsServices" { break }
            said.append("\(part)+\(String(call - UInt(bitPattern: base), radix: 16))" + (name.isEmpty || name.contains("redacted") ? "" : " \(name.prefix(90))"))
        }
        return said.joined(separator: " < ")
    }
}

extension View {
    /// Says which screen this is, for the notes about hangs.
    func watched(_ name: String) -> some View { onAppear { StallWatch.came(name) }.onDisappear { StallWatch.went(name) } }
}
