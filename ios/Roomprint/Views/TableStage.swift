import ARKit
import AVFoundation
import SceneKit
import SwiftUI
import simd

/// The camera's picture with a small model of the room standing on whatever is flat in it.
struct TableView: UIViewRepresentable {
    let stage: TableStage
    var onPick: (String?) -> Void

    func makeCoordinator() -> TableStage { stage }
    func makeUIView(context: Context) -> ARSCNView { stage.view }
    func updateUIView(_ view: ARSCNView, context: Context) { stage.onPick = onPick }
    static func dismantleUIView(_ view: ARSCNView, coordinator: TableStage) { coordinator.stop() }
}

/// Runs the camera and keeps the model in its place.
///
/// Turning a camera session on or off can hold up whoever asks for it, for a second or more at
/// worst, so it is only ever asked for on a queue of its own. The screen never waits for the
/// camera: it is told when the first picture has come, or that none has.
///
/// Each time the camera is chosen gets a stage of its own, with its own picture and its own
/// session. So an old one that is still on its way out can never switch off the new one.
@Observable
final class TableStage: NSObject, ARSCNViewDelegate, UIGestureRecognizerDelegate {
    enum State: Equatable { case starting, looking, placed, denied, unsupported, failed(String) }
    private(set) var state = State.starting { didSet { view.accessibilityValue = state == .placed ? "It stands in front of you" : "Looking for a place" } }
    /// What is in the camera's way, when something is.
    private(set) var advice: String?
    /// It has only just been put there: a word about what fingers do with it is in place.
    private(set) var isNew = false

    @ObservationIgnored var onPick: (String?) -> Void = { _ in }
    @ObservationIgnored let view: ARSCNView = { Studio.begin(); return ARSCNView(frame: .zero) }()
    @ObservationIgnored private var room: RoomModel
    @ObservationIgnored private let changing = NSLock()          // the drawing thread reads which room it is
    @ObservationIgnored private let table = SCNNode()          // where the model stands: its place, its turn and its size
    @ObservationIgnored private var sun: SCNNode?
    @ObservationIgnored private var finder: Timer?
    @ObservationIgnored private var patience: Timer?
    @ObservationIgnored private var seen: [SIMD3<Float>] = []
    @ObservationIgnored private var selected: String?
    @ObservationIgnored private var grip: SIMD3<Float>?
    @ObservationIgnored private var drawnAt: TimeInterval = 0
    @ObservationIgnored private var size: Float = 0.5          // how long the model's longer side is, in metres on the table
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var tries = 0
    private static var awake = Set<ObjectIdentifier>()
    private static let camera = DispatchQueue(label: "app.roomprint.camera", qos: .userInitiated)

    // MARK: Starting and stopping

    init(_ room: RoomModel) {
        self.room = room
        super.init()
        view.delegate = self
        view.automaticallyUpdatesLighting = false
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.isAccessibilityElement = true
        view.accessibilityLabel = "The camera, with a small model of the room"
        view.accessibilityIdentifier = "table"

        let scene = SCNScene(), shape = room.shape
        scene.lightingEnvironment.contents = RoomLight.sky
        scene.lightingEnvironment.intensity = 0.7
        room.node.simdPosition = SIMD3(-shape.middle.x, RoomModel.slab, -shape.middle.z)          // on the underside of its floor, round its middle
        table.addChildNode(room.node)
        let under = RoomModel.shadow(under: shape)
        under.simdPosition = SIMD3(-shape.middle.x, 0, -shape.middle.z)
        table.addChildNode(under)
        table.isHidden = true
        scene.rootNode.addChildNode(table)
        view.scene = scene

        let move = UIPanGestureRecognizer(target: self, action: #selector(dragged)), pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(twisted)), tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        move.maximumNumberOfTouches = 1
        for gesture in [move, pinch, twist, tap] { gesture.delegate = self; view.addGestureRecognizer(gesture) }
        begin()
    }

    /// Asks for the camera, if it has not been asked for before, and turns it on.
    func begin() {
        tries += 1
        if Launch.fakeCamera { pretend(); return }
        guard ARWorldTrackingConfiguration.isSupported else { state = .unsupported; return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async { if allowed { self?.run() } else { self?.state = .denied } }
            }
        default: state = .denied
        }
    }

