import SwiftUI

/// A room that is open: what its files say, which version of it is looked at and how, what is
/// picked, and what is being moved about in it. The screen only draws what this says.
@MainActor @Observable
final class RoomSession {
    enum Mode: String, CaseIterable { case plan, model, table }
    /// What comes up from below.
    enum Sheet: String, Identifiable {
        case item, sizes, photos, ask, share, about
        var id: String { rawValue }
    }

    let id: String
    @ObservationIgnored let store: ScanStore
    private(set) var scan: Scan
    private(set) var room: RoomDoc?
    private(set) var summary: RoomSummary?
    private(set) var scene: PlanScene?
    private(set) var sizes: Measurements?

    // The version that is looked at: the room as scanned, or a design on top of it.
    private(set) var designs: [String] = []
    private(set) var design: String?
    private(set) var result: DesignResult?
    private var designSizes: Measurements?
    var shownScene: PlanScene? { result?.scene ?? scene }
    var shownSizes: Measurements? { result == nil ? sizes : designSizes }

    // How it is looked at. One picture is in front at a time; the two that belong together, the plan and the room in 3D, can turn into one another.
    private(set) var mode: Mode
    private(set) var stage: ModelStage?
    private(set) var table: TableStage?
    private(set) var problem: String?
    private(set) var planShown = 0.0
    /// The plan is on the screen, or still on its way out.
    private(set) var planThere = false
    private(set) var modelShown = 0.0
    /// The camera's picture is on the screen, or still on its way out.
    private(set) var cameraThere = false
    private(set) var cameraShown = 0.0
    /// The room's picture from its card, in the place of the live one until that is there.
    let picture: RoomPicture?
    var pictureShown: Double
    /// How much of the plan has been drawn: it draws itself when a room has just been scanned.
    private(set) var drawn: CGFloat = 1
    /// The room in 3D has been turned or moved by hand.
    private(set) var turned = false
    /// One stands in it, and does not look at it from above.
    private(set) var inside = false
    let standing = Standing()
    let camera = PlanCamera()
    var layers = PlanLayers(names: Launch.layers?.contains("names") ?? true, sizes: Launch.layers?.contains("sizes") ?? true, spots: Launch.layers?.contains("spots") ?? false, floor: Launch.layers?.contains("floor") ?? UserDefaults.standard.object(forKey: "floor") as? Bool ?? true) {
        didSet { if layers.floor != oldValue.floor { UserDefaults.standard.set(layers.floor, forKey: "floor"); if layers.floor { readFloor() } } }
    }
    /// The floor as the photos show it, for the plan. Read when it is wanted.
    private(set) var real: RealFloor?

    private(set) var selected: String?
    var sheet: Sheet? { didSet { if oldValue == .item, sheet != .item { unselect() } } }
    /// How much of the screen the sheet with a thing's sizes covers.
    var covered: CGFloat = 340
    private(set) var arranger: Arranger?
    /// Things on their way from one version's place to the other's.
    private(set) var gliding: PlanLive?
    var ruler: PlanRuler?
    var photo: URL?
    var notice: String?
    /// What has to be answered before it is done.
    enum Question { case name, deleteScan, deleteDesign, throwAway, keepHow, goOn }
    private(set) var question: Question?
    private(set) var saving = false
    /// What was being moved about when the phone closed the app, to be gone on with.
    var draft: ScanStore.Draft?
    private(set) var isGone = false

    @ObservationIgnored private var asked = 0          // goes up with every change of view, so an answer that comes too late is not used
    @ObservationIgnored private var chosen = 0         // the same for the versions: only the last one asked for is shown
    @ObservationIgnored private var version = 0        // and for what the room in 3D is made from
    @ObservationIgnored private var afterwards: (() -> Void)?
    /// Between the tap on Arrange and the room being ready for it. It takes a moment, in which nothing else may begin.
    @ObservationIgnored private var preparing = false
    @ObservationIgnored private var fresh: Bool
    @ObservationIgnored private var arrivedAlready = false
    @ObservationIgnored private var isLeaving = false
    @ObservationIgnored private var glider: Glider?

