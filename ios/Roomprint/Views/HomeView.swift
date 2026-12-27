import RoomPlan
import SwiftUI

/// The list of rooms, and over it the one that is open.
struct RootView: View {
    @State private var door = Door()

    var body: some View {
        ZStack {
            // How large a room will be seen, for its picture on the card.
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { door.screen = $0 }.ignoresSafeArea().accessibilityHidden(true)
            HomeView(door: door)
                // The list steps back behind the room that comes forward.
                .overlay { Theme.page.opacity(door.open * 0.8).ignoresSafeArea().allowsHitTesting(false) }
            if let session = door.session {
                RoomScreen(session: session, door: door).id(ObjectIdentifier(session))
            }
        }
    }
}

/// Keeps VoiceOver and the like out of the title and the bar at the top of the list while a room
/// lies over it. Those are UIKit's own, and SwiftUI's way of saying this does not get through to them.
private struct TitleOutOfReach: UIViewRepresentable {
    let on: Bool
    func makeUIView(context: Context) -> Finder { Finder() }
    func updateUIView(_ view: Finder, context: Context) { view.on = on }

    final class Finder: UIView {
        var on = false { didSet { tell() } }
        override func didMoveToWindow() { super.didMoveToWindow(); tell() }
        private func tell() {
            var next: UIResponder? = self
            while let at = next, !(at is UINavigationController) { next = at.next }
            guard let list = next as? UINavigationController else { return }
            list.navigationBar.accessibilityElementsHidden = on
            scroller(in: list.view)?.accessibilityElementsHidden = on      // the large title lies in it
        }
        private func scroller(in view: UIView) -> UIScrollView? {
            for part in view.subviews { if let found = part as? UIScrollView ?? scroller(in: part) { return found } }
            return nil
        }
    }
}

struct HomeView: View {
    let door: Door
    @Environment(ScanStore.self) private var store
    @AppStorage("units") private var units = Units.m
    @State private var scanning = false
    @State private var renaming: Scan?
    @State private var deleting: Scan?
    @State private var adding = false
    @State private var fresh: Scan?          // just scanned: it opens when the scanner has gone down
    @State private var notice: String?
    @State private var ready = false         // the first cards have their pictures
    private let canScan = RoomCaptureSession.isSupported
    /// A room lies over the list.
    private var behind: Bool { door.session != nil }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    if !store.loaded || !ready { Color.clear.frame(height: 1) } else if store.scans.isEmpty { empty } else {
                        LazyVStack(spacing: 18) {
                            ForEach(store.scans) { scan in
                                ListedCard(scan: scan, units: units, door: door, rename: { renaming = scan }, delete: { deleting = scan })
                                    .equatable()
                                    .id(scan.id)
                                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                    }
                }
                // The card of the room that is open is in view when the room goes back to it.
                .onChange(of: door.session?.id) { _, id in
                    guard let id, door.from == nil else { return }
                    Task { try? await Task.sleep(for: .milliseconds(700)); scroll.scrollTo(id, anchor: .center) }
                }
            }
            .accessibilityHidden(behind)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(Theme.page)
            .background(TitleOutOfReach(on: behind))
            .navigationTitle("Roomprint")
            .watched("list")
            .safeAreaBar(edge: .bottom) {
                // Under a room that covers everything there is no button to come upon.
                if door.covers { Color.clear.frame(height: 72) } else { bottomBar.accessibilityHidden(behind) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ListMenu(sample: canScan ? { addSample() } : nil).equatable()
                }
            }
        }
        .toast($notice, 108)
        .onChange(of: scanning) { store.hold(.camera, scanning) }
        .fullScreenCover(isPresented: $scanning, onDismiss: { if let fresh { self.fresh = nil; door.enter(fresh, store: store, fresh: true) } }) {
            ScanScreen { folder in
                guard let folder else { scanning = false; return }
                Task {
                    await store.reload()
                    fresh = store.scan(folder.lastPathComponent)
                    scanning = false
                }
            }
            .watched("scanner")
        }
        .renaming(Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), from: renaming?.name ?? "") { [renaming] name in
            if let scan = renaming { Task { await store.rename(scan, to: name) } }
        }
        .confirmationDialog("Delete this scan and its photos from the phone?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete scan", role: .destructive) { if let scan = deleting { withAnimation(Theme.move) { store.delete(scan) } } }
        }
        .task {
            Task.detached(priority: .userInitiated) { Core.screen.warm() }
            let rescued = await Task.detached(priority: .userInitiated) { ScanStore.rescue() }.value
            await store.reload()
            // The list comes up with its pictures and not a moment before them. Reading the few that are seen first takes some hundredths of a second.
            for scan in store.scans.prefix(3) { _ = await RoomPictures.shared.kept(of: scan, size: door.screen) }
            ready = true
            if rescued > 0 { notice = rescued == 1 ? "A scan that had been broken off was kept" : "\(rescued) scans that had been broken off were kept" }
            store.refreshStale()
            Task.detached(priority: .utility) { ScanStore.sweep() }
            Task.detached(priority: .utility) { await Studio.learn() }
            guard door.session == nil else { return }
            if Launch.scanShot { scanning = true; return }
            if Launch.freshSample { await store.removeSample() }
            if Launch.wantsSample, let scan = await store.addSample() { door.enter(scan, store: store, fresh: Launch.arguments.contains("-new")) }
            else if let id = Launch.open, let scan = store.scan(id) {
                if Launch.spoils, let whole = try? Data(contentsOf: scan.drawingURL) { try? whole.prefix(900).write(to: scan.drawingURL) }
                door.enter(scan, store: store)
            }
        }
    }

    private func addSample() {
        guard !adding else { return }
        adding = true
        Task {
            let had = store.scan(ScanStore.sampleID) != nil
            if let scan = await store.addSample() { door.enter(scan, store: store, fresh: !had) }
            adding = false
        }
    }

    // MARK: Nothing scanned yet

    private var empty: some View {
        VStack(spacing: 30) {
            FirstPlan().frame(height: 270).padding(.top, 10)
            VStack(spacing: 10) {
                Text("Your room, measured").font(.title.weight(.semibold)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                Text("Walk round it once with the phone. You get a plan with sizes, the room in 3D to rearrange, and a description any AI can use.")
                    .font(.body).multilineTextAlignment(.center).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 32)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if canScan {
                GlassButton(title: "Scan a room", icon: "viewfinder", strong: true, large: true, height: 56) { Haptics.tap(); scanning = true }
                .accessibilityIdentifier("scan")
            } else {
                if store.loaded, store.scans.isEmpty {
                    Text("This device has no LiDAR sensor, so it cannot scan. Everything else can be tried with a made-up room.")
                        .font(.footnote).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).padding(.horizontal, 28)
                }
                GlassButton(title: adding ? "Opening…" : "Open the sample room", icon: "square.dashed", strong: true, large: true, height: 56) { addSample() }
                .disabled(adding)
                .accessibilityIdentifier("sample")
            }
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// A small plan that draws itself, over and over: what the app does, before there is anything of one's own to see.
private struct FirstPlan: View {
    @State private var scene: PlanScene?
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack { if let scene { PlanThumb(scene: scene, margin: 14, drawn: drawn).transition(.opacity) } }
            .frame(maxWidth: .infinity)
            .task {
                let made = await Task.detached(priority: .userInitiated) { () -> PlanScene? in
                    guard let url = Bundle.main.url(forResource: "sample-raw", withExtension: "json"), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                    return (try? Core.shared.files(rawJSON: text, alignment: nil, lidar: nil, tape: "{}"))?["drawing.json"].flatMap { $0 as? String }.flatMap { try? JSONDecoder().decode(Drawing.self, from: Data($0.utf8)) }.map(PlanScene.init)
                }.value
                scene = made
                guard !still else { drawn = 1; return }
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.easeInOut(duration: 2.4)) { drawn = 1 }
            }
            .accessibilityHidden(true)
    }
}

