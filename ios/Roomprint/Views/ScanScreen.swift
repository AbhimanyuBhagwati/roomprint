import SwiftUI

/// The full-screen scanner.
struct ScanScreen: View {
    let onFinish: (URL?) -> Void
    @StateObject private var progress = ScanProgress()

    var body: some View {
        ScanLayout(progress: progress) { ScannerView(progress: progress, onFinish: onFinish) }
    }
}

/// Laid out like a camera: the picture above, everything of Roomprint's in a panel below it.
/// Apple's scanner draws its own guidance over the picture and a small model of the room
/// along the picture's bottom edge, so nothing of ours is ever put on top of it.
struct ScanLayout<Finder: View>: View {
    @ObservedObject var progress: ScanProgress
    @ViewBuilder var finder: Finder

    static var corner: CGFloat { 30 }

    var body: some View {
        VStack(spacing: 0) {
            finder.ignoresSafeArea(edges: .top)
            ScanPanel(progress: progress)
        }
        .background(Color.black.ignoresSafeArea())
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }
}

/// What to do next, what has been recorded, Cancel and Done; afterwards how far the
/// working-out has got. Every state takes the same room, so the picture above keeps its size.
struct ScanPanel: View {
    @ObservedObject var progress: ScanProgress
    @State private var stopping = false

    private var failure: String? { if case .failed(let message) = progress.phase { return message } else { return nil } }

    var body: some View {
        ZStack(alignment: .top) {
            controls.hidden()          // these two hold the panel's height, whichever is shown
            working.hidden()
            if progress.phase == .scanning { controls.transition(.opacity) }
            if progress.phase == .working { working.transition(.opacity) }
            if let failure { failed(failure).transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.3), value: progress.phase)
        .confirmationDialog(progress.slow && progress.walls > 0 ? "Apple's scanner is still busy with this room." : "Stop, and throw this scan away?", isPresented: $stopping, titleVisibility: .visible) {
            if progress.slow, progress.walls > 0 { Button("Use what it has so far") { progress.controller?.settle() } }
            Button("Throw it away", role: .destructive) { progress.controller?.cancel() }
            Button(progress.phase == .scanning ? "Keep scanning" : progress.phase == .working ? "Keep waiting" : "Keep it", role: .cancel) {}
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)          // the picture needs its room too
    }

    // MARK: while scanning

    private var controls: some View {
        VStack(spacing: 14) {
            message
            HStack(spacing: 0) {
                Counter(number: progress.walls, label: progress.walls == 1 ? "wall" : "walls")
                Counter(number: progress.things, label: progress.things == 1 ? "thing" : "things")
                Counter(number: progress.photos, label: progress.photos == 1 ? "photo" : "photos")
                Counter(number: nil, done: progress.ceilingViews > 0, label: "ceiling")
            }

            HStack(spacing: 12) {
                Button { if progress.isBarelyBegun { progress.controller?.cancel() } else { stopping = true } } label: {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                        .frame(width: 56, height: 56).background(Theme.surface2, in: Circle())
                }
                .accessibilityLabel("Cancel the scan")
                .accessibilityIdentifier("cancel-scan")
                // The tap of the phone's motor comes after the scan has stopped: it would shake the last measurements.
                Button { progress.controller?.done(); Haptics.done() } label: {
                    Label("Done", systemImage: "checkmark").font(.headline)
                        .frame(maxWidth: .infinity).frame(height: 56)
                        .foregroundStyle(Theme.onAccent)
                        .background(Theme.accent, in: Capsule())
                }
                .accessibilityIdentifier("done")
            }
            .buttonStyle(CardButtonStyle())
        }
    }

    /// One calm line for what to do. It keeps room for the longest advice, so nothing moves when the words change.
    private var message: some View {
        let look = progress.voice
        return HStack(spacing: 10) {
            Image(systemName: look.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(look.colour)
                .frame(width: 22)
                .contentTransition(.symbolEffect(.replace))
            ZStack(alignment: .leading) {
                Text(ScanProgress.plainHint).hidden()
                Text(progress.hint).foregroundStyle(look == .plain ? Theme.ink2 : Theme.ink).contentTransition(.opacity)
            }
            .font(.subheadline.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(look.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.easeInOut(duration: 0.25), value: progress.hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.hint)
        .accessibilityIdentifier("scan-message")
        .onChange(of: progress.hint) { _, words in
            if progress.voice != .plain { AccessibilityNotification.Announcement(words).post() }
        }
    }

    // MARK: afterwards

    private var working: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Working out the room").font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                if let fraction = progress.fraction {
                    Text("\(Int((fraction * 100).rounded())) %").font(.headline).monospacedDigit().foregroundStyle(Theme.ink).contentTransition(.numericText())
                }
            }
            if let fraction = progress.fraction {
                ProgressView(value: min(1, max(0, fraction))).tint(Theme.accent)
                    .animation(.easeOut(duration: 0.2), value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear).tint(Theme.accent)
            }
            Text(progress.step).font(.subheadline).foregroundStyle(Theme.ink2)
            ZStack(alignment: .topLeading) {
                // It holds the room for either, so the picture above keeps its size.
                Text(progress.early ? "The scanner stopped by itself. What it had seen until then is being kept." : "The photos are lined up with the plan, then the ceiling, the tops of tables and counters and the walls are measured again from the depth points.")
                    .font(.footnote).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    .opacity(progress.slow ? 0 : 1)
                    .accessibilityHidden(progress.slow)
                if progress.slow {
                    HStack(spacing: 12) {
                        Text("This is taking longer than it should.").font(.footnote).foregroundStyle(Theme.ink2)
                        Spacer(minLength: 0)
                        Button("Stop") { stopping = true }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                            .padding(.horizontal, 18).frame(height: 40).background(Theme.surface2, in: Capsule())
                            .accessibilityIdentifier("stop-waiting")
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: progress.slow)
        }
        .padding(.horizontal, 6).padding(.top, 12)
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text(progress.canTryAgain ? "The scan is not saved yet" : "The scan did not finish").foregroundStyle(Theme.ink) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn) }
                .font(.headline)
            Text(message).font(.subheadline).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            Group {
                if progress.canTryAgain {
                    HStack(spacing: 12) {
                        Button { stopping = true } label: { Text("Throw away").foregroundStyle(Theme.ink) }.font(.headline).frame(maxWidth: .infinity).frame(height: 52).background(Theme.surface2, in: Capsule())
                        Button { progress.controller?.tryAgain() } label: { Text("Try again") }.buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("scan-again")
                    }
                } else { Button { progress.controller?.cancel() } label: { Text("Close") }.buttonStyle(PrimaryButtonStyle()) }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2).padding(.top, 12)
    }
}