    init(_ scan: Scan, store: ScanStore, picture: RoomPicture?, fresh: Bool = false) {
        id = scan.id
        self.scan = scan
        self.store = store
        self.picture = picture
        self.fresh = fresh
        let kept = UserDefaults.standard.string(forKey: "view").flatMap(Mode.init(rawValue:)) ?? .model
        mode = Launch.fullPlan || Launch.select != nil && !Launch.room3D ? .plan : Launch.room3D ? .model : kept == .table ? .model : kept
        pictureShown = picture == nil ? 0 : 1
        store.front = scan.id
        if fresh { drawn = 0; mode = .model; pictureShown = 0 }
        if picture == nil || fresh { planShown = 1; planThere = true }
    }

    var title: String { design ?? scan.name }
    var hasPhotos: Bool { !(room?.photos.isEmpty ?? true) }
    var work: ScanStore.Work? { store.working[id] }

    // MARK: Reading it

    func load() async {
        // One that is no longer on the list has been deleted: what is seen of it stays as it is until the room has closed.
        guard let newer = store.scan(id) else { return }
        scan = newer
        let scan = scan
        let files = await Task.detached(priority: .userInitiated) {
            (ScanStore.room(of: scan), ScanStore.summary(of: scan), ScanStore.scene(of: scan), ScanStore.designs(of: scan))
        }.value
        guard !isGone else { return }
        let first = scene == nil
        room = files.0
        summary = files.1
        scene = files.2
        designs = files.3
        // It is still being worked out, or cannot be: the stage says which.
        if files.2 == nil {
            withAnimation(.easeOut(duration: 0.2)) { pictureShown = 0 }
            store.mend(scan)
            return
        }
        if first { problem = nil }
        if layers.floor { readFloor() }
        if first { await appear() } else if arranger == nil { remodel() }
        sizes = await Task.detached(priority: .userInitiated) { try? ScanStore.measurements(of: scan) }.value
        if let design, arranger == nil { await choose(design, quietly: true) }
        if first, arranger == nil, let kept = await Task.detached(priority: .userInitiated, operation: { ScanStore.draft(of: scan) }).value, !isGone, arranger == nil, !preparing { draft = kept; offerDraft() }
    }
    /// It has another name.
    func renamed() { if let newer = store.scan(id), newer.name != scan.name { scan.name = newer.name } }

    /// The real floor and walls have been put together meanwhile.
    func repaint() {
        guard let newer = store.scan(id), newer.pictured != scan.pictured else { return }
        scan = newer
        remodel()
        if layers.floor { readFloor(again: true) } else { real = nil }
    }
    /// The floor that is there stays until the new one has been read.
    private func readFloor(again: Bool = false) {
        guard again || real == nil, scan.pictured != nil else { return }
        let folder = scan.folder
        Task { if let read = await Task.detached(priority: .userInitiated, operation: { RealFloor.of(folder) }).value, !isGone { real = read } }
    }

    /// The plan is known: whichever view is wanted comes up.
    private func appear() async {
        if fresh {
            // A new room draws itself, line by line, and then stands up. The phone learns meanwhile how that will look.
            fresh = false
            Task { if let room = await model() { await Studio.learn(room) } }
            withAnimation(.easeInOut(duration: UIAccessibility.isReduceMotionEnabled ? 0.2 : 1.9)) { drawn = 1 }
            Haptics.done()
            try? await Task.sleep(for: .seconds(2.1))
            guard !isGone, mode == .model else { return }
            raise()
        } else if arrivedAlready || mode == .plan && !isLeaving { settle() }          // the plan takes the picture's place while the room still grows
    }
    /// The room has arrived on the screen: the live view takes over from its picture.
    func arrived() {
        guard !arrivedAlready, !isGone, !isLeaving else { return }
        arrivedAlready = true
        if scene != nil, !fresh { settle() }
        offerDraft()
    }
    private func settle() {
        switch mode {
        case .plan:
            plan(true, .easeOut(duration: 0.22))
            withAnimation(.easeOut(duration: 0.22)) { pictureShown = 0 }
        case .model: raise()
        case .table: break
        }
    }

    /// Brings the plan in, or lets it fade. It is there until the last of it is gone, with whatever is being moved on it.
    private func plan(_ on: Bool, _ animation: Animation) {
        guard on else {
            withAnimation(animation) { planShown = 0 } completion: { if self.planShown == 0 { self.planThere = false } }
            return
        }
        planThere = true
        let mine = asked
        Task { [weak self] in
            await Task.yield()
            guard let self, mine == asked, !isGone else { return }
            withAnimation(animation) { self.planShown = 1 }
        }
    }

    // MARK: Plan, 3D, AR

