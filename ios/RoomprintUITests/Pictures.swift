import XCTest

/// Not checks: these walk through the app and save a picture of every screen, for a person to
/// look over. They only run when told where to put them:
///     tools/ui-test.sh pictures FOLDER [SCAN-ID THING-ID]
/// They are in groups so that some of them can be made without the rest.
class Pictures: Flow {
    private(set) var open: [String] = [], thing = "table-1"
    private var folder = URL(fileURLWithPath: "/"), count = 0
    var window: XCUIElement { app.windows.firstMatch }
    /// The number the first picture gets, so that all of them lie in the order of the app's screens.
    var first: Int { 1 }

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let place = env["ROOMPRINT_SHOTS"], !place.isEmpty else { throw XCTSkip("no folder for the pictures") }
        folder = URL(fileURLWithPath: place)
        let scan = env["ROOMPRINT_SCAN"] ?? "", named = env["ROOMPRINT_THING"] ?? ""
        open = scan.isEmpty ? ["-sample"] : ["-open", scan]
        if !named.isEmpty { thing = named }
        count = first - 1
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func picture(_ name: String, after seconds: TimeInterval = 0.8) {
        pause(seconds)
        count += 1
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(String(format: "%02d-", count) + name + ".png"))
    }
    func start(_ arguments: [String]) { app.terminate(); app.launchArguments = arguments; app.launch() }
    func swipe(by: CGFloat) {
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: by / 2))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -by)), withVelocity: 600, thenHoldForDuration: 0.2)
    }
    func close() { element("close-sheet").tap(); wait("the sheet goes down") { !self.element("close-sheet").exists } }
}

/// The list, the room on its plan and in 3D, and one thing's sizes.
final class RoomPictures: Pictures {
    func testPicturesOfTheRoom() {
        start(["-startin", "m"])
        XCTAssertTrue(app.buttons["sample"].waitForExistence(timeout: 15) || app.buttons["scan"].exists)
        picture("home", after: 2.5)

        start(["-startin", "m", "-fullplan"] + open)
        XCTAssertTrue(part(thing).waitForExistence(timeout: 20))
        picture("plan", after: 1.5)
        part(thing).tap()
        XCTAssertTrue(element("item-name").waitForExistence(timeout: 5))
        picture("thing")
        if app.buttons["tape"].exists {
            app.buttons["tape"].tap()
            let field = app.textFields["tape-width"]
            if field.waitForExistence(timeout: 5) {
                picture("tape")
                // A slip, a size far too small: the app asks before it keeps it.
                field.tap()
                field.typeText("19")
                app.buttons["Save"].tap()
                if element("tape-problem").waitForExistence(timeout: 3) { picture("tape-question") }
                app.buttons["Cancel"].tap()
            }
        }
        element("close-item").tap()
        part(thing).doubleTap()
        picture("plan-closer", after: 1.2)
        element("whole").tap()
        element("ruler").tap()
        let plan = element("plan").frame
        drag(CGPoint(x: plan.midX + 90, y: (plan.height - 176 + 122) / 2), CGPoint(x: plan.midX + 120, y: plan.midY - 90), holding: 0.2)
        picture("ruler")
        element("ruler").tap()
        element("more").tap()
        picture("menu", after: 1)
        tap(at: CGPoint(x: 40, y: plan.maxY - 240))
        element("mode-model").tap()
        XCTAssertTrue(element("model").waitForExistence(timeout: 5))
        picture("in-3d", after: 2)
        drag(CGPoint(x: window.frame.midX - 50, y: window.frame.midY), CGPoint(x: window.frame.midX + 90, y: window.frame.midY - 40))
        picture("in-3d-turned", after: 1.5)
        element("whole").tap()
        pause(1.5)
        // Whatever stands in the middle of the picture, or near it.
        for spot in [CGVector(dx: 0.37, dy: 0.5), CGVector(dx: 0.5, dy: 0.48), CGVector(dx: 0.6, dy: 0.45), CGVector(dx: 0.4, dy: 0.44)] where !element("item-name").exists {
            app.coordinate(withNormalizedOffset: spot).tap()
            pause(0.8)
        }
        picture("in-3d-thing", after: 1)
        if element("close-item").exists { element("close-item").tap(); wait("the sizes are away") { !self.element("item-name").exists } }
        element("inside").tap()
        picture("inside", after: 2.5)
    }
}

