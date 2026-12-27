import XCTest

/// Apple's own audit of every screen: letters that stand out too little, things too small for a
/// finger, text that is cut off, and buttons that say nothing to someone who cannot see them.
final class AccessFlows: Flow {
    private var found: [String] = []

    /// Notes what the audit has against the screen that is up now.
    private func audit(_ screen: String) {
        try? app.performAccessibilityAudit(for: .all) { issue in
            let what = issue.element.map { "\($0.elementType.rawValue) \($0.identifier) '\($0.label.prefix(50))' \($0.frame.integral)" } ?? "somewhere"
            self.found.append("AUDIT \(screen): \(issue.compactDescription) | \(what)")
            return true
        }
    }
    func testAuditOfTheRoom() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        pause(1)
        for left in ["sample", "scan"] { XCTAssertFalse(element(left).exists, "the list can still be reached behind the room: \(left)") }
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'scan-'")).count, 0, "a card can still be reached behind the room")
        audit("plan")
        part("sofa-1").tap()
        XCTAssertTrue(element("item-name").waitForExistence(timeout: 5))
        pause(1)
        audit("thing")
        element("close-item").tap()
        pause(0.8)
        element("mode-model").tap()
        pause(2)
        audit("3D")
        element("arrange").tap()
        pause(1.2)
        audit("arrange")
        found.forEach { print($0) }
    }
    func testAuditOfTheSheets() {
        launch(["-fullplan"])
        XCTAssertTrue(part("sofa-1").waitForExistence(timeout: 15))
        for id in ["sizes", "photos", "ask", "share"] {
            element(id).tap()
            XCTAssertTrue(element("close-sheet").waitForExistence(timeout: 5))
            pause(1)
            audit(id)
            element("close-sheet").tap()
            wait("the sheet goes down") { !self.element("close-sheet").exists }
            pause(0.4)
        }
        element("back").tap()
        pause(1.5)
        audit("list")
        found.forEach { print($0) }
    }
}
