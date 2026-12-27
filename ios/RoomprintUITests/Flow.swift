import XCTest

/// Taps through the app the way a person would, in the simulator, with the made-up room.
/// Run with: tools/ui-test.sh
///
/// The flows are in groups (one class each) because Xcode runs classes side by side, each in
/// a simulator of its own.
class Flow: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // For an app built with Xcode's sanitizers: where they write what they find (TEST_RUNNER_SAN=log_path=… in front of xcodebuild).
        if let options = Self.sanitizers { for name in ["TSAN_OPTIONS", "ASAN_OPTIONS"] { app.launchEnvironment[name] = options } }
    }
    private static let sanitizers = ProcessInfo.processInfo.environment["SAN"]
    /// With them the app is many times slower, and what it works out by itself takes that much longer to come.
    private static let patience: Double = sanitizers == nil ? 1 : 5

    /// Starts the app on the made-up room, thrown away and made again so nothing is left from the last test.
    func launch(_ more: [String] = [], units: String = "m") {
        app.launchArguments = ["-freshsample", "-startin", units, "-stalls", "100"] + more
        app.launch()
    }
    func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// A thing, wall, door, window or room on the plan.
    func part(_ id: String) -> XCUIElement { element("plan-" + id) }
    func tap(at point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }
    func drag(_ from: CGPoint, _ to: CGPoint, holding: TimeInterval = 0.05) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: from.x, dy: from.y)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)), withVelocity: .default, thenHoldForDuration: holding)
    }
    /// There, at rest, and nothing over it. While a screen is still arriving a button can be there without a place yet, and asking then stops the test.
    func canBeTapped(_ button: XCUIElement) -> Bool {
        guard button.exists, case let place = button.frame, !place.isEmpty else { return false }
        pause(0.12)
        return button.exists && button.frame == place && button.isHittable
    }

    func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    func middle(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    func wait(_ what: String, timeout: TimeInterval = 6, until done: () -> Bool) {
        let end = Date().addingTimeInterval(timeout * Self.patience)
        var isDone = done()
        while !isDone, Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            isDone = done()
        }
        XCTAssertTrue(isDone, what)
    }
}