    func go(_ next: Mode) {
        guard next != mode, !isGone, !(preparing && next == .table) else { return }
        let was = mode
        close()
        ruler = nil
        mode = next
        asked += 1
        problem = nil
        if next != .table { UserDefaults.standard.set(next.rawValue, forKey: "view") }
        if was == .table { table?.rest() }
        switch next {
        case .plan: lower()
        case .model: raise()
        case .table: stand()
        }
    }

    /// The room in 3D: it stands up out of the plan when the plan is what is there now.
    private func raise() {
        asked += 1
        let mine = asked
        Easel.moves()
        // One that has not been drawn yet comes up by itself once it has.
        if let stage, !Easel.isBusy { if stage.onDrawn == nil { rise(stage) }; return }
        Task { [weak self] in
            Easel.comes(true)
            defer { Easel.comes(false) }
            await Easel.quiet()
            guard let self, mine == asked, !isGone else { return }
            if let stage { if stage.onDrawn == nil { rise(stage) }; return }
            let had = version
            guard let made = await model(), mine == asked, !isGone else { return }
            await Studio.learn(made)
            guard mine == asked, !isGone else { return }
            let stage = ModelStage(made)
            stage.onPick = { [weak self] in self?.pick($0) }
            stage.onMoved = { [weak self] moved in withAnimation(Theme.quick) { self?.turned = moved } }
            stage.onInside = { [weak self, weak stage] on in if let self, self.stage === stage { withAnimation(Theme.move) { self.inside = on } } }
            stage.onLook = { [weak self] at, turn in self?.standing.at = at; self?.standing.turn = turn }
            stage.onWalk = { [weak self] in self?.standing.walked = true }
            connect(stage)
            stage.show(selected: arranger?.selected ?? selected, closer: false)
            stage.onDrawn = { [weak self, weak stage] in if let self, let stage, self.stage === stage { self.rise(stage) } }
            await stage.ready()
            guard mine == asked, !isGone else { return }
            // It is put on the screen under whatever is there, and comes to the front once it has been drawn.
            stage.enter(from: planShown > 0 ? camera.frame : nil)
            self.stage = stage
            if version != had { remodel() }          // another version was chosen, or the real look was ready, a moment too late for this one
        }
    }
    private func rise(_ stage: ModelStage) {
        guard mode == .model, !isLeaving else { return }
        let still = UIAccessibility.isReduceMotionEnabled
        if planShown > 0 {
            // From exactly where the finger left the plan.
            stage.enter(from: camera.frame)
            modelShown = 1
            plan(false, .easeOut(duration: still ? 0.25 : 0.34))
        } else {
            stage.enter(from: nil)
            if pictureShown > 0 || cameraShown > 0 { modelShown = 1 }
            withAnimation(.easeOut(duration: 0.22)) { modelShown = 1; pictureShown = 0 }
        }
        uncover()
        if Launch.camera3D, !Launch.room3DShown { Launch.room3DShown = true; go(.table) }
        if Launch.inside, !Launch.insideDone { Launch.insideDone = true; stage.step(inside: true) }
    }
    /// Into the room in 3D, where a photo was taken: from the photo, over whatever it was opened from.
    func stand(like spot: PhotoPage.Spot) {
        photo = nil
        sheet = nil
        Task {
            try? await Task.sleep(for: .milliseconds(420))
            go(.model)
            // The room may still have to be built, or to stand up.
            for _ in 0..<120 where mode == .model && !isGone && (stage == nil || stage?.onDrawn != nil || modelShown < 1) { try? await Task.sleep(for: .milliseconds(50)) }
            guard mode == .model, !isGone, !isLeaving, modelShown == 1 else { return }
            standing.walked = true
            stage?.stand(like: spot)
        }
    }
    /// Into the room, or out of it again.
    func step(inside on: Bool) {
        guard mode == .model, let stage else { return }
        Haptics.tap()
        close()
        stage.step(inside: on)
    }
    /// The room lies down again and becomes the plan.
    private func lower() {
        pictureShown = 0
        guard let stage, modelShown > 0 else {
            // Under the camera's picture the plan is there at once, and that picture fades from it.
            if cameraShown > 0 { planThere = true; planShown = 1 } else { plan(true, .easeOut(duration: 0.25)) }
            uncover()
            return
        }
        uncover()
        let mine = asked, still = UIAccessibility.isReduceMotionEnabled
        plan(true, .easeInOut(duration: still ? 0.25 : 0.3).delay(still ? 0 : 0.62))
        stage.leave(to: camera.frame) { [weak self] in
            guard let self, mine == self.asked else { return }
            self.modelShown = 0
            stage.hide()
        }
    }
    /// The camera, with a small model of the room in front of it. What was there darkens, and is
    /// gone before the camera starts: the phone never draws the room twice.
    private func stand() {
        let mine = asked
        table = nil
        cameraThere = true
        store.hold(.camera, true)
        stage?.freeze()
        Task {
            await Task.yield()
            guard mine == asked, !isGone, !isLeaving else { return }
            let had = version
            async let made = model()
            await withCheckedContinuation { done in withAnimation(.easeInOut(duration: 0.26)) { cameraShown = 1 } completion: { done.resume() } }
            guard mine == asked, !isGone, !isLeaving else { return }
            stage?.stop()
            stage = nil
            turned = false
            inside = false
            modelShown = 0; pictureShown = 0; planShown = 0; planThere = false
            guard let made = await made, mine == asked, !isGone, !isLeaving else { return }
            await Easel.quiet()
            await Studio.learn(made)
            guard mine == asked, !isGone, !isLeaving else { return }
            table = TableStage(made)
            if version != had { remodel() }
        }
    }
    /// What the camera saw last fades from whatever has come up under it.
    private func uncover() {
        guard cameraThere else { return }
        let old = table
        withAnimation(.easeOut(duration: 0.3)) { cameraShown = 0 } completion: { [weak self] in
            guard let self, mode != .table, table === old else { return }
            putAway()
        }
    }
    /// The camera lets go at once.
    private func putAway() { table?.rest(); table = nil; cameraThere = false; cameraShown = 0; store.hold(.camera, false) }