/// A card sinks a little under the finger.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
    }
}

/// The list's own menu, by itself, so it stays open and takes the tap whatever the list under it does.
private struct ListMenu: View, Equatable {
    let sample: (() -> Void)?
    @AppStorage("units") private var units = Units.m
    nonisolated static func == (a: Self, b: Self) -> Bool { MainActor.assumeIsolated { (a.sample == nil) == (b.sample == nil) } }
    var body: some View {
        Menu {
            Picker("Units", selection: $units) { ForEach(Units.allCases) { Text($0.name).tag($0) } }
            if let sample { Button(action: sample) { Label("Add the sample room", systemImage: "square.dashed") } }
        } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.ink) }
        .accessibilityLabel("More")
    }
}

/// A card with its menu. It changes only when the scan does, so the menu stays open and takes the tap whatever else goes on.
private struct ListedCard: View, Equatable {
    let scan: Scan
    let units: Units
    let door: Door
    let rename: () -> Void
    let delete: () -> Void
    nonisolated static func == (a: Self, b: Self) -> Bool { MainActor.assumeIsolated { a.scan == b.scan && a.units == b.units && a.door === b.door } }
    var body: some View {
        ScanCard(scan: scan, units: units, door: door)
            .contextMenu {
                Button(action: rename) { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive, action: delete) { Label("Delete scan", systemImage: "trash") }
            }
    }
}

/// One room on the list: how it looks, what it is called, and how large it is. A tap makes the
/// picture grow until it is the room itself.
struct ScanCard: View {
    let scan: Scan
    let units: Units
    let door: Door
    @Environment(ScanStore.self) private var store
    @State private var picture: RoomPicture?
    @State private var scene: PlanScene?          // until there is a picture
    @Environment(\.displayScale) private var scale
    @Environment(\.dynamicTypeSize) private var text
    static let height: CGFloat = 236

