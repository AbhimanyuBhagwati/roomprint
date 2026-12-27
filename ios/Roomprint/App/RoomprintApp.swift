import SwiftUI
import os

@main
struct RoomprintApp: App {
    @State private var store = ScanStore()

    init() {
        // Metres, unless the phone is set up for feet and inches. The person can switch.
        UserDefaults.standard.register(defaults: ["units": (Locale.current.measurementSystem == .us ? Units.ft : Units.m).rawValue])
        if Launch.arguments.contains("-coldshaders"), let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent((Bundle.main.bundleIdentifier ?? "") + "/com.apple.metal"))
            Easel.forget()
        }
        Crash.listen()
        StallWatch.shared.start()
        if let units = Launch.value("-startin").flatMap(Units.init(rawValue:)) { UserDefaults.standard.set(units.rawValue, forKey: "units") }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let state = Launch.value("-scanui") { ScanPreview(state: state) } else { RootView() }
            }
            .environment(store)
            .tint(Theme.accent)
        }
    }
}

/// Options for scripted runs in the simulator, so each screen can be checked without a hand:
///   -sample                      add the made-up room and open it
///   -freshsample                 the same, after throwing away the one that is there (its tape sizes and designs too)
///   -copies 5                    ... and put so many copies of it beside it, as other rooms (`-freshsample` alone takes them away)
///   -open ID                     open the scan with this id
///   -select ID                   tap this thing, wall, door, window or room on the plan
///   -design Name                 ... and that saved design of it
///   -arrange                     ... and begin to arrange it
///   -zoom 3                      start the plan zoomed in
///   -layers names,sizes,spots,floor    which layers of the plan are on
///   -new                         open it the way a room opens that has just been scanned: the plan draws itself and stands up
///   -fullplan                    open the room as its plan
///   -sizes                       open the measurements
///   -filter backed               ... showing only those (backed, check, tape, rough)
///   -check 'sofa-1 width 208'    ... and type 208 cm in as the sofa's width by tape, and save
///   -reply '{"edits":[]}'        open the "paste an answer" sheet with this text and apply it
///   -scanui working              show the scanner's screen without a camera (scanning, slow, tip, door, window, working, early, stuck, failed, full)
///   -scanshot                    on a phone: open the scanner, save pictures of its screen in Documents/debug, then close it and keep nothing
///   -room3d                      open the room in 3D
///   -inside                      ... and step into it
///   -ar                          ... and go straight on to the camera
///   -arshot                      on a phone: 3D, the camera and back, twice, by itself, with pictures and times in Documents/debug
///   -tour                        3D, the plan and standing in the room, by themselves, with times and memory in Documents/debug
///   -coarse                      3D with half as many samples for each dot, to compare what that costs
///   -fakecamera                  a plain grey picture in the camera's place, where there is no camera (the simulator);
///                                `-fakecamera failed`, `denied` or `looking`: one that does not start, is not allowed, finds no place
///   -stalls 100                  note every wait of the screen longer than this many milliseconds (300 otherwise)
///   -freeze 1.2                  stand still for that many seconds, four seconds after the start, to try the notes out
///   -down sizes                  go down in the middle of this step (sizes, photos, pictures), to try out what the next start makes of it
///   -fail sizes                  this step comes to nothing the first time it is done (sizes, photos)
///   -spoil                       the plan file of the scan that `-open` names breaks off in the middle, as after a full disk
///   -newer                       as if this were a newer build of the app: what went wrong in an older one is tried once more
///   -coldshaders                 forget what the graphics chip has learnt, so everything is drawn as on the first day
///   -units ft                    feet and inches for this run, whatever is chosen in the app (the system reads this one itself)
///   -startin ft                  start in feet and inches, and let the app change it from there
enum Launch {
    static let arguments = ProcessInfo.processInfo.arguments
    static func value(_ name: String) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
    static var wantsSample: Bool { arguments.contains("-sample") || freshSample }
    static var freshSample: Bool { arguments.contains("-freshsample") }
    static var copies: Int { value("-copies").flatMap(Int.init) ?? 0 }
    static var open: String? { value("-open") }
    static var spoils: Bool { arguments.contains("-spoil") }
    static var select: String? { value("-select") }
    static var design: String? { value("-design") }
    static var arrange: Bool { arguments.contains("-arrange") }
    static var zoom: Double? { value("-zoom").flatMap(Double.init) }
    static var layers: Set<String>? { value("-layers").map { Set($0.split(separator: ",").map(String.init)) } }
    static var fullPlan: Bool { arguments.contains("-fullplan") }
    static var filter: String? { value("-filter") }
    @MainActor static var sizesShown = false
    @MainActor static var selectDone = false
    static var wantsSizes: Bool { arguments.contains("-sizes") || check != nil || filter != nil }
    static var check: [String]? { value("-check")?.split(separator: " ").map(String.init) }
    static var reply: String? { value("-reply") }
    static var scanShot: Bool { arguments.contains("-scanshot") }
    static var room3D: Bool { arguments.contains("-room3d") || camera3D || arShot || tour || inside }
    static var inside: Bool { arguments.contains("-inside") }
    @MainActor static var insideDone = false
    static var arShot: Bool { arguments.contains("-arshot") }
    static var tour: Bool { arguments.contains("-tour") }
    static var coarse: Bool { arguments.contains("-coarse") }
    static var camera3D: Bool { arguments.contains("-ar") }
    static var fakeCamera: Bool { arguments.contains("-fakecamera") }
    @MainActor static var room3DShown = false
    static func fails(_ step: String) -> Bool { value("-fail") == step && failed.withLock { was in defer { was = true }; return !was } }
    private static let failed = OSAllocatedUnfairLock(initialState: false)
}
