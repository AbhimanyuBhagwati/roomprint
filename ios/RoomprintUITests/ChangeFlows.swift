import XCTest

/// Moving things about: by hand, with undo, kept as a design or thrown away.
final class ArrangeFlows: Flow {
    private func near(_ a: CGRect, _ b: CGRect, _ slack: CGFloat = 2) -> Bool { abs(a.midX - b.midX) < slack && abs(a.midY - b.midY) < slack && abs(a.width - b.width) < slack && abs(a.height - b.height) < slack }
    private var changes: String { element("arrange-changes").label }

    func testMovingUndoingAndKeepingAnArrangement() {
        launch(["-fullplan"])
        let sofa = part("sofa-1")
        XCTAssertTrue(sofa.waitForExistence(timeout: 15))
        pause(1)
        let was = sofa.frame
        element("arrange").tap()
        XCTAssertTrue(element("arrange-done").waitForExistence(timeout: 5))
        XCTAssertFalse(element("arrange-undo").isEnabled)

        // A finger on the sofa moves the sofa, not the plan.
        let room = part("space-1").exists ? part("space-1").frame : .zero
        drag(middle(was), CGPoint(x: was.midX + 70, y: was.midY + 60), holding: 0.3)
        wait("the sofa has moved: was \(was), is \(sofa.frame)") { sofa.frame.midX > was.midX + 40 && sofa.frame.midY > was.midY + 30 }
        if room != .zero { XCTAssertEqual(part("space-1").frame, room, "the plan stays where it is") }
        wait("it is picked") { self.element("arrange-name").exists && self.element("arrange-name").label == "Sofa" }
        wait("one change") { self.changes == "1 change" }
        let moved = sofa.frame

        element("arrange-undo").tap()
        wait("back where it was") { self.near(sofa.frame, was) && self.changes == "No changes yet" }
        element("arrange-redo").tap()
        wait("and there again") { self.near(sofa.frame, moved) && self.changes == "1 change" }

        element("arrange-turn").tap()
        wait("a quarter turn: was \(moved.size), is \(sofa.frame.size)") { abs(sofa.frame.width - moved.height) < 3 && abs(sofa.frame.height - moved.width) < 3 }
        element("arrange-undo").tap()
        wait("turned back") { self.near(sofa.frame, moved) }

        // A copy, taken away again.
        element("arrange-copy").tap()
        XCTAssertTrue(part("sofa-2").waitForExistence(timeout: 4), "a second sofa")
        element("arrange-remove").tap()
        wait("and gone") { !self.part("sofa-2").exists }

        // Something new. It is put where there is room, and picked.
        element("arrange-add").tap()
        XCTAssertTrue(element("add-Armchair").waitForExistence(timeout: 5))
        element("add-Armchair").tap()
        XCTAssertTrue(part("armchair-2").waitForExistence(timeout: 5), "the new armchair is on the plan")
        wait("and picked") { self.element("arrange-name").exists && self.element("arrange-name").label.hasPrefix("Armchair") }
        element("arrange-size").tap()
        let width = app.sliders["size-width"]
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        let small = part("armchair-2").frame
        width.adjust(toNormalizedSliderPosition: 0.8)
        element("size-done").tap()
        wait("it is larger: was \(small.size), is \(part("armchair-2").frame.size)") { max(self.part("armchair-2").frame.width, self.part("armchair-2").frame.height) > max(small.width, small.height) + 10 }

        // Kept, it is a version of the room beside the scan, which stays as it was.
        element("arrange-done").tap()
        let version = element("version")
        wait("kept under a name of its own, is \(version.value ?? "nil")", timeout: 10) { version.exists && (version.value as? String) == "My arrangement" }
        XCTAssertTrue(part("armchair-2").exists)
        wait("the sofa is where it was put") { self.near(sofa.frame, moved) }
        version.tap()
        app.buttons["As scanned"].tap()
        wait("the room as it was scanned") { (version.value as? String) == "As scanned" && !self.part("armchair-2").exists && self.near(sofa.frame, was) }

        // Opened again it can be changed further, or thrown away.
        version.tap()
        app.buttons["My arrangement"].tap()
        wait("the design") { self.part("armchair-2").exists }
        version.tap()
        app.buttons["Delete this design"].tap()
        XCTAssertTrue(app.buttons["Delete design"].waitForExistence(timeout: 4), "it asks first")
        app.buttons["Delete design"].tap()
        wait("only the scan is left") { !self.part("armchair-2").exists && version.label.contains("Sample living room") }
    }