/// Everything that comes up from below.
final class SheetPictures: Pictures {
    override var first: Int { 21 }
    func testPicturesOfTheSheets() {
        start(["-startin", "m", "-fullplan"] + open)
        XCTAssertTrue(part(thing).waitForExistence(timeout: 20))
        element("sizes").tap()
        XCTAssertTrue(element("row-space-1").waitForExistence(timeout: 5))
        picture("sizes")
        swipe(by: 460); picture("sizes-further")
        if app.buttons["filter-backed"].exists { app.buttons["filter-backed"].tap(); picture("sizes-measured"); app.buttons["filter-all"].tap() }
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("table")
        picture("sizes-found")
        start(["-startin", "ft", "-fullplan"] + open)
        XCTAssertTrue(part(thing).waitForExistence(timeout: 20))
        picture("plan-in-feet", after: 1.5)
        if element("photos").exists {
            element("photos").tap(); picture("photos", after: 1.5)
            element("photo-2").tap(); picture("photo", after: 1.5)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).doubleTap(); picture("photo-closer")
            element("close-photo").tap()
            wait("the photo closes") { self.element("close-sheet").isHittable }
            close()
        }
        element("share").tap(); picture("share", after: 1); close()
        element("more").tap(); app.buttons["About this scan"].tap(); picture("about", after: 1); close()
        element("ask").tap(); picture("ask", after: 1); close()
        start(["-startin", "m", "-fullplan"] + open + ["-reply", #"Here you go. {"name":"Reading corner","edits":[{"op":"add","kind":"chair","label":"reading chair","size":[0.8,0.9,0.8],"at":[1.2,1.2],"yaw":30},{"op":"move","id":"no-such-thing","to":[1,1]}],"notes":"A chair by the window for reading."}"#])
        XCTAssertTrue(element("keep").waitForExistence(timeout: 20))
        picture("answer", after: 1.5)
        element("keep").tap()
        picture("design", after: 2)
        // Leave nothing behind: the design that was just made is deleted again.
        element("version").tap()
        if app.buttons["Delete this design"].waitForExistence(timeout: 3) {
            picture("versions")
            app.buttons["Delete this design"].tap()
            let sure = app.buttons["Delete design"]
            if sure.waitForExistence(timeout: 3) { sure.tap() }
        }
    }
}

/// Moving things about.
final class ArrangePictures: Pictures {
    override var first: Int { 41 }
    func testPicturesOfArranging() {
        start(["-startin", "m", "-fullplan"] + open)
        XCTAssertTrue(part(thing).waitForExistence(timeout: 20))
        element("arrange").tap()
        picture("arrange", after: 1.2)
        let from = middle(part(thing).frame)
        drag(from, CGPoint(x: from.x - 26, y: from.y + 18), holding: 0.2)
        picture("arrange-moved", after: 1)
        element("arrange-size").tap(); picture("arrange-size", after: 1); element("size-done").tap()
        element("arrange-add").tap(); picture("arrange-add", after: 2.5)
        swipe(by: 420); picture("arrange-add-further", after: 1.5)
        for name in ["add-Armchair", "add-Bookcase", "add-Plant"] where element(name).isHittable { element(name).tap(); break }
        picture("arrange-added", after: 1.8)
        element("mode-model").tap(); picture("arrange-in-3d", after: 2)
        element("arrange-copy").tap(); picture("arrange-in-3d-copy", after: 1.6)
        element("arrange-cancel").tap(); picture("arrange-cancel", after: 1)
        // Leave nothing behind: otherwise the next start asks whether to carry on, over every other picture.
        app.buttons["Throw away"].tap()
        wait("the changes are gone") { !self.element("arrange-cancel").exists }
    }
}

/// The scanner, and the camera when it does and does not do as it is asked.
final class CameraPictures: Pictures {
    override var first: Int { 61 }
    func testPicturesOfTheScanner() {
        for state in ["scanning", "slow", "tip", "door", "working", "early", "stuck", "failed", "full"] {
            start(["-scanui", state])
            picture("scanner-" + state, after: 1.9)
        }
        start(["-startin", "m", "-ar", "-fakecamera"] + open)
        XCTAssertTrue(element("table").waitForExistence(timeout: 15))
        picture("camera-placed", after: 3.5)
        // A design chosen here changes the small model too.
        start(["-startin", "m", "-fullplan"] + open + ["-reply", #"{"name":"Without sofa and table","edits":[{"op":"remove","id":"sofa-1"},{"op":"remove","id":"\#(thing)"}]}"#])
        XCTAssertTrue(element("keep").waitForExistence(timeout: 20))
        wait("it can be kept") { self.canBeTapped(self.element("keep")) }
        element("keep").tap()
        wait("kept") { (self.element("version").value as? String) == "Without sofa and table" }
        start(["-startin", "m", "-ar", "-fakecamera"] + open)
        XCTAssertTrue(element("table").waitForExistence(timeout: 15))
        pause(3.5)
        element("version").tap(); app.buttons["Without sofa and table"].tap()
        picture("camera-design", after: 1.6)
        element("version").tap(); app.buttons["Delete this design"].tap()
        let sure = app.buttons["Delete design"]
        if sure.waitForExistence(timeout: 3) { sure.tap() }
        picture("camera-without-design", after: 1.6)
        for story in ["looking", "failed", "denied"] {
            start(["-startin", "m", "-ar", "-fakecamera", story] + open)
            XCTAssertTrue(element("table").waitForExistence(timeout: 15))
            picture("camera-" + story, after: 1.9)
        }
    }
}