    /// The room's shapes, made away from the screen.
    /// In plain colours, as before the photos have been worked out: the tour tries out how the real ones come in.
    @ObservationIgnored var plain = false { didSet { if plain != oldValue { remodel() } } }
    private func model() async -> RoomModel? {
        let scan = scan, json = arranger?.roomJSON ?? result?.roomJSON, plain = plain
        do { return try await Task.detached(priority: .userInitiated) { try RoomModel.of(scan, json, plain: plain) }.value } catch { problem = "The room could not be drawn in 3D."; return nil }
    }
    /// The room has changed: the one in 3D, or the small one on the table, is made again, and what moved goes over to its new place.
    /// Asked again meanwhile, only the last one counts, wherever one looks by then.
    private func remodel() {
        version += 1
        guard stage != nil || table != nil else { return }
        let mine = version
        Task { [weak self] in
            guard let self, let made = await model(), mine == version, !isGone else { return }
            // Pictures that have not been on the screen yet are made ready first, while the room is at rest.
            if let stage, made.surfaces !== stage.room.surfaces, await Easel.turn(first: false) {
                await Studio.learn(made)
                await stage.ready(for: made)
                Easel.over()
            } else if table != nil { await Studio.learn(made) }
            guard mine == version, !isGone else { return }
            stage?.swap(made, gently: mode == .model)
            if stage == nil { table?.swap(made) }
        }
    }
    func whole() {
        Haptics.tap()
        close()
        if mode == .plan { camera.whole() } else { stage?.whole() }
    }

    // MARK: Picking something

