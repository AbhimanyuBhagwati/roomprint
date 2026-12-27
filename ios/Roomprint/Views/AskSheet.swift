import SwiftUI

/// Redesigning with any AI: say what is wanted, hand the room over, bring the answer back.
///
/// The answer is a list of changes in words the shared logic reads. What it does to the room is
/// shown before anything is kept, and the scan itself is never changed.
struct AskSheet: View {
    @Bindable var session: RoomSession
    @AppStorage("units") private var units = Units.m
    @Environment(\.dismiss) private var dismiss
    @State private var wish = ""
    @State private var copied = false
    @State private var share: ShareItems?
    @State private var result: DesignResult?
    /// How many answers have been read so far.
    @State private var answers = 0
    @State private var problem: String?
    @State private var working: Task<Void, Never>?
    @FocusState private var writing: Bool

    private static let ideas = ["Make it feel bigger", "Add a place to work", "Better for having friends over", "Warmer and cosier", "Easier to walk through", "More storage"]

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        ask
                        answer
                        if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.bad).accessibilityIdentifier("ask-problem") }
                        if let result { outcome(result).id("outcome").transition(.opacity.combined(with: .offset(y: 20))) }
                    }
                    .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
                // Once the answer has its place on the page, the page goes to it. Every new answer counts,
                // also one with the name of the last.
                .onChange(of: answers) {
                    Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        withAnimation(Theme.move) { scroll.scrollTo("outcome", anchor: .top) }
                    }
                }
            }
            .background(Theme.page)
            .navigationTitle("Ask an AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.ink) }.accessibilityLabel("Close").accessibilityIdentifier("close-sheet") }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .safeAreaBar(edge: .bottom) {
                if let result {
                    Button("Keep this design") { keep(result) }
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.horizontal, 18).padding(.bottom, 8)
                        .accessibilityIdentifier("keep")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .watched("ask")
        .onAppear { if let reply = Launch.reply { apply(reply) } }
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(1, "Say what you would like")
            TextField("A reading corner by the window…", text: $wish, axis: .vertical)
                .lineLimit(2...5)
                .focused($writing)
                .foregroundStyle(Theme.ink)
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(writing ? Theme.accent : Theme.hairline, lineWidth: writing ? 1.2 : 0.5))
                .onChange(of: wish) { copied = false }
                .accessibilityIdentifier("wish")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.ideas, id: \.self) { idea in
                        Button { Haptics.pick(); withAnimation(Theme.quick) { wish = wish == idea ? "" : idea }; writing = false } label: {
                            Text(idea).font(.footnote.weight(.medium)).foregroundStyle(wish == idea ? Theme.onAccent : Theme.ink)
                                .padding(.horizontal, 13).padding(.vertical, 9)
                                .background(wish == idea ? Theme.accent : Theme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: wish == idea ? 0 : 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
            .padding(.horizontal, -18)
            heading(2, "Hand your room to any AI").padding(.top, 14)
            HStack(spacing: 10) {
                Button { copy() } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace)) }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("copy")
                Button { send() } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("send")
            }
            Text("Copy puts the whole room in words and numbers on the clipboard, to paste into Claude, ChatGPT, Gemini or any other AI. Share adds the plan and photos.")
                .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(3, "Bring its answer back")
            PasteControl { apply($0) }
                .frame(maxWidth: .infinity).frame(height: 54)
                .overlay(alignment: .trailing) { if working != nil { ProgressView().padding(.trailing, 20) } }
            Text("Copy the AI's whole answer, then tap Paste. You see what it does to your room before you keep it.")
                .font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func outcome(_ result: DesignResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PlanThumb(scene: result.scene).frame(height: 250)
            VStack(alignment: .leading, spacing: 10) {
                Text(result.name).font(.headline).foregroundStyle(Theme.ink).accessibilityIdentifier("outcome-name")
                // An answer may hold the same change twice, so the lines go by their place.
                ForEach(Array(result.log.enumerated()), id: \.offset) { _, line in
                    Mark(icon: line.ok ? "checkmark.circle.fill" : "xmark.circle.fill", tint: line.ok ? Theme.good : Theme.bad, text: line.text(units))
                }
                ForEach(result.warnings) { Mark(icon: "exclamationmark.triangle.fill", tint: Theme.warn, text: $0.text(units)) }
                if let notes = result.notes { Text(notes).font(.footnote).foregroundStyle(Theme.ink2).padding(.top, 2) }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
    private func heading(_ n: Int, _ words: String) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(Theme.accent).frame(width: 25, height: 25).background(Theme.accentSoft, in: Circle())
            Text(words).font(.headline).foregroundStyle(Theme.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: What the buttons do

    /// The wish, then the room as it is looked at now, with how to answer.
    private func text() -> String {
        let wanted = wish.trimmingCharacters(in: .whitespacesAndNewlines), brief = session.result?.brief ?? ScanStore.brief(of: session.scan)
        return wanted.isEmpty ? brief : "What I would like for this room: \(wanted)\n\n\(brief)"
    }
    private func copy() {
        writing = false
        UIPasteboard.general.string = text()
        Haptics.done()
        withAnimation(Theme.quick) { copied = true }
    }
    private func send() {
        writing = false
        Haptics.tap()
        let words = text(), scan = session.scan, changed = session.result != nil, drawn = session.result?.planJSON, newFloor = session.shownScene?.floor.contains { $0.own } == true
        Task {
            let files = await Task.detached(priority: .userInitiated) { () -> [URL] in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ask", isDirectory: true), file = folder.appendingPathComponent("ROOM.md")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // The plan that lies in the scan's folder is of the room as scanned; a design takes its own along instead.
                var words = words, files = ScanStore.filesForAI(of: scan).filter { $0.lastPathComponent != "ROOM.md" && !(changed && $0.lastPathComponent == "floorplan.png") }
                if changed, let drawn, let plan = try? JSONDecoder().decode(Plan.self, from: drawn) {
                    let own = folder.appendingPathComponent("floorplan.png")
                    if (try? PlanRenderer.image(plan).pngData()?.write(to: own, options: .atomic)) != nil { files.insert(own, at: 0) }
                }
                if !newFloor, let floor = RoomSurfaces(scan.folder, files: true)?.floor, let picture = floor.picture as? URL {
                    let copy = folder.appendingPathComponent("floor-from-above.jpg")
                    try? FileManager.default.removeItem(at: copy)
                    if (try? FileManager.default.copyItem(at: picture, to: copy)) != nil {
                        files.insert(copy, at: min(1, files.count))
                        words += String(format: "\n\n## The real floor\n\nfloor-from-above.jpg is the floor as it looks from straight above, put together from the photos: rugs, tiles and wood are where they lie. "
                            + "The furniture is taken away, and what no photo shows is filled in to match. Its top left corner is at (%.2f, %.2f) on the plan, and it is %.2f m wide (x) and %.2f m deep (z).\n", floor.at.x, floor.at.y, floor.size.x, floor.size.y)
                    }
                }
                try? Data(words.utf8).write(to: file, options: .atomic)
                return [file] + files
            }.value
            share = ShareItems(urls: files)
        }
    }
    /// Works the answer out away from the screen. Asked again meanwhile, only the last one counts.
    private func apply(_ reply: String) {
        // The AI was told about the version that is looked at, so its changes go on top of that one's.
        let scan = session.scan, earlier = session.result?.editsJSON
        working?.cancel()
        working = Task {
            let answer = await Task.detached(priority: .userInitiated) { ScanStore.apply(reply: reply, to: scan, over: earlier) }.value
            guard !Task.isCancelled else { return }
            working = nil
            switch answer {
            case .success(let design): Haptics.done(); withAnimation(Theme.move) { result = design; problem = nil; answers += 1 }
            case .failure(let failure): Haptics.problem(); withAnimation(Theme.quick) { result = nil; problem = failure.errorDescription }
            }
        }
    }
    private func keep(_ result: DesignResult) {
        let scan = session.scan, session = session
        Haptics.done()
        dismiss()
        Task {
            let name = await Task.detached(priority: .userInitiated) { ScanStore.save(result, for: scan) }.value
            session.refreshDesigns()
            // The sheet goes down first; then the furniture moves over to its new places.
            try? await Task.sleep(for: .milliseconds(450))
            if let name { await session.choose(name) } else { session.notice = "The design could not be saved." }
        }
    }
}

/// The system's own paste button. One tap and no question about it, and the screen does not
/// stand still until the text is there, which takes a while when it was copied on a Mac.
private struct PasteControl: UIViewRepresentable {
    let onPaste: (String) -> Void

    final class Receiver: UIResponder {
        var onPaste: (String) -> Void = { _ in }
        override init() {
            super.init()
            pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        }
        override func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] text, _ in
                guard let text = text as? NSString as String? else { return }
                DispatchQueue.main.async { self?.onPaste(text) }
            }
        }
    }
    func makeCoordinator() -> Receiver { Receiver() }
    func makeUIView(context: Context) -> UIPasteControl {
        let look = UIPasteControl.Configuration()
        look.displayMode = .iconAndLabel
        look.cornerStyle = .capsule
        look.baseBackgroundColor = UIColor(Theme.accentSoft)
        look.baseForegroundColor = UIColor(Theme.accent)
        let control = UIPasteControl(configuration: look)
        control.target = context.coordinator
        control.accessibilityIdentifier = "paste"
        return control
    }
    func updateUIView(_ control: UIPasteControl, context: Context) { context.coordinator.onPaste = onPaste }
    func sizeThatFits(_ size: ProposedViewSize, uiView: UIPasteControl, context: Context) -> CGSize? {
        CGSize(width: size.width ?? 150, height: size.height ?? 54)
    }
}

/// One line of what an answer did to the room: a coloured mark, then the words in plain ink.
struct Mark: View {
    let icon: String
    let tint: Color
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.footnote).foregroundStyle(tint).frame(width: 16)
            Text(text).font(.footnote).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}