    var body: some View {
        let shown = picture ?? RoomPictures.atHand(scan, door.screen)
        Button { Haptics.tap(); door.enter(scan, store: store, picture: shown) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    if let shown { CardPicture(picture: shown).transition(.opacity) }
                    else if let scene { PlanThumb(scene: scene, margin: 22).transition(.opacity) }
                }
                .frame(height: Self.height)
                .frame(maxWidth: .infinity)
                .clipped()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { door.frames[scan.id] = $0 }
                VStack(alignment: .leading, spacing: 4) {
                    let large = text.isAccessibilitySize, area = scan.floorArea > 0 ? units.area(scan.floorArea) : nil
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(scan.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(large ? 2 : 1).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if let area, !large { Text(area).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2).lineLimit(1) }
                    }
                    CardFoot(scan: scan, area: large ? area : nil, lines: large ? 2 : 1)
                }
                .padding(.horizontal, 18).padding(.top, 2).padding(.bottom, 17)
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityIdentifier("scan-" + scan.id)
        .task(id: Wanted(built: scan.built, pictured: scan.pictured, screen: door.screen)) { await load() }
        // Out of sight, a card holds on to nothing: there may be many.
        .onDisappear { door.frames[scan.id] = nil; picture = nil; scene = nil }
    }

    private struct Wanted: Equatable { var built: Date?; var pictured: Date?; var screen: CGSize }
    private func load() async {
        let scan = scan, size = door.screen
        guard size.width > 0 else { return }
        if picture == nil, scene == nil {
            // A picture that is there already comes at once, without the plan flashing up before it.
            if let kept = await RoomPictures.shared.kept(of: scan, size: size) { picture = kept; return }
            let plan = await Task.detached(priority: .userInitiated) { ScanStore.scene(of: scan) }.value
            withAnimation(.easeOut(duration: 0.2)) { scene = plan }
        }
        guard let made = await RoomPictures.shared.picture(of: scan, size: size, scale: scale), !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.35)) { picture = made }
    }
}

/// What a card says under the name: how far the work on it has got, or else what is in the room. By itself, so the card stays as it is while that work goes on.
private struct CardFoot: View {
    let scan: Scan
    let area: String?
    let lines: Int
    @Environment(ScanStore.self) private var store
    var body: some View {
        let work = store.working[scan.id]
        if let work, lines > 1 { WorkLine(work: work).padding(.top, 4) } else {
            // The words about the work stand where those about the room do, with the bar in the margin beneath: the card
            // keeps its height, and those below it stay where they are.
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    if let area { Text(area).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2) }
                    Text(line).font(.subheadline).foregroundStyle(Theme.ink3).lineLimit(lines).multilineTextAlignment(.leading)
                }
                .opacity(work == nil ? 1 : 0)
                .accessibilityHidden(work != nil)
                if let work { Text(work.words).font(.footnote).monospacedDigit().foregroundStyle(Theme.ink2).lineLimit(1).minimumScaleFactor(0.8).transition(.identity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { if let work { WorkBar(fraction: work.fraction).offset(y: 10).transition(.opacity) } }
            .animation(work == nil ? .easeOut(duration: 0.25) : nil, value: work == nil)
        }
    }
    private var line: String {
        var parts = [scan.things == 1 ? "1 thing" : "\(scan.things) things"]
        if let date = scan.date {
            let day = Date.FormatStyle.dateTime.day().month(.wide)
            parts.append(date.formatted(Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? day : day.year()))
        }
        return parts.joined(separator: " · ")
    }
}

/// The room's picture, as large as the card has room for. It lies where the opening room begins.
private struct CardPicture: View {
    let picture: RoomPicture
    var body: some View {
        GeometryReader { geo in
            let k = RoomPicture.fit(picture.box.size, in: geo.size)
            Image(uiImage: picture.image).resizable().interpolation(.high)
                .frame(width: picture.box.width * k, height: picture.box.height * k)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .accessibilityHidden(true)
    }
}

/// How far a scan that is being worked out again has got.
struct WorkLine: View {
    let work: ScanStore.Work
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WorkBar(fraction: work.fraction)
            // They change at once: one number shining through another cannot be read.
            Text(work.words).font(.footnote).monospacedDigit().foregroundStyle(Theme.ink2)
        }
    }
}
private struct WorkBar: View {
    let fraction: Double
    var body: some View { ProgressView(value: min(1, max(0, fraction))).tint(Theme.accent).animation(.easeOut(duration: 0.2), value: fraction) }
}

/// A picture from a file, read and made small off the main thread.
struct FileImage: View {
    let url: URL
    var maxPixel: CGFloat = 1400
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.surface2
            if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
        }
        .task(id: url) {
            let url = url, maxPixel = maxPixel
            let loaded = await Task.detached(priority: .utility) { Self.load(url, maxPixel: maxPixel) }.value
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
        }
    }

    nonisolated static func load(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
