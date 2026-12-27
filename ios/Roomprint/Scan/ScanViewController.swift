import ARKit
import RoomPlan
import SwiftUI
import UIKit

/// What the scan screen shows while a scan runs. Only ever changed on the main thread.
final class ScanProgress: ObservableObject {
    enum Phase: Equatable { case scanning, working, failed(String) }
    /// Whose advice the message is: nobody's in particular, the scanner's (something is wrong), or Roomprint's own.
    enum Voice { case plain, scanner, tip, door, window }
    @Published var phase: Phase = .scanning
    @Published private(set) var hint = ScanProgress.plainHint
    @Published private(set) var voice = Voice.plain
    // What it has got so far.
    @Published var walls = 0
    @Published var things = 0
    @Published var photos = 0
    @Published var ceilingViews = 0
    @Published var fraction: Double?       // how far the working-out has got, once it can be told
    @Published var step = "Putting the scan together"
    @Published var slow = false            // the scanner is taking longer than it ever should over its result
    @Published var early = false           // it stopped by itself, and what it had seen until then is being kept
    @Published var canTryAgain = false     // everything is there, only writing it down did not work: with more space it will
    weak var controller: ScanViewController?
    /// Too little to be sorry about when it is thrown away.
    var isBarelyBegun: Bool { photos < 5 && walls < 2 }

    func say(_ words: String, _ who: Voice) {
        if voice != who { voice = who }
        if hint != words { hint = words }
    }

    static let plainHint = "Move slowly around the room. Point at the walls, the floor and the furniture."
    static let ceilingTip = "Point the phone at the ceiling for a moment, to measure its height."
}