    func testAnArrangementCanBeThrownAway() {
        launch(["-fullplan"])
        let table = part("table-1")
        XCTAssertTrue(table.waitForExistence(timeout: 15))
        pause(1)
        let was = table.frame
        element("arrange").tap()
        XCTAssertTrue(element("arrange-cancel").waitForExistence(timeout: 5))
        // Nothing changed: it goes away without a question.
        element("arrange-cancel").tap()
        wait("the room's own buttons are back") { self.element("arrange").isHittable }

        element("arrange").tap()
        XCTAssertTrue(element("arrange-cancel").waitForExistence(timeout: 5))
        drag(middle(was), CGPoint(x: was.midX - 30, y: was.midY - 90), holding: 0.3)
        wait("moved") { table.frame.midY < was.midY - 40 }
        XCTAssertTrue(element("arrange-trouble").waitForExistence(timeout: 3), "it says what is in the way")
        element("arrange-cancel").tap()
        XCTAssertTrue(app.buttons["Throw away"].waitForExistence(timeout: 4), "it asks first")
        app.buttons["Throw away"].tap()
        wait("everything is where it was: \(was), is \(table.frame)") { self.element("arrange").exists && self.near(table.frame, was) }
    }

    func testArrangingIn3D() {
        launch(["-room3d"])
        XCTAssertTrue(element("model").waitForExistence(timeout: 15))
        wait("it comes to rest") { (self.element("model").value as? String)?.hasPrefix("Turned") == true }
        element("arrange").tap()
        XCTAssertTrue(element("arrange-done").waitForExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        for spot in [CGPoint(x: 0.45, y: 0.5), CGPoint(x: 0.55, y: 0.47), CGPoint(x: 0.37, y: 0.5), CGPoint(x: 0.5, y: 0.44)] where !element("arrange-name").exists {
            let from = CGPoint(x: window.width * spot.x, y: window.height * spot.y)
            drag(from, CGPoint(x: from.x + 40, y: from.y + 20), holding: 0.3)
            pause(0.6)
        }
        XCTAssertTrue(element("arrange-name").exists, "a finger on a thing takes hold of it")
        wait("and moves it") { self.changes == "1 change" }
        // The plan shows the same arrangement, and it can be kept from there.
        element("mode-plan").tap()
        wait("the plan") { self.part("sofa-1").exists }
        element("arrange-done").tap()
        wait("kept", timeout: 10) { (self.element("version").value as? String) == "My arrangement" }
    }
}

/// The scanner's own controls, a camera that does not come, an AI's answer, and what can be handed on.
final class OtherFlows: Flow {
    /// Apple's scanner draws its guidance and a small model of the room over the camera's picture,
    /// so nothing of ours may lie on the picture, and the picture keeps its size whatever we say.
    func testTheScannersControls() {
        func show(_ state: String) {
            app.terminate()
            app.launchArguments = ["-scanui", state]
            app.launch()
        }
        show("scanning")
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 10))
        let picture = element("viewfinder").frame
        XCTAssertLessThanOrEqual(picture.minY, 0.5, "the picture starts at the top of the screen")
        XCTAssertGreaterThan(picture.height, app.windows.firstMatch.frame.height * 0.65, "most of the screen is picture")
        for part in [element("scan-message"), app.buttons["Cancel the scan"], app.buttons["done"]] {
            XCTAssertTrue(part.exists)
            XCTAssertGreaterThanOrEqual(part.frame.minY, picture.maxY - 0.5, "\(part) lies on the picture")
        }
        XCTAssertTrue(element("scan-message").label.hasPrefix("Move slowly"))
        // There are photos already: one tap beside the button must not cost the whole scan.
        app.buttons["Cancel the scan"].tap()
        XCTAssertTrue(app.buttons["Throw it away"].waitForExistence(timeout: 4), "it asks first")
        show("tip")
        XCTAssertTrue(element("scan-message").waitForExistence(timeout: 10))
        XCTAssertTrue(element("scan-message").label.hasPrefix("Point the phone at the ceiling"))
        XCTAssertEqual(element("viewfinder").frame, picture, "the picture keeps its size when a tip shows")
        show("working")
        XCTAssertTrue(app.staticTexts["Working out the room"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["58 %"].exists)
        XCTAssertFalse(app.buttons["done"].exists)
        XCTAssertEqual(element("viewfinder").frame, picture, "the picture keeps its size while the room is worked out")
        XCTAssertFalse(app.buttons["stop-waiting"].exists)
        // When Apple's part never answers, nobody is left waiting for good.
        show("stuck")
        XCTAssertTrue(app.buttons["stop-waiting"].waitForExistence(timeout: 10), "a way out of waiting")
        XCTAssertEqual(element("viewfinder").frame, picture, "the picture keeps its size then too")
        app.buttons["stop-waiting"].tap()
        XCTAssertTrue(app.buttons["Throw it away"].waitForExistence(timeout: 4), "it asks first")
        XCTAssertTrue(app.buttons["Use what it has so far"].exists, "and what was seen of the room can be kept")
        show("failed")
        XCTAssertTrue(app.staticTexts["The scan did not finish"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Close"].isHittable)
        XCTAssertEqual(element("viewfinder").frame, picture, "the picture keeps its size when a scan fails")
        // A finished scan that found no space on the phone is still there, and can be written down once there is some.
        show("full")
        XCTAssertTrue(app.staticTexts["The scan is not saved yet"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["scan-again"].isHittable)
        app.buttons["Throw away"].tap()
        XCTAssertTrue(app.buttons["Throw it away"].waitForExistence(timeout: 4), "it asks first")
    }

    /// A camera that is not allowed, or that does not start, says so, and leaves every way out open.
    func testACameraThatDoesNotComeTrapsNobody() {
        launch(["-ar", "-fakecamera", "failed"])
        let again = app.buttons["Try again"], back = element("back"), toModel = element("mode-model"), toTable = element("mode-table")
        XCTAssertTrue(again.waitForExistence(timeout: 20), "it says so")
        XCTAssertTrue(app.staticTexts["The camera did not start."].exists)
        XCTAssertTrue(back.isHittable && toModel.isHittable, "the ways out")
        toModel.tap()
        wait("3D works without it") { self.element("model").exists && !again.exists }
        toTable.tap()
        XCTAssertTrue(again.waitForExistence(timeout: 6))
        again.tap()
        wait("it can be tried again", timeout: 10) { (self.element("table").value as? String) == "It stands in front of you" && !again.exists }

        launch(["-ar", "-fakecamera", "denied"])
        XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 20), "it says where to allow it")
        XCTAssertTrue(back.isHittable && toModel.isHittable, "the ways out")
        back.tap()
        wait("back on the list") { !back.exists && self.element("scan-sample-living-room").isHittable }
    }

    func testAnAnswerFromAnAIBecomesADesign() {
        launch(["-fullplan", "-reply", #"Here is my idea. {"name":"Shelf by the door","edits":[{"op":"add","kind":"storage","label":"bookshelf","size":[0.8,1.8,0.3],"at":[4.3,3.55],"yaw":0}],"notes":"A bookshelf on the bottom wall."}"#])
        let keep = element("keep")
        XCTAssertTrue(keep.waitForExistence(timeout: 15))
        wait("the answer was read") { self.element("outcome-name").label == "Shelf by the door" }
        keep.tap()

        let version = element("version")
        wait("the design is shown, is \(version.value ?? "nil")", timeout: 8) { version.exists && (version.value as? String) == "Shelf by the door" }
        XCTAssertTrue(part("storage-3").waitForExistence(timeout: 5), "the added bookshelf is on the plan")
        XCTAssertEqual(part("storage-3").label, "Bookshelf")
        wait("the menu can be opened") { version.isHittable }
        version.tap()
        app.buttons["As scanned"].tap()
        wait("the room as it was scanned") { (version.value as? String) == "As scanned" && !self.part("storage-3").exists }
    }

    /// The way most people will do it: copied in a chat app, one tap here, and no question about it.
    func testAnAnswerIsPastedWithOneTap() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        element("ask").tap()
        let copy = element("copy")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        app.buttons["Make it feel bigger"].tap()
        copy.tap()
        wait("the room is on the clipboard") { UIPasteboard.general.hasStrings && copy.label.contains("Copied") }

        UIPasteboard.general.string = #"Sure! {"name":"Plant in the corner","edits":[{"op":"add","kind":"plant","label":"plant","size":[0.4,1.2,0.4],"at":[4.8,3.4],"yaw":0}]}"#
        let paste = element("paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        XCTAssertFalse(element("keep").exists, "there is nothing to keep yet")
        paste.tap()
        wait("the answer was pasted and read", timeout: 8) { self.element("outcome-name").exists && self.element("outcome-name").label == "Plant in the corner" }
        XCTAssertTrue(element("keep").exists)

        UIPasteboard.general.string = "I am sorry, I cannot help with that."
        for _ in 0..<3 where !paste.isHittable { app.swipeDown() }
        paste.tap()
        wait("an answer without changes says so") { self.element("ask-problem").exists && !self.element("keep").exists }
        UIPasteboard.general.string = ""
    }

    /// Each of the files can be made and handed on.
    func testEverythingCanBeShared() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        wait("the LiDAR check is done", timeout: 25) { self.element("version").label.contains("2.60 m") }
        element("share").tap()
        for kind in ["plan", "picture", "look", "model", "scan"] {
            let button = element("share-" + kind)
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            wait("the button for the \(kind) can be tapped") { button.isHittable }
            button.tap()
            let sheet = app.otherElements["ActivityListView"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 20), "the phone's own list of where the \(kind) can go")
            XCTAssertFalse(app.staticTexts["That could not be made."].exists)
            let close = app.buttons["header.closeButton"]
            wait("its way out") { self.canBeTapped(close) }
            close.tap()
            wait("closed again") { !sheet.exists }
        }
    }

    func testARoomAndADesignAreHandedToAnAI() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        handOver()

        // The same for a design made from an answer.
        launch(["-fullplan", "-reply", #"{"name":"Turned","edits":[{"op":"rotate","id":"table-1","by":90}]}"#])
        let keep = element("keep")
        XCTAssertTrue(keep.waitForExistence(timeout: 15))
        wait("the answer can be kept") { self.canBeTapped(keep) }
        keep.tap()
        wait("the design is shown") { (self.element("version").value as? String) == "Turned" }
        handOver()
    }
    private func handOver() {
        let ask = element("ask"), send = element("send"), sheet = app.otherElements["ActivityListView"], close = app.buttons["header.closeButton"]
        wait("an AI can be asked") { self.canBeTapped(ask) }
        ask.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        wait("the room can be handed over") { self.canBeTapped(send) }
        send.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "the phone's own list of where it can go")
        wait("its way out") { self.canBeTapped(close) }
        close.tap()
        wait("closed again") { !sheet.exists }
    }
}