private extension ScanProgress.Voice {
    var icon: String {
        switch self {
        case .plain: return "figure.walk"
        case .scanner: return "exclamationmark.circle.fill"
        case .tip: return "arrow.up.to.line"
        case .door: return "door.left.hand.closed"
        case .window: return "window.vertical.closed"
        }
    }
    var colour: Color {
        switch self {
        case .plain: return Theme.ink2
        case .scanner: return Theme.warn
        case .tip, .door, .window: return Theme.accent
        }
    }
    var paper: Color {
        switch self {
        case .plain: return .clear
        case .scanner: return Theme.warnSoft
        case .tip, .door, .window: return Theme.accentSoft
        }
    }
}

/// How many of something the scan has made out so far, or whether it has seen it.
private struct Counter: View {
    let number: Int?
    var done = false
    let label: String
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                if let number { Text("\(number)").monospacedDigit().contentTransition(.numericText(value: Double(number))) }
                else {
                    Text("0").hidden()
                    Image(systemName: done ? "checkmark" : "minus").font(.headline.weight(.bold)).foregroundStyle(done ? Theme.accent : Theme.ink3).contentTransition(.symbolEffect(.replace))
                }
            }
            .font(.title2.weight(.semibold))
            .foregroundStyle(number == 0 ? Theme.ink3 : Theme.ink)
            Text(label).font(.caption).foregroundStyle(Theme.ink2).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .animation(Theme.quick, value: number)
        .animation(Theme.quick, value: done)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number.map { "\($0) \(label)" } ?? (done ? "The ceiling has been seen" : "The ceiling has not been seen yet"))
    }
}

private struct ScannerView: UIViewControllerRepresentable {
    let progress: ScanProgress
    let onFinish: (URL?) -> Void

    func makeUIViewController(context: Context) -> ScanViewController { ScanViewController(progress: progress, onFinish: onFinish) }
    func updateUIViewController(_ controller: ScanViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: ScanViewController, coordinator: ()) { controller.letGo() }
}

/// The scanner's screen with a stand-in for the picture, for checking it where there is no
/// camera to scan with (the simulator): `-scanui scanning`, `slow`, `tip`, `door`, `window`, `working`, `early`, `stuck`, `failed` or `full`.
struct ScanPreview: View {
    let state: String
    @StateObject private var progress = ScanProgress()

    var body: some View {
        ScanLayout(progress: progress) {
            LinearGradient(colors: [Color(hex: 0x3A4148), Color(hex: 0x1C2024), Color(hex: 0x4A4238)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: ScanLayout<EmptyView>.corner, bottomTrailingRadius: ScanLayout<EmptyView>.corner, style: .continuous))
                .accessibilityElement()
                .accessibilityLabel("The camera's picture")
                .accessibilityIdentifier("viewfinder")
        }
        .onAppear {
            progress.walls = 4
            progress.things = 12
            progress.photos = 42
            progress.ceilingViews = 3
            switch state {
            case "working": progress.phase = .working; progress.fraction = 0.58; progress.step = "Measuring from the depth points"
            case "stuck": progress.phase = .working; progress.slow = true
            case "failed": progress.phase = .failed("The room was too dark to follow. Turn on more light and scan again.")
            case "full": progress.canTryAgain = true; progress.phase = .failed("The scan is complete, but it could not be written down. There is not enough space on this iPhone.")
            case "early": progress.early = true; progress.phase = .working; progress.fraction = 0.21; progress.step = "Lining the photos up"
            case "slow": progress.say("Slow down. Quick turns make the sizes less exact.", .scanner)
            case "tip": progress.ceilingViews = 0; progress.say(ScanProgress.ceilingTip, .tip)
            case "door": progress.say(DoorSight.Tip(isWindow: false, side: .left, tooNear: false).words, .door)
            case "window": progress.say(DoorSight.Tip(isWindow: true, side: .right, tooNear: false).words, .window)
            default: break
            }
        }
    }
}