    private func run() {
        guard !stopped else { return }          // left again before the answer came
        state = .starting
        advice = nil
        seen = []
        table.isHidden = true
        let session = view.session, configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = .horizontal
        keepAwake(true)
        Self.camera.async { session.run(configuration, options: [.resetTracking, .removeExistingAnchors]) }
        patience?.invalidate()
        patience = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self, self.state == .starting else { return }
            self.finder?.invalidate()
            self.state = .failed("The camera did not start.")
        }
        finder?.invalidate()
        finder = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.look() }
    }

    /// People walk round the model without touching the phone, so the screen must not go dark meanwhile.
    private func keepAwake(_ on: Bool) {
        if on { Self.awake.insert(ObjectIdentifier(self)) } else { Self.awake.remove(ObjectIdentifier(self)) }
        UIApplication.shared.isIdleTimerDisabled = !Self.awake.isEmpty
    }

    /// The camera goes dark; the picture stays as it was last.
    func rest() {
        keepAwake(false)
        finder?.invalidate()
        patience?.invalidate()
        let session = view.session
        Self.camera.async { session.pause() }
    }

    /// Lets go of the camera and of the model, for good.
    func stop() {
        guard !stopped else { return }
        stopped = true
        let before = StallWatch.memory
        rest()
        StallWatch.remark(after: 4) { "camera closed: \(before) MB before, \(StallWatch.memory) MB after" }
        view.delegate = nil
        view.isPlaying = false
        table.removeFromParentNode()
        view.scene = SCNScene()
    }

    // MARK: Finding a place for it

    /// Ten times a second until the model stands: has the first picture come, and is there something flat in the middle of it?
    private func look() {
        if state == .starting, view.session.currentFrame != nil { patience?.invalidate(); state = .looking }
        guard state == .looking, view.bounds.width > 0, case .normal? = view.session.currentFrame?.camera.trackingState else { return }
        let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let query = view.raycastQuery(from: middle, allowing: .estimatedPlane, alignment: .horizontal), let hit = view.session.raycast(query).first else { seen = []; return }
        let p = SIMD3(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
        // Three looks in a row have to agree on the height, so it does not land on a guess.
        if let last = seen.last, abs(last.y - p.y) > 0.03 { seen = [] }
        seen.append(p)
        if seen.count >= 3 { place(at: p) }
    }

    private func place(at p: SIMD3<Float>) {
        guard !stopped, let eye = view.pointOfView?.simdWorldPosition else { return }
        finder?.invalidate()
        // Its front toward the person, turned a little so its depth shows, and small enough to be seen whole:
        // a phone held upright sees about 0.6 m across at a metre away.
        let turn: Float = 0.42, across = room.shape.width * cos(turn) + room.shape.depth * sin(turn), longest = max(room.shape.width, room.shape.depth)
        size = min(0.9, max(0.22, simd_distance(eye, p) * 0.46)) * longest / across
        table.simdPosition = p
        table.simdOrientation = simd_quatf(angle: atan2(eye.x - p.x, eye.z - p.z) + turn, axis: [0, 1, 0])
        let full = size / longest
        table.simdScale = SIMD3(repeating: full)
        table.opacity = 1
        table.isHidden = false
        light()
        // It stands there from the first moment; that it fades in and settles is only how it looks.
        let fade = CABasicAnimation(keyPath: "opacity"), settle = CABasicAnimation(keyPath: "scale")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.3
        settle.fromValue = SCNVector3(full * 0.86, full * 0.86, full * 0.86)
        settle.toValue = SCNVector3(full, full, full)
        settle.duration = 0.45
        for animation in [fade, settle] { animation.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        table.addAnimation(fade, forKey: "fade")
        table.addAnimation(settle, forKey: "settle")
        Haptics.tap()
        advice = nil
        state = .placed
        isNew = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in self?.isNew = false }
    }

    /// The sun stands as far off as the model is large, so its shadow stays fine at any size.
    private func light() {
        sun?.removeFromParentNode()
        let sun = RoomLight.sun(reach: size * 1.5, middle: table.simdPosition)
        view.scene.rootNode.addChildNode(sun)
        self.sun = sun
    }

    /// Another version of the room, standing where this one stands.
    func swap(_ next: RoomModel) {
        guard !stopped, next !== room else { return }
        let old = room
        next.node.simdPosition = SIMD3(-next.shape.middle.x, RoomModel.slab, -next.shape.middle.z)
        next.mark(selected)
        if let eye = view.pointOfView { next.see(from: old.node.simdConvertPosition(eye.simdWorldPosition, from: nil), after: 100) }
        changing.withLock { room = next }
        table.addChildNode(next.node)
        old.node.removeFromParentNode()
        if !table.isHidden, !UIAccessibility.isReduceMotionEnabled { next.take(over: old) }
    }

    func show(selected id: String?) {
        guard id != selected else { return }
        selected = id
        room.mark(id)
    }

    // MARK: What the camera says

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let words: String?
        switch camera.trackingState {
        case .limited(.excessiveMotion): words = "Move the phone more slowly."
        case .limited(.insufficientFeatures): words = "It is too dark or too plain here. Point the phone at something with more detail."
        case .limited(.relocalizing): words = "Point the phone at where the model stood."
        default: words = nil
        }
        DispatchQueue.main.async { if self.advice != words { self.advice = words } }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            guard !self.stopped else { return }
            self.patience?.invalidate()
            self.finder?.invalidate()
            self.state = (error as? ARError)?.code == .cameraUnauthorized ? .denied : .failed(error.localizedDescription)
        }
    }

    /// Another app had the camera, or this one was away. Where things stood is lost, so it looks for a place again.
    func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { if !self.stopped { self.run() } }
    }

    /// On the drawing thread, before each picture: walls between the eye and the model's inside fade.
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard !table.isHidden, let eye = renderer.pointOfView else { return }
        let seconds = drawnAt == 0 ? 1 / 60 : Float(min(0.1, time - drawnAt))
        drawnAt = time
        let room = changing.withLock { self.room }
        room.see(from: room.node.simdConvertPosition(eye.simdWorldPosition, from: nil), after: seconds)
    }

    // MARK: Fingers

    private func ray(_ point: CGPoint) -> (from: SIMD3<Float>, toward: SIMD3<Float>)? {
        let a = simd_float3(view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))), b = simd_float3(view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1)))
        return simd_distance(a, b) > 0 ? (a, simd_normalize(b - a)) : nil
    }
    /// The spot on the model's own table top that a finger points at.
    private func spot(_ point: CGPoint) -> SIMD3<Float>? {
        guard let ray = ray(point), ray.toward.y < -0.02 else { return nil }
        let t = (table.simdPosition.y - ray.from.y) / ray.toward.y
        return t > 0 && t < 8 ? ray.from + ray.toward * t : nil
    }
    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard state == .placed, let p = spot(g.location(in: view)) else { return }
        switch g.state {
        case .began: grip = table.simdPosition - p
        case .changed: if let grip { table.simdPosition = p + grip; follow() }
        default: grip = nil
        }
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard state == .placed, g.scale > 0 else { return }
        size = min(6, max(0.12, size * Float(g.scale)))
        g.scale = 1
        table.simdScale = SIMD3(repeating: size / max(room.shape.width, room.shape.depth))
        light()
    }
    @objc private func twisted(_ g: UIRotationGestureRecognizer) {
        guard state == .placed else { return }
        table.simdOrientation = simd_quatf(angle: -Float(g.rotation), axis: [0, 1, 0]) * table.simdOrientation
        g.rotation = 0
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard state == .placed, let ray = ray(g.location(in: view)) else { return }
        // The model's own metres: the ray is brought into them.
        let from = room.node.simdConvertPosition(ray.from, from: nil), to = room.node.simdConvertPosition(ray.from + ray.toward, from: nil)
        let hits = view.hitTest(g.location(in: view), options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .rootNode: room.node])
        let id = room.pick(from: from, toward: simd_normalize(to - from), hits: hits)
        onPick(id)
    }
    private func follow() {
        guard let sun else { return }
        sun.simdPosition = table.simdPosition + SIMD3(-0.55, 1.15, 0.8) * size * 1.5
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Without a camera

    /// `-fakecamera`: the same screens with a plain grey picture in the camera's place, for the simulator.
    /// With `denied` or `failed` after it the camera does not come, or only when it is tried again; with
    /// `looking` it never finds a place.
    private func pretend() {
        let story = Launch.value("-fakecamera")
        if story == "denied" { state = .denied; return }
        if story == "failed", tries == 1 { state = .failed("The camera did not start."); return }
        state = .starting
        keepAwake(true)
        view.rendersContinuously = true
        view.scene.background.contents = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 64)).image { context in
            let gradient = CGGradient(colorsSpace: nil, colors: [UIColor(white: 0.55, alpha: 1).cgColor, UIColor(white: 0.42, alpha: 1).cgColor, UIColor(white: 0.72, alpha: 1).cgColor] as CFArray, locations: [0, 0.4, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 64), options: [])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in if let self, !self.stopped { self.state = .looking } }
        if story == "looking" { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.stopped else { return }
            let eye = SCNNode()
            eye.camera = SCNCamera()
            eye.camera?.zNear = 0.01
            eye.camera?.fieldOfView = 67          // as wide as the phone's own camera sees, held upright
            eye.simdPosition = SIMD3(0, 0.62, 0.62)
            eye.simdLook(at: .zero)
            self.view.scene.rootNode.addChildNode(eye)
            self.view.pointOfView = eye
            self.place(at: .zero)
        }
    }
}
