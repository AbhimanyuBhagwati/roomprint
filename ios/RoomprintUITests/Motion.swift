import XCTest

/// Goes through the app's movements one after another, for a film of them (tools/ui-test.sh film FILE).
final class Motion: Flow {
    func testCardToRoomAndBack() {
        app.launchArguments = ["-startin", "m"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        pause(1.5)
        card.tap(); pause(2)
        element("mode-plan").tap(); pause(1.6)
        element("mode-model").tap(); pause(1.6)
        element("back").tap(); pause(1.5)
    }
    /// Every way between the plan, the room in 3D and the camera, and out of each to the list.
    func testBetweenTheViews() {
        app.launchArguments = ["-startin", "m", "-fakecamera"]
        app.launch()
        let card = app.buttons["scan-sample-living-room"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        pause(1.2)
        card.tap(); pause(1.6)
        element("mode-model").tap(); pause(1.4)
        element("mode-table").tap(); pause(3.6)
        element("mode-model").tap(); pause(1.6)
        element("mode-table").tap(); pause(3.4)
        element("mode-plan").tap(); pause(1.4)
        element("mode-table").tap(); pause(3.2)
        element("back").tap(); pause(1.4)
    }
    /// Photos out of the grid and back, by the cross and by a pull, and out of a thing's sizes.
    func testPhotos() {
        app.launchArguments = ["-startin", "m", "-freshsample", "-fullplan"]
        app.launch()
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        element("photos").tap(); pause(1.6)
        element("photo-2").tap(); pause(1.4)
        app.swipeLeft(); pause(0.8)
        element("close-photo").tap(); pause(1.3)
        element("photo-1").tap(); pause(1.4)
        drag(CGPoint(x: 200, y: 380), CGPoint(x: 210, y: 640)); pause(1.5)
        element("close-sheet").tap(); pause(1.2)
        part("sofa-1").tap(); pause(1.2)
        app.swipeUp(); pause(1.2)
        app.buttons.matching(NSPredicate(format: "identifier == '' AND label == ''")).firstMatch.exists ? pause(0) : pause(0)
        tap(at: CGPoint(x: 62, y: 700)); pause(1.4)
        if element("close-photo").exists { element("close-photo").tap() }
        pause(1.4)
    }
    /// Opened and left again and again, each time after another wait.
    func testOpeningAndLeaving() {
        app.launchArguments = ["-startin", "m"]
        app.launch()
        let card = app.buttons["scan-sample-living-room"], back = element("back"), origin = app.coordinate(withNormalizedOffset: .zero)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        pause(1)
        let there = origin.withOffset(CGVector(dx: card.frame.midX, dy: card.frame.midY)), way = origin.withOffset(CGVector(dx: 38, dy: 88))
        for n in 0..<24 {
            there.tap()
            pause(0.02 * Double(n % 12))
            way.tap()
            pause(0.1)
            var tries = 0
            while back.exists, tries < 25 { pause(0.1); tries += 1 }
            print("ROUND", n, back.exists ? "STILL OPEN" : "left", tries)
            if back.exists { back.tap(); wait("a second tap leaves") { !back.exists } }
        }
    }
    /// Back and forth faster than anything can follow.
    func testInAHurry() {
        app.launchArguments = ["-startin", "m", "-fakecamera"]
        app.launch()
        let card = app.buttons["scan-sample-living-room"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        pause(1)
        card.tap()
        wait("open") { self.element("mode-table").isHittable }
        for id in ["mode-table", "mode-model", "mode-table", "mode-plan", "mode-model", "mode-plan", "mode-table", "mode-table", "mode-model", "mode-plan", "mode-table", "mode-model"] { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: element(id).frame.midX, dy: element(id).frame.midY)).tap() }
        pause(2.5)
        element("mode-plan").tap(); pause(1.6)
        XCTAssertTrue(part("sofa-1").isHittable, "the plan is what is there in the end")
        element("back").tap(); pause(1.2)
    }
    func testArranging() {
        app.launchArguments = ["-freshsample", "-fullplan", "-startin", "m"]
        app.launch()
        let sofa = part("sofa-1")
        XCTAssertTrue(sofa.waitForExistence(timeout: 15))
        pause(1)
        element("arrange").tap(); pause(1)
        let from = middle(sofa.frame)
        drag(from, CGPoint(x: from.x + 60, y: from.y - 70), holding: 0.6); pause(1.2)
        element("arrange-turn").tap(); pause(1)
        element("arrange-undo").tap(); pause(0.8)
        element("arrange-undo").tap(); pause(0.8)
        element("arrange-redo").tap(); pause(0.8)
        element("arrange-add").tap(); pause(2.2)
        element("add-Armchair").tap(); pause(2)
        element("mode-model").tap(); pause(2)
        element("arrange-size").tap(); pause(1.2)
        element("size-done").tap(); pause(1)
        element("arrange-done").tap(); pause(2.5)
        element("mode-plan").tap(); pause(1.5)
    }

    /// Down a long list and up again, fast. (With tools that put many rooms there first; with a few it does no harm.)
    func testThroughTheList() {
        app.launchArguments = ["-startin", "m", "-stalls", "50"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-'")).firstMatch.waitForExistence(timeout: 10))
        pause(1.5)
        for _ in 0..<14 { app.swipeUp(velocity: .fast) }
        pause(0.5)
        for _ in 0..<14 { app.swipeDown(velocity: .fast) }
        pause(1)
    }

    /// Through everything a room has, over and over: afterwards nothing of it may be left in the memory. What there is, is read from outside while it waits at the end.
    /// `TEST_RUNNER_STEPS=photos,arrange` in front of xcodebuild does only these.
    func testAgainAndAgain() {
        app.launchArguments = ["-startin", "m", "-fakecamera"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-'")).firstMatch
        let steps = ProcessInfo.processInfo.environment["STEPS"].map { Set($0.split(separator: ",").map(String.init)) }
        func wanted(_ step: String) -> Bool { steps?.contains(step) ?? true }
        for n in 0..<8 {
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            pause(0.8)
            card.tap(); pause(1.4)
            for mode in ["mode-model", "mode-table", "mode-plan"] where wanted(mode) { element(mode).tap(); pause(1.3) }
            for sheet in ["sizes", "photos", "ask", "share"] where wanted(sheet) {
                element(sheet).tap()
                let close = element("close-sheet")
                XCTAssertTrue(close.waitForExistence(timeout: 5), sheet)
                pause(0.6)
                close.tap()
                wait("closed: " + sheet) { !close.exists }
            }
            if wanted("arrange") {
                element("arrange").tap(); pause(0.9)
                element("arrange-done").tap(); pause(0.9)
            }
            element("back").tap()
            print("ROUND", n)
        }
        pause(16)
    }
}
