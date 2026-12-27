import XCTest

/// The list, and the plan of a room: opening, going back, picking, zooming, measuring.
final class PlanFlows: Flow {
    func testARoomOpensFromTheListAndGoesBackToIt() {
        app.launchArguments = ["-startin", "m"]
        app.launch()
        let card = element("scan-sample-living-room"), back = element("back")
        if !card.waitForExistence(timeout: 6) { element("sample").tap() } else {
            // Other rooms may lie above it on the list.
            for _ in 0..<4 where card.frame.midY > element("sample").frame.minY - 40 { app.swipeUp(velocity: .slow) }
            card.tap()
        }
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the room is open")
        wait("its name is at the top") { self.element("version").label.contains("Sample living room") }
        wait("the way back can be tapped") { self.canBeTapped(back) }
        back.tap()
        wait("the list is back, with the room on it") { !back.exists && card.isHittable }

        card.tap()
        wait("open again") { self.canBeTapped(back) }
        // A short pull from the left edge lets go of it again, a long one leaves.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 60, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(0.8)
        XCTAssertTrue(back.isHittable, "a short pull changes nothing")
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 260, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.05)
        wait("a long pull goes back to the list") { !back.exists && card.isHittable }

        // In a hurry: opened and left before it has arrived.
        for _ in 1...3 {
            card.tap()
            wait("the way back is there") { self.canBeTapped(back) }
            back.tap()
            wait("back on the list") { !back.exists && card.isHittable }
        }
        // The button is round, but a finger may land in its corners, and a little beside it.
        for (dx, dy) in [(1.0, 1.0), (43.0, 43.0), (46.0, 22.0)] {
            card.tap()
            wait("the way back is there") { self.canBeTapped(back) }
            tap(at: CGPoint(x: back.frame.minX + dx, y: back.frame.minY + dy))
            wait("a tap at \(dx), \(dy) of the button goes back too") { !back.exists && card.isHittable }
        }
    }

    /// The buttons answer in every moment, also in the one when the room in 3D takes over from its picture.
    func testTheWayBackAlwaysAnswers() {
        app.launchArguments = ["-startin", "m"]
        app.launch()
        let card = element("scan-sample-living-room"), back = element("back")
        if !card.waitForExistence(timeout: 6) { element("sample").tap(); wait("open") { self.canBeTapped(back) }; pause(2); back.tap() }
        wait("the list is there") { card.exists && !back.exists }
        for _ in 0..<4 where card.frame.midY > element("sample").frame.minY - 40 { app.swipeUp(velocity: .slow) }
        var deaf: [String] = []
        // From the moment the buttons can be seen until the room has come to rest.
        for round in 0..<14 {
            wait("the card can be tapped") { !back.exists && card.isHittable }
            card.tap()
            pause(0.3 + 0.1 * Double(round % 7))
            wait("the way back is there") { back.exists && back.isHittable }
            back.tap()
            let end = Date().addingTimeInterval(1.6)
            while back.exists, Date() < end { pause(0.1) }
            if back.exists { deaf.append(String(format: "%.1f s", 0.3 + 0.1 * Double(round % 7))); pause(1); back.tap() }
        }
        // The menus stand in the same place, and are asked in the same moments.
        let about = app.buttons["About this scan"]
        for round in 0..<7 {
            wait("the card can be tapped") { !back.exists && card.isHittable }
            card.tap()
            pause(0.3 + 0.1 * Double(round))
            wait("the menu's button is there") { self.element("more").exists && self.element("more").isHittable }
            element("more").tap()
            if about.waitForExistence(timeout: 1.6) { tap(at: CGPoint(x: 200, y: 620)); wait("the menu is closed") { !about.exists } } else { deaf.append(String(format: "menu %.1f s", 0.3 + 0.1 * Double(round))) }
            wait("the way back is free") { back.exists && back.isHittable }
            back.tap()
            wait("the list is back") { !back.exists }
        }
        XCTAssertEqual(deaf, [], "taps that were not answered")
    }

    func testPickingThingsOnThePlanShowsTheirSizes() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        wait("the LiDAR check is done", timeout: 25) { self.element("version").label.contains("2.60 m") }
        let plan = element("plan").frame
        XCTAssertEqual(part("sofa-1").label, "Sofa")

        part("sofa-1").tap()
        XCTAssertTrue(element("item-name").waitForExistence(timeout: 5), "the sheet for what was picked")
        XCTAssertEqual(element("item-name").label, "Sofa")
        XCTAssertTrue(element("dim-width").label.contains("≈ 2.10 m"), element("dim-width").label)
        XCTAssertTrue(element("dim-height").label.contains("≈ 0.85 m"), element("dim-height").label)
        pause(0.7)
        XCTAssertLessThan(part("sofa-1").frame.maxY, element("item-name").frame.minY, "the sofa is seen above its sizes")

        // The plan stays in use under the sheet: another tap, another thing.
        part("armchair-1").tap()
        wait("the sheet changes to the armchair") { self.element("item-name").label == "Armchair" }
        element("close-item").tap()
        wait("the sheet goes away") { !self.element("item-name").exists }
        part("table-1").tap()
        wait("the dining table") { self.element("item-name").exists && self.element("item-name").label == "Dining table" }
        XCTAssertTrue(element("dim-height").label.contains("0.75 m"), element("dim-height").label)
        XCTAssertTrue(element("dim-height").label.contains("±1 cm"), element("dim-height").label)
        pause(0.7)
        XCTAssertLessThan(part("table-1").frame.maxY, element("item-name").frame.minY, "the table has moved up above its sizes")

        // A tap on bare paper lets go of it, and the plan is where it was.
        tap(at: CGPoint(x: plan.minX + 6, y: plan.minY + 180))
        wait("the sheet goes away") { !self.element("item-name").exists }
        wait("the buttons are back") { self.element("sizes").isHittable && !self.element("whole").exists }
    }

    func testZoomingAndMovingThePlan() {
        launch(["-fullplan"])
        let table = part("table-2")               // the coffee table, in the middle of the room
        XCTAssertTrue(table.waitForExistence(timeout: 15))
        pause(1)
        let plan = element("plan"), before = table.frame, page = plan.frame, reset = element("whole")
        XCTAssertFalse(reset.exists)
        // The plan stands on its side here, as large as the screen lets it.
        XCTAssertGreaterThan(part("space-1").frame.height, part("space-1").frame.width, "a wide room stands upright on a tall screen")

        // Two taps zoom in on the spot, and pick nothing.
        table.doubleTap()
        XCTAssertTrue(reset.waitForExistence(timeout: 4), "zoomed in")
        wait("the table is drawn 2.8 times bigger, was \(before), is \(table.frame)") { abs(table.frame.width / before.width - 2.8) < 0.15 }
        XCTAssertEqual(table.frame.midX, before.midX, accuracy: 3, "what was under the finger stays under it")
        XCTAssertEqual(table.frame.midY, before.midY, accuracy: 3, "what was under the finger stays under it")
        XCTAssertFalse(element("item-name").exists, "two taps must not pick anything")

        // Dragging moves it once zoomed in.
        let zoomed = table.frame
        drag(CGPoint(x: page.midX + 60, y: page.midY - 60), CGPoint(x: page.midX - 30, y: page.midY - 100))
        wait("the table moved with the finger: was \(zoomed), is \(table.frame)") { table.frame.midX < zoomed.midX - 50 && table.frame.midY < zoomed.midY - 20 }
        reset.tap()
        wait("the whole plan again") { abs(table.frame.width - before.width) < 1 && abs(table.frame.midX - before.midX) < 1 && !reset.exists }

        // Two fingers zoom too, and pinched smaller than the screen it comes back by itself.
        plan.pinch(withScale: 2.2, velocity: 2)
        XCTAssertTrue(reset.waitForExistence(timeout: 4), "pinched in")
        XCTAssertGreaterThan(table.frame.width, before.width * 1.5)
        XCTAssertFalse(element("item-name").exists, "a pinch must not pick anything")
        reset.tap()
        wait("and back") { !reset.exists }
        plan.pinch(withScale: 0.6, velocity: -1.5)
        wait("not smaller than the screen") { abs(table.frame.width - before.width) < 1 && !reset.exists }
    }

    func testTheRulerCatchesOnWalls() {
        launch(["-fullplan"])
        let room = part("space-1"), ruler = element("ruler")
        XCTAssertTrue(room.waitForExistence(timeout: 15))
        pause(1)
        ruler.tap()
        wait("it says how long it is: \(ruler.value ?? "nil")") { (ruler.value as? String)?.hasSuffix(" m") == true }
        XCTAssertTrue(element("hint").exists, "a word on how to use it")
        // From one long wall to the other, a little short of each: it catches on them, and the room is 3.80 m wide.
        let box = room.frame, plan = element("plan").frame, y = (plan.height - 176 + 122) / 2, metre = box.width / 3.8, half = min(90, 1.2 * metre), free = box.minY + box.height * 0.93
        drag(CGPoint(x: plan.midX - half, y: y), CGPoint(x: box.minX + 5, y: free), holding: 0.2)
        drag(CGPoint(x: plan.midX + half, y: y), CGPoint(x: box.maxX - 5, y: free), holding: 0.2)
        wait("from wall to wall, says \(ruler.value ?? "nil")") { ["3.80 m", "3.81 m", "3.79 m"].contains(ruler.value as? String ?? "") }
        // Things are not picked while it is out, and it goes away again.
        part("table-1").tap()
        pause(0.6)
        XCTAssertFalse(element("item-name").exists)
        ruler.tap()
        wait("put away") { (ruler.value as? String ?? "").isEmpty }
        part("table-1").tap()
        wait("and things can be picked again") { self.element("item-name").exists }
    }
}

