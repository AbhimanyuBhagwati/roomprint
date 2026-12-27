import XCTest

/// One thing in the middle of another: a question while sizes are shown, an answer about a design,
/// something else picked while a size is being changed, the app closed in the middle of it all.
final class QuestionFlows: Flow {
    private var changes: String { element("arrange-changes").label }

    /// What an AI says about a design goes on top of that design.
    func testAnAnswerAboutADesignKeepsTheDesign() {
        launch(["-fullplan", "-reply", #"{"name":"No armchair","edits":[{"op":"remove","id":"armchair-1"}]}"#])
        let keep = element("keep"), version = element("version")
        XCTAssertTrue(keep.waitForExistence(timeout: 15))
        wait("the answer can be kept") { self.canBeTapped(keep) }
        keep.tap()
        wait("the first design is shown", timeout: 8) { (version.value as? String) == "No armchair" && !self.part("armchair-1").exists }
        let table = part("table-1").frame

        UIPasteboard.general.string = #"{"name":"Table by the wall","edits":[{"op":"move","id":"table-1","by":[-0.6,0.4]}]}"#
        wait("an AI can be asked") { self.canBeTapped(self.element("ask")) }
        element("ask").tap()
        XCTAssertTrue(element("paste").waitForExistence(timeout: 5))
        wait("it can be pasted") { self.canBeTapped(self.element("paste")) }
        element("paste").tap()
        wait("the second answer was read", timeout: 8) { self.element("outcome-name").exists && self.element("outcome-name").label == "Table by the wall" && self.canBeTapped(keep) }
        keep.tap()
        wait("the second design is shown", timeout: 8) { (version.value as? String) == "Table by the wall" }
        wait("with its table moved: was \(table), is \(part("table-1").frame)") { abs(self.part("table-1").frame.midX - table.midX) > 8 || abs(self.part("table-1").frame.midY - table.midY) > 8 }
        XCTAssertFalse(part("armchair-1").exists, "and still without the armchair")
        UIPasteboard.general.string = ""
    }

    /// The sheet with a thing's width, depth and height is always about the thing that is picked.
    func testTheSizeSheetFollowsWhatIsPicked() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        pause(1)
        element("arrange").tap()
        XCTAssertTrue(element("arrange-done").waitForExistence(timeout: 5))
        tap(at: middle(part("tv-1").frame))
        wait("the television is picked") { self.element("arrange-name").exists && self.element("arrange-name").label.hasPrefix("T") }
        element("arrange-size").tap()
        let name = element("size-name"), width = app.sliders["size-width"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let first = name.label, size = width.value as? String
        // Another one, over the sheet that is up.
        let other = [part("armchair-1"), part("storage-1"), part("table-1"), part("sofa-1")].first { $0.exists && $0.frame.midY < name.frame.minY - 60 }
        XCTAssertNotNil(other, "something is to be seen above the sheet")
        tap(at: middle(other!.frame))
        wait("it is about the other one now, is \(name.label)") { name.exists && name.label != first && (width.value as? String) != size }
        // Cancel asks first, also while the sheet is up; nothing has changed yet, so there is nothing to ask.
        width.adjust(toNormalizedSliderPosition: 0.7)
        wait("one change") { self.changes == "1 change" }
        element("arrange-cancel").tap()
        XCTAssertTrue(app.buttons["Throw away"].waitForExistence(timeout: 4), "the question comes, over the room and not under the sheet")
        app.buttons["Throw away"].tap()
        wait("the room's own buttons are back") { self.element("arrange").exists && !name.exists && self.element("arrange").isHittable }
    }

    /// Renaming and deleting from inside a room, with the sizes of something up.
    func testRenamingAndDeletingFromInsideARoom() {
        launch(["-fullplan"])
        let sofa = part("sofa-1"), version = element("version")
        XCTAssertTrue(sofa.waitForExistence(timeout: 15))
        pause(1)
        sofa.tap()
        XCTAssertTrue(element("item-name").waitForExistence(timeout: 5))
        element("more").tap()
        app.buttons["Rename"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the question comes although the sizes were up")
        XCTAssertEqual(field.value as? String, "Sample living room")
        pause(0.6)
        field.typeText("Reading room")          // the old name is selected, so this takes its place
        XCTAssertEqual(field.value as? String, "Reading room")
        app.alerts.buttons["Save"].tap()
        wait("it has its new name at once, is \(version.label)", timeout: 3) { version.label.contains("Reading room") }

        element("back").tap()
        let card = element("scan-sample-living-room")
        wait("the card has it too") { card.exists && card.isHittable && card.label.contains("Reading room") }
        // Closed and opened again, it is still there.
        app.terminate()
        app.launchArguments = ["-startin", "m"]
        app.launch()
        wait("the name was kept", timeout: 15) { card.exists && card.label.contains("Reading room") }

        // Its card may lie further down than the screen reaches.
        for _ in 0..<4 where card.frame.midY > app.windows.firstMatch.frame.height - 170 { app.swipeUp() }
        card.tap()
        wait("open") { self.canBeTapped(self.element("more")) }
        element("more").tap()
        app.buttons["Delete scan"].tap()
        let sure = app.buttons["Delete scan"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 4), "it asks first")
        wait("it can be answered") { self.canBeTapped(sure) }
        sure.tap()
        wait("the room has closed and is gone") { !self.element("back").exists && !card.exists }
    }

    /// The phone may close an app that is out of sight. What was being moved about is offered again.
    func testAnArrangementIsGoneOnWithAfterTheAppWasClosed() {
        launch(["-fullplan"])
        let table = part("table-1")
        XCTAssertTrue(table.waitForExistence(timeout: 15))
        pause(1)
        let was = table.frame
        element("arrange").tap()
        XCTAssertTrue(element("arrange-done").waitForExistence(timeout: 5))
        drag(middle(was), CGPoint(x: was.midX - 40, y: was.midY - 60), holding: 0.3)
        wait("moved") { self.changes == "1 change" && table.frame.midY < was.midY - 30 }
        pause(0.8)
        let moved = table.frame
        app.terminate()

        app.launchArguments = ["-startin", "m", "-open", "sample-living-room", "-fullplan"]
        app.launch()
        let on = app.alerts.buttons["Carry on"]
        XCTAssertTrue(on.waitForExistence(timeout: 15), "it is offered")
        on.tap()
        wait("the same arrangement again: was \(moved), is \(table.frame)", timeout: 8) { self.element("arrange-done").exists && self.changes == "1 change" && abs(table.frame.midX - moved.midX) < 3 && abs(table.frame.midY - moved.midY) < 3 }
        element("arrange-undo").tap()
        wait("and it can be undone") { self.changes == "No changes yet" && abs(table.frame.midY - was.midY) < 3 }
        element("arrange-redo").tap()
        wait("and done again") { self.changes == "1 change" }
        element("arrange-cancel").tap()
        XCTAssertTrue(app.buttons["Throw away"].waitForExistence(timeout: 4))
        app.buttons["Throw away"].tap()
        wait("the room's own buttons are back") { self.element("arrange").exists }

        // Thrown away, it is not offered again.
        app.terminate()
        app.launch()
        wait("open", timeout: 15) { self.canBeTapped(self.element("arrange")) }
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    /// With the ruler in the hand nothing on the plan can be picked, so it makes way for something that is to be shown.
    func testTheRulerMakesWayForSomethingToBeFound() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        pause(1)
        element("ruler").tap()
        wait("the ruler is on the plan") { self.element("ruler").isSelected }
        element("sizes").tap()
        let find = element("find-sofa-1")
        XCTAssertTrue(find.waitForExistence(timeout: 8))
        for _ in 0..<6 where !find.isHittable { app.swipeUp() }
        find.tap()
        wait("the sofa's sizes come up", timeout: 8) { self.element("item-name").exists && self.element("item-name").label == "Sofa" }
        XCTAssertFalse(element("ruler").isSelected, "and the ruler is put away")
    }

    /// A question and a sheet that are wanted at the same moment come one after the other. The phone would lose one of them, and
    /// every sheet after it.
    func testAQuestionAndASheetComeOneAfterTheOther() {
        launch(["-fullplan"])
        let table = part("table-1")
        XCTAssertTrue(table.waitForExistence(timeout: 15))
        pause(1)
        let was = table.frame
        element("arrange").tap()
        XCTAssertTrue(element("arrange-done").waitForExistence(timeout: 5))
        drag(middle(was), CGPoint(x: was.midX - 40, y: was.midY - 60), holding: 0.3)
        wait("moved") { self.changes == "1 change" }
        pause(0.8)
        app.terminate()

        app.launchArguments = ["-startin", "m", "-open", "sample-living-room", "-fullplan", "-select", "sofa-1"]
        app.launch()
        let later = app.alerts.buttons["Not now"], name = element("item-name")
        wait("one of the two comes", timeout: 15) { later.exists || name.exists }
        if !later.exists {
            wait("the sofa's sizes can be put away") { self.canBeTapped(self.element("close-item")) }
            element("close-item").tap()
        }
        XCTAssertTrue(later.waitForExistence(timeout: 6), "then the question comes")
        wait("it can be answered") { self.canBeTapped(later) }
        later.tap()
        wait("the question goes") { !later.exists }
        for (button, there) in [("sizes", "row-sofa-1"), ("photos", "photo-1"), ("ask", "wish")] {
            wait("\(button) can be tapped") { self.canBeTapped(self.element(button)) }
            element(button).tap()
            XCTAssertTrue(element(there).waitForExistence(timeout: 6), "\(button) comes up")
            wait("it can be closed") { self.canBeTapped(self.element("close-sheet")) }
            element("close-sheet").tap()
            wait("and goes") { !self.element(there).exists }
            XCTAssertFalse(later.exists, "nobody is asked twice")
        }
    }

    /// The sizes of a thing leave room to tap at the plan. A photo opened there takes their place, and can be left again.
    func testAPhotoOpensFromThePlanWhileSizesAreUp() {
        launch(["-fullplan", "-layers", "names,sizes,spots"])
        let sofa = part("sofa-1"), name = element("item-name")
        XCTAssertTrue(sofa.waitForExistence(timeout: 15))
        pause(1)
        sofa.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let spots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'plan-photo-'"))
        wait("a place where a photo was taken is above the sheet") { spots.allElementsBoundByIndex.contains { $0.exists && $0.frame.midY < name.frame.minY - 60 && $0.frame.midY > 130 } }
        guard let spot = spots.allElementsBoundByIndex.first(where: { $0.frame.midY < name.frame.minY - 60 && $0.frame.midY > 130 }) else { return XCTFail("no such place") }
        tap(at: middle(spot.frame))
        wait("the photo comes, the sizes go", timeout: 8) { self.element("close-photo").exists && !name.exists }
        wait("it can be closed") { self.canBeTapped(self.element("close-photo")) }
        element("close-photo").tap()
        wait("the room's buttons are back") { self.canBeTapped(self.element("sizes")) }
        element("sizes").tap()
        XCTAssertTrue(element("row-sofa-1").waitForExistence(timeout: 6), "and a sheet still comes up")
    }

    /// What is found from the list of sizes is shown in the view that is up, here the room in 3D.
    func testSomethingIsFoundIn3D() {
        launch(["-room3d"])
        let model = element("model"), find = element("find-sofa-1")
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        wait("it comes to rest") { (model.value as? String)?.hasPrefix("Turned") == true }
        element("sizes").tap()
        XCTAssertTrue(find.waitForExistence(timeout: 8))
        for _ in 0..<6 where !find.isHittable { app.swipeUp() }
        find.tap()
        wait("the sofa's sizes come up over the model", timeout: 8) { self.element("item-name").exists && self.element("item-name").label == "Sofa" && model.exists }
        element("close-item").tap()
        wait("and go again") { !self.element("item-name").exists && self.canBeTapped(self.element("sizes")) }
    }
}