/// Runs Apple's room scanner full screen and records photos and depth beside it.
/// When the person taps Done it writes the scan folder and reports where it is.
final class ScanViewController: UIViewController, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    private let progress: ScanProgress
    private let folder: URL
    private let started = Date()
    private let onFinish: (URL?) -> Void
    private var captureView: RoomCaptureView?          // nil once it has been let go
    private var recorder: FrameRecorder!
    private var timer: Timer?
    private var patience: Timer?
    private var meshParts: [ARMeshAnchor] = []
    private var running = false
    private var cancelled = false
    private var closed = false
    private var trouble: String?               // why the scanner stopped by itself
    private var result: CapturedRoom?          // what it made of the room, until that is written down
    private var scannerHint = ScanProgress.plainHint
    private var scannerIsHappy = true
    private var learned = Date.distantPast, asked = Date.distantPast
    // Every few seconds what there is so far is written down (see `note`).
    private var latest: CapturedRoom?
    private var noted = Date()
    private let desk = DispatchQueue(label: "app.roomprint.underway", qos: .utility)

    init(progress: ScanProgress, onFinish: @escaping (URL?) -> Void) {
        self.progress = progress
        self.folder = ScanStore.newFolder()
        self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("ScanViewController is made in code") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let captureView = RoomCaptureView(frame: view.bounds)
        captureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // The picture's lower corners are round. Done here, not in SwiftUI, because a mask over live video costs frames.
        captureView.layer.cornerRadius = ScanLayout<EmptyView>.corner
        captureView.layer.cornerCurve = .continuous
        captureView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        captureView.clipsToBounds = true
        captureView.delegate = self
        captureView.captureSession.delegate = self
        view.addSubview(captureView)
        self.captureView = captureView
        recorder = FrameRecorder(folder: folder)
        progress.controller = self
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !running, let captureView else { return }
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        // Ten times a second, offer the newest camera frame to the recorder.
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let frame = self.captureView?.captureSession.arSession.currentFrame else { return }
            let recorder = self.recorder!, progress = self.progress
            recorder.consider(frame)
            // Only what has changed is told, or the panel would be drawn again ten times a second.
            if progress.photos != recorder.photoCount { progress.photos = recorder.photoCount }
            if progress.ceilingViews != recorder.ceilingPhotos { progress.ceilingViews = recorder.ceilingPhotos }
            self.showHint()
            if self.noted.timeIntervalSinceNow < -12 { self.note() }
        }
        if Launch.scanShot { debugShots() }
    }

    /// For checking the scanner's screen on a real phone without a hand on it (`-scanshot`):
    /// pictures of the whole screen go to Documents/debug, with a list of what Apple's own
    /// view has drawn and where, and then the scan is thrown away.
    private func debugShots() {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (n, delay) in [3.0, 7.0, 11.0].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let window = self.view.window, let captureView = self.captureView else { return }
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
                try? image.pngData()?.write(to: folder.appendingPathComponent("scan-\(n + 1).png"))
                var lines = ["window \(window.bounds) safe area \(window.safeAreaInsets) hint: \(self.progress.hint)"]
                func walk(_ layer: CALayer, _ depth: Int) {
                    guard depth < 12 else { return }
                    let frame = layer.convert(layer.bounds, to: window.layer)
                    var line = String(repeating: "  ", count: depth) + "\(type(of: layer)) \(frame.integral)"
                    if let owner = layer.delegate as? UIView { line += " view \(type(of: owner))" + (owner.isHidden ? " hidden" : "") + " alpha \(owner.alpha)" }
                    if let label = layer.delegate as? UILabel { line += " text: \(label.text ?? "")" }
                    if let text = layer as? CATextLayer { line += " text: \(text.string ?? "")" }
                    lines.append(line)
                    for child in layer.sublayers ?? [] { walk(child, depth + 1) }
                }
                walk(captureView.layer, 0)
                try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("scan-\(n + 1).txt"), atomically: true, encoding: .utf8)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.cancel() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        UIApplication.shared.isIdleTimerDisabled = false
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        letGo()
    }

    /// Apple's scanner holds on to the camera and to hundreds of megabytes for as long as its
    /// view is there, and what comes after it (the room in 3D, the camera for the table) needs both.
    func letGo() {
        timer?.invalidate()
        patience?.invalidate()
        meshParts = []
        guard let captureView else { return }
        self.captureView = nil
        let before = StallWatch.memory, session = captureView.captureSession.arSession
        captureView.delegate = nil
        captureView.captureSession.delegate = nil
        captureView.removeFromSuperview()
        DispatchQueue.global(qos: .userInitiated).async { session.pause() }
        StallWatch.remark(after: 4) { "scanner closed: \(before) MB before, \(StallWatch.memory) MB after" }
    }

    /// The person is finished walking round.
    func done() {
        guard running, progress.phase == .scanning, let captureView else { return }
        timer?.invalidate()
        progress.phase = .working
        // The triangle mesh lives in the session: its parts are taken before the session stops, and written down later.
        meshParts = captureView.captureSession.arSession.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        captureView.captureSession.stop()
        // Apple's part takes a few seconds. Should it never answer, there has to be a way out.
        patience = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in self?.progress.slow = true }
    }

    /// Throws the scan away and closes the scanner.
    func cancel() {
        guard !cancelled, !closed else { return }
        cancelled = true
        timer?.invalidate()
        patience?.invalidate()
        if running, progress.phase == .scanning { captureView?.captureSession.stop() }
        // Once the last pictures and notes are written, so none of them lands in a folder that is gone.
        let folder = self.folder, desk = desk
        recorder.finish { _ in desk.async { try? FileManager.default.removeItem(at: folder) } }
        close(nil)
    }
    /// Tells where the scan is, once.
    private func close(_ folder: URL?) {
        guard !closed else { return }
        closed = true
        onFinish(folder)
    }
    /// A flat battery, or the phone taking the memory away, must not cost a quarter of an hour's walk: the room as
    /// far as the scanner has made it out, and the photos until now, lie beside them as `underway.json`. The next start
    /// makes a scan of it (`ScanStore.rescue`), and once raw.json is written it goes.
    private func note() {
        guard progress.phase == .scanning, let latest, !progress.isBarelyBegun else { return }
        noted = Date()
        let photos = recorder.soFar, folder = folder, name = name, started = started
        desk.async {
            var raw = RawExport.dictionary(for: latest, name: name, id: folder.lastPathComponent, date: started)
            raw["photos"] = photos
            raw["stoppedEarly"] = "Roomprint was closed before the scan was finished."
            try? JSONSerialization.data(withJSONObject: RawExport.sound(raw)).write(to: folder.appendingPathComponent("underway.json"), options: .atomic)
        }
    }
    /// Apple's part does not come to an end. What the scanner had made out by then is taken as it is.
    func settle() {
        guard result == nil, !cancelled, !closed, let latest, !latest.walls.isEmpty else { return }
        trouble = trouble ?? "Apple's scanner did not finish its part."
        patience?.invalidate()
        progress.slow = false
        progress.early = true
        save(latest)
    }

    /// Writing it down did not work, for want of space most likely, and is tried once more.
    func tryAgain() {
        guard let result, !cancelled, !closed else { return }
        progress.canTryAgain = false
        progress.phase = .working
        save(result)
    }

    // MARK: RoomCaptureSessionDelegate

    /// What the scanner has made out so far. It says so many times a second: only a change is passed on.
    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let walls = room.walls.count, things = room.objects.count
        let doors = room.doors.map { DoorSight.Door(id: $0.identifier, isWindow: false, pose: $0.transform, size: SIMD2($0.dimensions.x, $0.dimensions.y)) }
            + room.windows.map { DoorSight.Door(id: $0.identifier, isWindow: true, pose: $0.transform, size: SIMD2($0.dimensions.x, $0.dimensions.y)) }
        let sides = room.walls.map { wall -> DoorSight.Wall in
            let mid = SIMD2(wall.transform.columns.3.x, wall.transform.columns.3.z), half = SIMD2(wall.transform.columns.0.x, wall.transform.columns.0.z) * wall.dimensions.x / 2
            return DoorSight.Wall(a: mid - half, b: mid + half)
        }
        DispatchQueue.main.async {
            guard self.progress.phase == .scanning else { return }
            self.latest = room
            if self.progress.walls != walls { self.progress.walls = walls }
            if self.progress.things != things { self.progress.things = things }
            // Once a second is often enough for this.
            if self.learned.timeIntervalSinceNow < -1 { self.learned = Date(); self.recorder.learn(doors, sides) }
        }
    }
    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let text: String
        switch instruction {
        case .moveCloseToWall: text = "Move closer to the wall."
        case .moveAwayFromWall: text = "Step back from the wall."
        case .slowDown: text = "Slow down. Quick turns make the sizes less exact."
        case .turnOnLight: text = "It is too dark. Turn on more light."
        case .lowTexture: text = "This surface is too plain to follow. Point at something with more detail."
        case .normal: text = ScanProgress.plainHint
        @unknown default: text = "Keep going."
        }
        DispatchQueue.main.async {
            self.scannerHint = text
            if case .normal = instruction { self.scannerIsHappy = true } else { self.scannerIsHappy = false }
            self.showHint()
        }
    }

    /// The scanner's own advice comes first. When it has none, Roomprint asks for a look at
    /// the ceiling now and then, because the ceiling's height is measured from those photos,
    /// and for a door or a window that is near and that nobody has looked at from the front yet.
    private func showHint() {
        if !scannerIsHappy { progress.say(scannerHint, .scanner) }
        else if recorder.wantsCeiling() { progress.say(ScanProgress.ceilingTip, .tip) }
        else if let tip = recorder.doorTip() {
            // Turning about changes which side it is on. The words stay long enough to be read.
            let voice = tip.isWindow ? ScanProgress.Voice.window : .door, talking = progress.voice == .door || progress.voice == .window
            guard progress.hint != tip.words, !talking || asked.timeIntervalSinceNow < -1.5 else { return }
            asked = Date()
            progress.say(tip.words, voice)
        }
        else { progress.say(ScanProgress.plainHint, .plain) }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        guard let error else { return }
        DispatchQueue.main.async { self.stopped(error.localizedDescription) }
    }
    /// The scanner has stopped by itself: the phone got too hot, the home is too large for one scan, something
    /// else took the camera. It still works out what it had seen until then, and that is kept.
    private func stopped(_ why: String) {
        guard !cancelled, result == nil else { return }
        trouble = why
        if progress.phase == .scanning {
            if progress.isBarelyBegun { fail(why); return }
            timer?.invalidate()
            meshParts = captureView?.captureSession.arSession.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
            progress.early = true
            progress.phase = .working
        }
        // Should nothing come of it, nobody is left waiting.
        patience?.invalidate()
        patience = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            guard let self, result == nil, !cancelled else { return }
            if latest?.walls.isEmpty ?? true { fail(why) } else { progress.slow = true }
        }
    }

    // MARK: RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool { !cancelled }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        DispatchQueue.main.async {
            guard !self.cancelled, self.result == nil else { return }
            self.patience?.invalidate()
            self.progress.slow = false
            if processedResult.walls.isEmpty && processedResult.objects.isEmpty {
                // Nothing in the end, but there had been something on the way there.
                if let latest = self.latest, latest.walls.count >= 2 { self.settle(); return }
                self.fail(self.trouble ?? error?.localizedDescription ?? "No walls or furniture were found. Scan again, slowly, with the walls and the floor in view.")
            } else {
                self.save(processedResult)
            }
        }
    }

    private func fail(_ message: String) {
        guard progress.phase != .failed(message) else { return }
        timer?.invalidate()
        patience?.invalidate()
        progress.phase = .failed(message)
    }

    /// Short enough to be read whole at the top of the screen; the person can rename it.
    private var name: String { "Room, " + started.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }

    private func save(_ room: CapturedRoom) {
        result = room
        progress.phase = .working
        var raw = RawExport.dictionary(for: room, name: name, id: folder.lastPathComponent, date: started)
        if let trouble { raw["stoppedEarly"] = trouble }
        let recorder = self.recorder!, folder = self.folder, meshParts = self.meshParts, desk = self.desk
        recorder.finish { photos in
            raw["photos"] = photos
            var sensors: [String: Any] = ["photos": photos.count, "depthMaps": photos.filter { $0["depth"] != nil }.count, "depthSeen": recorder.sawDepth]
            DispatchQueue.global(qos: .userInitiated).async {
                if !meshParts.isEmpty, let mesh = FrameRecorder.writeMesh(meshParts, to: folder.appendingPathComponent("mesh.ply")) {
                    sensors["mesh"] = ["file": "mesh.ply", "vertices": mesh.vertices, "faces": mesh.faces]
                }
                raw["sensors"] = sensors
                do { try JSONSerialization.data(withJSONObject: RawExport.sound(raw)).write(to: folder.appendingPathComponent("raw.json"), options: .atomic) } catch {
                    DispatchQueue.main.async {
                        self.progress.canTryAgain = true
                        self.fail("The scan is complete, but it could not be written down. " + error.localizedDescription)
                    }
                    return
                }
                // From here on the scan is safe. What does not work out now, the app tries again by itself.
                desk.async { try? FileManager.default.removeItem(at: folder.appendingPathComponent("underway.json")) }
                // Apple's own files are kept too: its 3D model, and its result for later re-reading.
                try? room.export(to: folder.appendingPathComponent("room.usdz"), exportOptions: .parametric)
                if let apple = try? JSONEncoder().encode(room) { try? apple.write(to: folder.appendingPathComponent("capturedroom.json")) }
                // The LiDAR check and the room's files, with the screen told how far it has got.
                let progress = self.progress
                try? ScanStore.build(folder: folder, progress: { fraction, step in
                    DispatchQueue.main.async { progress.fraction = fraction; progress.step = step }
                })
                DispatchQueue.main.async {
                    // Thrown away meanwhile, on purpose: nothing of it stays behind.
                    if self.cancelled { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) } } else { self.close(folder) }
                }
            }
        }
    }
}