/// Sizes: one checked with a tape, and the list of all of them.
final class SizeFlows: Flow {
    func testASizeByTapeIsKeptAndCanBeTakenBack() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        part("sofa-1").tap()
        XCTAssertTrue(app.buttons["tape"].waitForExistence(timeout: 5))
        app.buttons["tape"].tap()
        let field = app.textFields["tape-width"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("208")
        app.buttons["Save"].tap()
        wait("the sofa's width is the tape's") { self.element("dim-width").exists && self.element("dim-width").label.contains("2.08 m") }
        XCTAssertTrue(element("dim-width").label.contains("the app said 2.10 m"), element("dim-width").label)

        // Read in feet and inches instead, it is the same size.
        app.buttons["tape"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "208")
        app.buttons["Feet and inches"].tap()
        wait("the number is shown in feet and inches, is \(field.value ?? "nil")") { (field.value as? String) == "6' 9⅞" }

        // The keys above the number pad: inches and a fraction,
        field.tap()
        field.typeText("81")
        app.buttons["tape-⅞"].tap()
        wait("81 and seven eighths, is \(field.value ?? "nil")") { (field.value as? String) == "81⅞" }
        // then feet, inches and another fraction in place of the first.
        app.buttons["tape-done"].tap()
        field.tap()
        field.typeText("6")
        app.buttons["tape-feet"].tap()
        field.typeText("9")
        app.buttons["tape-¾"].tap()
        app.buttons["tape-⅞"].tap()
        wait("six feet nine and seven eighths, is \(field.value ?? "nil")") { (field.value as? String) == "6' 9⅞" }
        app.buttons["tape-done"].tap()
        app.buttons["Centimetres"].tap()
        wait("and in centimetres again, is \(field.value ?? "nil")") { (field.value as? String) == "208" }

        // A slip is asked about before it is kept: 2.08 where 208 was meant.
        field.tap()
        field.typeText("2.08")
        app.buttons["Save"].tap()
        let question = element("tape-problem")
        XCTAssertTrue(question.waitForExistence(timeout: 3), "a number far from the app's own is asked about")
        XCTAssertTrue(question.label.contains("far from that"), question.label)
        XCTAssertTrue(field.exists, "the sheet stays open")
        // Something that is not a size at all is refused.
        app.buttons["tape-done"].tap()
        field.tap()
        field.typeText("2.0.8")
        app.buttons["Save"].tap()
        wait("it says that is not a size: \(question.label)") { question.exists && question.label.contains("not a size") }
        app.buttons["tape-done"].tap()
        field.tap()
        field.typeText("208")
        app.buttons["Save"].tap()
        wait("the sheet closes on the size that was there") { !field.exists && self.element("dim-width").exists && self.element("dim-width").label.contains("2.08 m") }

        // Cleared, it is taken back. A tap on a number picks all of it, so one press of delete clears it.
        app.buttons["tape"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        wait("the number is gone") { (field.value as? String) != "208" }
        app.buttons["Save"].tap()
        wait("the scanner's estimate is back") { self.element("dim-width").exists && self.element("dim-width").label.contains("≈ 2.10 m") }
        element("close-item").tap()
        wait("the buttons are back") { self.element("sizes").isHittable }
        element("sizes").tap()
        XCTAssertTrue(element("row-space-1").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["filter-tape"].exists, "no size by tape is counted any more")
    }

    func testWhatWasNotMeasuredToTheEndCanBeMeasuredAgain() {
        launch(["-fail", "sizes", "-sizes"])
        let again = element("measure-again")
        wait("it says that the LiDAR check did not come to its end", timeout: 25) { again.exists }
        pause(1)
        XCTAssertTrue(again.exists, "and the notice stays: it comes when all the work is done")
        XCTAssertFalse(app.buttons["filter-backed"].exists, "nothing is called measured")
        again.tap()
        wait("it has been measured now", timeout: 25) { !again.exists && self.app.buttons["filter-backed"].exists }
    }

    /// After an update of the app every room is worked out again. The open one has its turn first, though the others are newer.
    func testTheOpenRoomIsWorkedOutFirst() {
        launch(["-copies", "6", "-fullplan"])
        let title = element("version"), waiting = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Waiting its turn'"))
        var figures: [Int] = []
        wait("the open room is finished", timeout: 40) {
            let words = title.exists ? title.label : ""
            if let figure = words.firstMatch(of: /(\d+) %/).flatMap({ Int($0.1) }) { figures.append(figure) }
            return words.contains("ceiling 2.60 m")
        }
        XCTAssertEqual(figures, figures.sorted(), "how far it is only grows")
        element("back").tap()
        wait("the list is back") { !self.element("back").exists }
        XCTAssertGreaterThan(waiting.count, 0, "and the others still wait")
        XCTAssertFalse(waiting.firstMatch.label.contains("%"), "without pretending to be at work")
        launch()          // the copies go again
    }

    /// What went wrong is not tried again at every start, but a newer app may have the cure and tries it by itself.
    func testANewerAppTriesOnceMoreByItself() {
        launch(["-fail", "sizes", "-sizes"])
        let again = element("measure-again"), measured = app.buttons["filter-backed"]
        wait("the LiDAR check did not come to its end", timeout: 25) { again.exists }
        app.terminate()
        app.launchArguments = ["-open", "sample-living-room", "-sizes", "-startin", "m"]
        app.launch()
        wait("the same app says so again", timeout: 20) { again.exists }
        pause(4)
        XCTAssertTrue(again.exists, "and leaves it at that")
        XCTAssertFalse(measured.exists)
        app.terminate()
        app.launchArguments.append("-newer")
        app.launch()
        wait("a newer one has measured it", timeout: 30) { measured.exists && !again.exists }
    }

    /// A file that breaks off in the middle, on a full disk perhaps: the room is worked out once more, and opens.
    func testARoomWithABrokenFileIsPutRight() {
        launch(["-fullplan"])
        wait("the LiDAR check is done", timeout: 25) { self.element("version").label.contains("2.60 m") }
        pause(6)          // the photos are measured, and the floor and the walls are made
        app.terminate()
        app.launchArguments = ["-open", "sample-living-room", "-spoil", "-room3d", "-startin", "m"]
        app.launch()
        wait("the room is there", timeout: 20) { self.element("model").exists && (self.element("model").value as? String ?? "").contains("Turned") }
        element("mode-plan").tap()
        wait("and its plan") { self.part("sofa-1").exists }
    }

    func testTheListOfSizesFiltersSearchesFindsAndChangesUnits() {
        launch(["-fullplan"], units: "ft")
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        element("sizes").tap()
        let room = element("row-space-1"), ceiling = element("row-ceiling"), sofa = element("row-sofa-1")
        XCTAssertTrue(room.waitForExistence(timeout: 5))

        // Feet and inches, then metres, then back.
        let units = app.buttons["Units"]
        // To the inch while it is the scanner's estimate, to the half inch once the LiDAR points back it.
        XCTAssertTrue(room.label.contains("17'1\"") || room.label.contains("17'0½\""), room.label)
        units.tap()
        app.buttons["Metres"].tap()
        wait("metres") { room.label.contains("5.20 m") }
        units.tap()
        app.buttons["Feet and inches"].tap()
        wait("and back") { room.label.contains("17'") && !room.label.contains("5.20 m") }

        // Only the things with a size that has been measured: the room, the ceiling and the dining table, not the sofa.
        XCTAssertTrue(element("row-door-1").exists)
        // The list may have been opened before the LiDAR check was done; what it finds comes in by itself.
        XCTAssertTrue(app.buttons["filter-backed"].waitForExistence(timeout: 25), "the figures from the LiDAR check")
        app.buttons["filter-backed"].tap()
        wait("only what has been measured") { room.exists && ceiling.exists && self.element("row-table-1").exists && !sofa.exists && !self.element("row-door-1").exists }
        app.buttons["filter-all"].tap()
        wait("everything again") { self.element("row-door-1").exists }

        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("sofa")
        wait("only the sofa") { sofa.exists && !ceiling.exists && !room.exists }
        XCTAssertTrue(sofa.label.contains("6'11\""), sofa.label)

        // A row opens the tape sheet for that thing.
        sofa.tap()
        XCTAssertTrue(app.textFields["tape-width"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        wait("back on the list") { self.element("find-sofa-1").isHittable }

        // The mark beside its name shows it in the room.
        element("find-sofa-1").tap()
        wait("the sofa on the plan, with its sizes") { self.element("item-name").exists && self.element("item-name").label == "Sofa" && !sofa.exists }
    }
}

/// The room in 3D and through the camera, and photos: whatever is opened can be left again.
final class SpaceFlows: Flow {
    private func rests(_ model: XCUIElement) -> Bool { (model.value as? String)?.hasPrefix("Turned") == true }

    func testTheRoomIn3DTurnsPicksAndGoesBackToThePlan() {
        launch(["-room3d"])
        let model = element("model"), whole = element("whole")
        XCTAssertTrue(model.waitForExistence(timeout: 15), "the room in 3D")
        wait("it comes to rest: \(model.value ?? "nil")") { self.rests(model) }
        let first = model.value as? String
        XCTAssertFalse(whole.exists)

        // Whatever stands in the middle of the room.
        let window = app.windows.firstMatch.frame
        pickInTheMiddle()
        XCTAssertTrue(element("item-name").exists, "a tap in the room picks a thing")
        element("close-item").tap()
        wait("the sheet goes away") { !self.element("item-name").exists }

        // One finger turns it; the button in the corner brings the whole room back.
        drag(CGPoint(x: window.midX - 60, y: window.midY), CGPoint(x: window.midX + 70, y: window.midY))
        XCTAssertTrue(whole.waitForExistence(timeout: 4), "a way back to the whole room")
        wait("it has turned: was \(first ?? ""), is \(model.value ?? "nil")") { (model.value as? String) != first }
        app.pinch(withScale: 1.8, velocity: 1.5)
        XCTAssertTrue(element("back").isHittable, "the way out stays")
        whole.tap()
        wait("as it was at first, is \(model.value ?? "nil")", timeout: 8) { (model.value as? String) == first && !whole.exists }

        // It lies down into the plan and stands up again, with a thing's sheet up too.
        element("mode-plan").tap()
        wait("the plan") { self.part("sofa-1").exists && !model.exists || self.part("sofa-1").isHittable }
        pause(1.2)
        part("table-1").tap()
        wait("and the plan answers") { self.element("item-name").exists }
        element("close-item").tap()
        wait("the buttons are back") { self.element("mode-model").isHittable }
        element("mode-model").tap()
        wait("3D again, as it was", timeout: 8) { (model.value as? String) == first }
        // Somebody in a hurry.
        for _ in 1...5 { element("mode-plan").tap(); element("mode-model").tap() }
        element("mode-plan").tap()
        pause(1.6)
        part("table-1").tap()
        wait("the last one tapped is the one that comes") { self.element("item-name").exists && self.element("item-name").label == "Dining table" }
    }
    private func pickInTheMiddle() {
        for spot in [CGVector(dx: 0.45, dy: 0.5), CGVector(dx: 0.55, dy: 0.47), CGVector(dx: 0.37, dy: 0.5), CGVector(dx: 0.5, dy: 0.44), CGVector(dx: 0.6, dy: 0.52)] where !element("item-name").exists {
            app.coordinate(withNormalizedOffset: spot).tap()
            pause(0.7)
        }
    }

    /// What once trapped people: from 3D on to the camera there was no way back.
    func testSteppingIntoTheRoomAndWalkingAbout() {
        launch(["-room3d"])
        let model = element("model"), door = element("inside")
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        wait("the way in is there") { door.exists && door.isEnabled && door.isHittable }
        pause(1.5)
        let before = value(model)
        door.tap()
        wait("standing in it", timeout: 12) { self.value(model).contains("Standing in it") }
        XCTAssertTrue(element("mini-plan").exists, "the small plan with where one stands")
        let first = value(model), middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        // A finger turns one's eyes, and not the room.
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.3)
        wait("looks another way") { self.value(model) != first && self.place(model) == self.place(first) }
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.3)
        pause(1)
        // A tap on the small plan goes there, and one on the floor walks there.
        let here = place(model)
        element("mini-plan").coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.32)).tap()
        wait("stands somewhere else", timeout: 12) { self.value(model).contains("Standing in it") && self.place(model) != here }
        // On to the plan from inside, and back: one sees the room from above again.
        element("mode-plan").tap()
        wait("the plan is up") { self.element("plan").exists && !self.element("mini-plan").exists }
        element("mode-model").tap()
        wait("the room from above", timeout: 12) { door.exists && door.isEnabled && self.value(model).contains("Turned") }
        door.tap()
        wait("in it again", timeout: 12) { self.value(model).contains("Standing in it") }
        door.tap()
        wait("out of it", timeout: 12) { self.value(model).contains("Turned") }
        XCTAssertEqual(value(model), before, "where it was before")
        XCTAssertFalse(element("mini-plan").exists)
    }
    func testStandingWhereAPhotoWasTaken() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        let model = element("model")
        for (n, photo) in ["photo-2", "photo-9"].enumerated() {
            // The first time from the plan, the second time from inside the room.
            element("photos").tap()
            XCTAssertTrue(element(photo).waitForExistence(timeout: 5))
            element(photo).tap()
            wait("the photo is open") { self.element("stand-here").exists && self.element("stand-here").isHittable }
            let was = value(model)
            element("stand-here").tap()
            wait("standing where it was taken (\(n + 1))", timeout: 15) { model.exists && self.value(model).contains("Standing in it") && self.value(model) != was }
            XCTAssertFalse(element("close-photo").exists, "the photo is gone")
            XCTAssertFalse(element("close-sheet").exists, "and the sheet with all of them")
            wait("the buttons are back") { self.element("photos").isHittable }
            pause(0.6)
        }
    }
    private func value(_ e: XCUIElement) -> String { e.exists ? e.value as? String ?? "" : "" }
    private func place(_ e: XCUIElement) -> String { place(value(e)) }
    /// "Standing in it, 1.2 metres across and 3.4 metres down the plan": without which way.
    private func place(_ words: String) -> String { words.components(separatedBy: ", turned").first ?? "" }

    func testChangingBetween3DAndTheCamera() {
        launch(["-room3d", "-fakecamera"])
        let model = element("model"), table = element("table"), back = element("back")
        let toModel = element("mode-model"), toTable = element("mode-table")
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        func stands() -> Bool { table.exists && (table.value as? String) == "It stands in front of you" }

        toTable.tap()
        wait("the camera's picture") { table.exists && !model.exists }
        XCTAssertTrue(back.isHittable, "the way out is there while the camera starts")
        XCTAssertTrue(toModel.isHittable, "so is the way back to 3D")
        wait("the room stands on the table", timeout: 10, until: stands)
        wait("and can be seen") { self.warmth() > 0.12 }

        toModel.tap()
        wait("3D again") { model.exists && !table.exists }

        // Somebody in a hurry: there and back before either has come up.
        for _ in 1...6 { toTable.tap(); toModel.tap() }
        toTable.tap()
        wait("the last one tapped is the one that comes", timeout: 12, until: stands)
        XCTAssertFalse(model.exists)
        wait("with the room in it") { self.warmth() > 0.12 }

        // The model can be moved, resized and turned, and the way out is still there.
        let window = app.windows.firstMatch.frame
        drag(CGPoint(x: window.midX, y: window.midY), CGPoint(x: window.midX + 30, y: window.midY + 40))
        table.pinch(withScale: 1.5, velocity: 1.5)
        XCTAssertTrue(back.isHittable)
        XCTAssertTrue(stands())
        element("mode-plan").tap()
        wait("the plan") { !table.exists && self.part("table-1").exists }
        pause(0.6)
        part("table-1").tap()
        wait("and it answers") { self.element("item-name").exists }
    }

    func testAPhotoCanAlwaysBeLeft() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        element("photos").tap()
        let photo = element("photo-1"), close = element("close-photo"), words = element("photo-words")
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        photo.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "a way out")
        wait("which photo it is, says \(words.label)") { words.label.hasPrefix("1 of ") }
        // Apple's own viewer hides its buttons after a moment; this one must not.
        pause(3.5)
        XCTAssertTrue(close.isHittable, "the way out stays")

        app.swipeLeft()
        wait("the next photo, says \(words.label)") { words.label.hasPrefix("2 of ") }
        // Closer up, a swipe moves the photo and not the page, and the way out is still there.
        let spot = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        spot.doubleTap()
        pause(0.7)
        app.swipeLeft()
        pause(0.7)
        XCTAssertTrue(words.label.hasPrefix("2 of "), "zoomed in, still the same photo: \(words.label)")
        XCTAssertTrue(close.isHittable, "a way out when zoomed in")
        spot.doubleTap()
        pause(0.7)
        app.swipeLeft()
        wait("whole again, a swipe goes on, says \(words.label)") { words.label.hasPrefix("3 of ") }

        // Pulled down, it closes; and so it does by its button.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        wait("pulled down, it closes") { !close.exists }
        wait("back on the photos") { photo.isHittable }
        photo.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        spot.doubleTap()
        pause(0.7)
        close.tap()
        wait("closed while zoomed in") { !close.exists && photo.isHittable }
        element("close-sheet").tap()
        wait("and back in the room") { self.element("photos").isHittable }
    }

    /// How much of the middle of the screen has the warm colours of a room (the stand-in for the camera's picture is plain grey).
    private func warmth() -> Double {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let side = 60
        var dots = [UInt8](repeating: 0, count: side * side * 4)
        let context = CGContext(data: &dots, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let middle = image.cropping(to: CGRect(x: w * 0.2, y: h * 0.3, width: w * 0.6, height: h * 0.32)) else { return 0 }
        context.draw(middle, in: CGRect(x: 0, y: 0, width: side, height: side))
        let warm = stride(from: 0, to: dots.count, by: 4).filter { Int(dots[$0]) - Int(dots[$0 + 2]) > 12 }.count
        return Double(warm) / Double(side * side)
    }
}