    func pick(_ which: String?) {
        if let arranger {
            if arranger.selected != which { Haptics.pick() }
            arranger.selected = which
            return
        }
        guard ruler == nil, !preparing, question == nil else { return }
        guard let which, which != selected else { if selected != nil { Haptics.pick() }; close(); return }
        Haptics.pick()
        selected = which
        if mode == .table { table?.show(selected: which) }
        guard shownSizes?.row(which) != nil else { sheet = nil; return }
        let up = sheet == .item
        if mode == .model { stage?.show(selected: which) }
        if up { reveal() }
        // Two taps on the plan zoom in: the sizes wait a moment for the second one.
        Task {
            if !up, mode == .plan { try? await Task.sleep(for: .milliseconds(200)) }
            guard selected == which, sheet != .item else { return }
            // Something is being asked meanwhile: that comes first.
            if question != nil { unselect() } else { sheet = .item; reveal() }
        }
    }
    /// One of the sheets that have a button.
    func open(_ which: Sheet) {
        guard question == nil, !isLeaving else { return }
        close()
        sheet = which
    }
    /// Should the phone lose a sheet all the same, the room gets its buttons back, and a line in the notes says so.
    func seeToTheSheet() async {
        guard let wanted = sheet else { return }
        try? await Task.sleep(for: .seconds(1.6))
        guard !Task.isCancelled, sheet == wanted, !UIApplication.shared.isCovered else { return }
        StallWatch.remark(after: 0) { "a sheet did not come up: \(wanted.rawValue)" }
        sheet = nil
    }
    /// The same for a question: while one is thought to be up, nothing can be picked.
    func seeToTheQuestion() async {
        guard let wanted = question else { return }
        try? await Task.sleep(for: .seconds(1.6))
        guard !Task.isCancelled, question == wanted, !UIApplication.shared.isCovered else { return }
        StallWatch.remark(after: 0) { "a question did not come up: \(wanted)" }
        question = nil
    }
    /// For everything that comes up over the room. The phone shows one thing at a time, and one that is asked for while another comes
    /// or goes is lost, and every one after it too: so a sheet that is up goes down first, and only then comes what is next.
    private func next(_ what: @escaping () -> Void) {
        guard sheet != nil || arranger?.sizing == true else { what(); return }
        afterwards = what
        sheet = nil
        arranger?.sizing = false
    }
    /// The sheet that was up is down.
    func sheetIsDown() {
        let what = afterwards
        afterwards = nil
        if let what { what() } else { offerDraft() }
    }
    func ask(_ which: Question) { next { [weak self] in self?.question = which } }
    /// For the view that puts the question.
    func asks(_ which: Question) -> Binding<Bool> { Binding(get: { self.question == which }, set: { if !$0, self.question == which { self.question = nil } }) }
    /// The phone closed the app in the middle of an arrangement: asks whether to go on with it, as soon as nothing else is up.
    func offerDraft() {
        guard draft != nil, question == nil, afterwards == nil, sheet == nil, photo == nil, arranger == nil, !preparing, arrivedAlready, !isGone, !isLeaving else { return }
        question = .goOn
    }
    /// Lets go of what is picked and of its sizes.
    func close() { if sheet == .item { sheet = nil } else { unselect() } }
    private func unselect() {
        guard selected != nil else { return }
        selected = nil
        stage?.show(selected: nil)
        table?.show(selected: nil)
        camera.unshow()
    }
    /// Moves the plan so that what is picked is seen above its sizes.
    func reveal() {
        guard mode == .plan, let selected, let box = shownScene?.parts.first(where: { $0.id == selected })?.box else { return }
        camera.show(box, covered: covered)
    }
    /// From a list: the thing itself, in the room.
    func find(_ which: String) {
        ruler = nil          // with it in the hand nothing can be picked
        next { [weak self] in
            guard let self else { return }
            if mode == .table { go(.plan) }
            pick(which)
        }
    }
    func openPhoto(_ which: String) {
        guard let file = room?.photos.first(where: { $0.id == which })?.file else { return }
        Haptics.tap()
        next { [weak self] in
            guard let self, question == nil else { return }
            close()
            photo = scan.folder.appendingPathComponent(file)
        }
    }
    func pages(showing id: String? = nil) -> [PhotoPage] { room?.pages(in: scan.folder, showing: id, turned: camera.turned) ?? [] }

    // MARK: Versions

    func choose(_ name: String?, quietly: Bool = false) async {
        guard arranger == nil, !preparing else { return }
        if !quietly { close() }
        chosen += 1
        let mine = chosen, scan = scan, before = shownScene?.things ?? []
        guard let name else {
            guard design != nil else { return }
            design = nil; result = nil; designSizes = nil
            glide(from: before)
            remodel()
            return
        }
        guard let next = await Task.detached(priority: .userInitiated, operation: { ScanStore.design(named: name, of: scan) }).value else {
            guard mine == chosen, !isGone, arranger == nil else { return }
            notice = "This design could not be read."
            design = nil; result = nil; designSizes = nil
            remodel()
            return
        }
        let json = next.roomJSON
        let worked = await Task.detached(priority: .userInitiated) { try? ScanStore.measurements(of: scan, roomJSON: json) }.value
        guard mine == chosen, !isGone, arranger == nil else { return }
        design = name
        designSizes = worked
        result = next
        if !quietly { glide(from: before) }
        remodel()
    }
    func refreshDesigns() { designs = ScanStore.designs(of: scan) }
    func deleteDesign() async {
        guard let design else { return }
        ScanStore.deleteDesign(named: design, of: scan)
        refreshDesigns()
        await choose(nil)
    }
    /// Things that are in both versions go over to their new places on the plan.
    private func glide(from before: [PlanScene.Shape]) {
        guard mode == .plan, let to = shownScene?.things, !UIAccessibility.isReduceMotionEnabled else { gliding = nil; return }
        glider = Glider(from: before, to: to) { [weak self] things in self?.gliding = things.map { PlanLive(things: $0) } }
    }

    /// A size was typed in from a tape: the list knows at once, the plan and the description a moment later.
    func tapeChanged() async {
        let scan = scan, json = result?.roomJSON, mine = chosen
        let now = await Task.detached(priority: .userInitiated) { (try? ScanStore.measurements(of: scan), json.flatMap { try? ScanStore.measurements(of: scan, roomJSON: $0) }) }.value
        sizes = now.0
        if json != nil, mine == chosen { designSizes = now.1 }
        notice = "Saved"
        await store.rewrite(scan)
    }

    // MARK: Moving things about

    /// `kept`: changes from before, to go on with.
    func arrange(goingOn kept: String? = nil) {
        guard arranger == nil, !preparing, !saving else { return }
        preparing = true
        chosen += 1          // a version that is still being read comes too late: what is seen is what is arranged
        close()
        ruler = nil
        if mode == .table { go(.plan) }
        let scan = scan, edits = result.map { String(decoding: $0.editsJSON, as: UTF8.self) }
        Task { [weak self] in
            let text = await Task.detached(priority: .userInitiated) { try? String(contentsOf: scan.folder.appendingPathComponent("room.json"), encoding: .utf8) }.value
            guard let self else { return }
            defer { preparing = false }
            guard !isGone else { return }
            guard let text, let made = try? Arranger(roomJSON: text, editsJSON: edits) else { notice = "This room could not be opened for arranging."; return }
            close()
            made.onPose = { [weak self] id, pose in self?.stage?.place(id, x: pose.x, z: pose.z, yaw: pose.yaw) }
            made.onShape = { [weak self] in self?.remodel() }
            made.onSelect = { [weak self] in self?.stage?.show(selected: $0, closer: false) }
            made.onStep = { [weak self] in self?.note() }
            glider = nil
            gliding = nil
            withAnimation(Theme.move) { self.arranger = made }
            if let stage { connect(stage) }
            if let kept { made.resume(kept) }
        }
    }
    /// Writes down how far one has got: should the phone close the app meanwhile, it can be gone on with.
    private func note() {
        guard let arranger else { return }
        ScanStore.keep(arranger.isChanged ? ScanStore.Draft(design: design, changes: arranger.changes, edits: arranger.editsJSON) : nil, of: scan)
    }
    func resume(_ draft: ScanStore.Draft) {
        self.draft = nil
        Task {
            if let name = draft.design, designs.contains(name), design != name { await choose(name, quietly: true) }
            arrange(goingOn: draft.edits)
        }
    }
    func dropDraft() { draft = nil; ScanStore.keep(nil, of: scan) }
    private func connect(_ stage: ModelStage) {
        guard let arranger else { stage.hands = nil; return }
        stage.hands = ModelStage.Hands(
            grab: { arranger.grab($0, at: $1) },
            move: { arranger.move($0, reach: 0.07) }, drop: { arranger.drop() }, twist: { arranger.twist() }, turn: { arranger.turn($0) })
    }
    /// Puts everything back as it was before.
    func stopArranging() {
        guard let arranger else { return }
        let things = arranger.live.things
        end()
        glide(from: things)
        remodel()
    }
    private func end() {
        ScanStore.keep(nil, of: scan)
        arranger?.stop()
        withAnimation(Theme.move) { arranger = nil }
        stage?.hands = nil
        stage?.show(selected: nil, closer: false)
    }
    /// Keeps the arrangement as a design: under the name of the one it began with, or a new one. The scan itself is never changed.
    func keep(asNew: Bool) async {
        guard let arranger, !saving else { return }
        guard arranger.isChanged else { stopArranging(); return }
        saving = true
        let scan = scan, name = asNew || design == nil ? newName() : design ?? newName(), notes = asNew ? nil : result?.notes
        guard let edits = try? JSONSerialization.jsonObject(with: Data(arranger.editsJSON.utf8)) as? [Any], !edits.isEmpty else {
            // Everything is back where the scan has it.
            saving = false
            end()
            design = nil; result = nil; designSizes = nil
            remodel()
            return
        }
        var file: [String: Any] = ["name": name, "edits": edits]
        if let notes { file["notes"] = notes }
        let text = (try? JSONSerialization.data(withJSONObject: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let old = asNew ? nil : design
        let made = await Task.detached(priority: .userInitiated) { () -> (DesignResult, Measurements?)? in
            guard var result = try? ScanStore.apply(reply: text, to: scan).get(), let kept = ScanStore.save(result, for: scan, inPlaceOf: old) else { return nil }
            result.name = kept
            return (result, try? ScanStore.measurements(of: scan, roomJSON: result.roomJSON))
        }.value
        saving = false
        guard let made else { Haptics.problem(); notice = "The arrangement could not be saved."; return }
        design = made.0.name
        result = made.0
        designSizes = made.1
        refreshDesigns()
        end()
        remodel()
        Haptics.done()
        notice = "Saved as “\(made.0.name)”"
    }
    private func newName() -> String {
        let first = "My arrangement"
        return designs.contains(first) ? (2...).lazy.map { "\(first) \($0)" }.first { !self.designs.contains($0) } ?? first : first
    }

    // MARK: Leaving

    /// The room is about to go back to its card: whatever is live makes way for its picture.
    /// Not `surely` while a finger still pulls at it.
    func leaving(surely: Bool) {
        isLeaving = true
        close()
        sheet = nil
        ruler = nil
        if surely { table?.rest() }
        withAnimation(.easeOut(duration: 0.2)) {
            if picture != nil { pictureShown = 1; planShown = 0; modelShown = 0; cameraShown = 0 }
        }
    }
    /// It stays after all.
    func staying() {
        isLeaving = false
        // The room in 3D may not have been ready before; then its picture stays until it is.
        guard arrivedAlready, mode != .model || stage?.onDrawn == nil && stage != nil else {
            arrivedAlready = true
            if scene != nil, !fresh { settle() }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            switch mode {
            case .plan: planThere = true; planShown = 1
            case .model: modelShown = 1
            case .table: cameraShown = 1
            }
            pictureShown = 0
        }
        if mode == .table, table == nil { stand() }          // it was on its way when the finger came
    }
    func gone() {
        guard !isGone else { return }
        isGone = true
        if store.front == id { store.front = nil }
        asked += 1
        glider = nil
        arranger?.stop()
        arranger = nil
        stage?.stop()
        stage = nil
        putAway()
    }
}

/// Where somebody stands in the room, on its plan, and which way they look. By itself, because it changes with every frame.
@MainActor @Observable
final class Standing {
    var at = CGPoint.zero
    var turn: Float = 0
    /// They have been somewhere else in it than where they stood first.
    var walked = false
}

/// Brings the things on a plan from where they were to where they are now.
@MainActor
private final class Glider {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    init(from: [PlanScene.Shape], to: [PlanScene.Shape], show: @escaping ([PlanScene.Shape]?) -> Void) {
        let was = Dictionary(from.compactMap { shape in shape.id.map { ($0, shape) } }, uniquingKeysWith: { first, _ in first })
        let link = CADisplayLink(target: Ticker { [weak self] link in
            guard let self else { return }
            if self.start == 0 { self.start = link.timestamp }
            let t = min(1, (link.timestamp - self.start) / 0.6), k = 1 - pow(1 - t, 3)
            guard t < 1 else { self.link?.invalidate(); self.link = nil; show(nil); return }
            show(to.map { shape in
                guard let id = shape.id, let old = was[id], old.points.count == shape.points.count, !shape.look.isEmpty else { return shape }
                var next = shape
                let turn = (shape.yaw - old.yaw) - ((shape.yaw - old.yaw) / 360).rounded() * 360
                next.at = CGPoint(x: old.at.x + (shape.at.x - old.at.x) * k, y: old.at.y + (shape.at.y - old.at.y) * k)
                next.yaw = old.yaw + turn * k
                // Its corners go with it: from the new place back to the thing's own metres, and out again where it is now.
                let back = shape.placing.inverted().concatenating(next.placing)
                next.points = shape.points.map { $0.applying(back) }
                return next
            })
        }, selector: #selector(Ticker.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    deinit { link?.invalidate() }
}
