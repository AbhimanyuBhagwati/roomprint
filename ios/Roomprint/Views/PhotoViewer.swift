import SwiftUI

/// One photo of a scan, as the viewer shows it.
struct PhotoPage: Identifiable, Hashable {
    let url: URL
    var looking: String?          // "toward the top-left of the plan"
    /// Where it was taken from.
    var spot: Spot?
    var id: URL { url }

    /// The place of a photo's camera in the room, and which way it looked: `turn` and `tilt` as `Orbit.Place` has them.
    struct Spot: Hashable {
        var at: SIMD3<Float>
        var turn: Float
        var tilt: Float
        /// Half of what it saw from side to side: metres to one side of the middle, a metre away.
        var across: Float

        init?(_ photo: RoomDoc.Photo) {
            guard photo.unplaced != true, let m = photo.cameraToRoom, m.count == 16, let f = photo.intrinsics, f.count == 4, f[0] > 1, f[1] > 1, let size = photo.imageSize, size.count == 2 else { return nil }
            let back = SIMD3(Float(m[8]), Float(m[9]), Float(m[10])), upright = Int(max(-3600, min(3600, photo.rotation ?? 0)).rounded()) % 180 != 0
            at = SIMD3(Float(m[12]), Float(m[13]), Float(m[14]))
            turn = atan2(back.x, back.z)
            tilt = acos(min(1, max(-1, back.y)))
            across = Float(upright ? size[1] / 2 / f[1] : size[0] / 2 / f[0])
        }
    }
}

extension RoomDoc {
    /// The photos of the scan, or only those that show one thing. The sides of the plan they name are the ones that are seen.
    func pages(in folder: URL, showing id: String? = nil, turned: Bool = false) -> [PhotoPage] {
        photos.filter { photo in id.map { photo.sees?.contains($0) == true } ?? true }
            .map { PhotoPage(url: folder.appendingPathComponent($0.file), looking: $0.looking.map { PlanFrame.words($0, turned: turned) }, spot: PhotoPage.Spot($0)) }
    }
}

extension View {
    /// Opens a photo over the whole screen, with the others a swipe away. It grows out of its small
    /// picture, where there is one (`photoSource`), and goes back into that of the photo that is seen last.
    /// `stand` leads from a photo to the place in the 3D room that it was taken from.
    func photoViewer(_ photo: Binding<URL?>, among pages: [PhotoPage], from small: Namespace.ID? = nil, stand: @escaping (PhotoPage.Spot) -> Void) -> some View {
        fullScreenCover(isPresented: Binding(get: { photo.wrappedValue != nil }, set: { if !$0 { photo.wrappedValue = nil } })) {
            PhotoViewer(pages: pages, first: photo.wrappedValue, small: small, stand: stand).watched("photo")
        }
    }
    /// The small picture that a photo grows out of.
    func photoSource(_ page: PhotoPage, in small: Namespace.ID, corner: CGFloat = 0) -> some View {
        matchedTransitionSource(id: page.url, in: small) { $0.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)) }
    }
    @ViewBuilder fileprivate func growing(from id: URL?, in small: Namespace.ID?) -> some View {
        if let id, let small { navigationTransition(.zoom(sourceID: id, in: small)) } else { self }
    }
}

/// Photos over the whole screen: they zoom, and a swipe goes on to the next.
///
/// The way out stays in its corner whatever happens to the picture. Apple's own viewer hides
/// its buttons after a moment, and then nothing on the screen leads back.
struct PhotoViewer: View {
    let pages: [PhotoPage]
    let small: Namespace.ID?
    let stand: (PhotoPage.Spot) -> Void
    @State private var shown: URL?
    @State private var zoomed = false
    @State private var pulled: CGFloat = 0          // how far the photo has been pulled down, on its way out
    @State private var share: ShareItems?
    @Environment(\.dismiss) private var dismiss

    init(pages: [PhotoPage], first: URL?, small: Namespace.ID? = nil, stand: @escaping (PhotoPage.Spot) -> Void) {
        self.pages = pages
        self.small = small
        self.stand = stand
        _shown = State(initialValue: first ?? pages.first?.url)
    }
    private var index: Int { pages.firstIndex { $0.url == shown } ?? 0 }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { i, page in
                    PhotoFrame(page: page, inFront: page.url == shown, onZoom: { if page.url == shown { zoomed = $0 } }, onPull: small == nil ? pull : nil)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .accessibilityElement()
                        .accessibilityAddTraits(.isImage)
                        .accessibilityLabel(words(i, page))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $shown)
        .scrollDisabled(zoomed)
        .offset(y: pulled)
        .scaleEffect(1 - min(0.12, pulled / 2400))
        .ignoresSafeArea()
        .background(Color.black.opacity(1 - Double(min(0.6, pulled / 500))).ignoresSafeArea())
        .overlay(alignment: .top) {
            HStack {
                FloatingButton(name: "xmark") { Haptics.tap(); dismiss() }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("close-photo")
                Spacer()
                if let shown {
                    FloatingButton(name: "square.and.arrow.up") { share = ShareItems(urls: [shown]) }
                        .accessibilityLabel("Share this photo")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
        .overlay(alignment: .bottom) {
            if pages.indices.contains(index) {
                VStack(spacing: 12) {
                    VStack(spacing: 1) {
                        Text("\(index + 1) of \(pages.count)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.ink)
                        if let looking = pages[index].looking { Text("Looking " + looking).font(.footnote).foregroundStyle(Theme.ink2) }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("photo-words")
                    if let spot = pages[index].spot {
                        GlassButton(title: "Stand here in 3D", icon: "figure.walk") { Haptics.tap(); stand(spot) }
                        .accessibilityIdentifier("stand-here")
                    }
                }
                .padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
        .growing(from: shown, in: small)
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .onChange(of: shown) { zoomed = false }
    }

    private func words(_ i: Int, _ page: PhotoPage) -> String { "Photo \(i + 1) of \(pages.count)" + (page.looking.map { ", looking " + $0 } ?? "") }

    /// Pulled down far or fast enough, it closes; let go before that, it goes back up.
    private func pull(_ far: CGFloat, _ speed: CGFloat, _ over: Bool) {
        if !over { pulled = max(0, far); return }
        if far > 130 || (far > 30 && speed > 900) { dismiss() } else { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pulled = 0 } }
    }
}

/// One page of the viewer: the photo, read off the main thread.
private struct PhotoFrame: View {
    let page: PhotoPage
    let inFront: Bool
    let onZoom: (Bool) -> Void
    /// Nil where the phone itself takes a photo that is pulled down back to its small picture.
    let onPull: ((CGFloat, CGFloat, Bool) -> Void)?
    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        ZStack {
            if let image { ZoomPhoto(image: image, inFront: inFront, onZoom: onZoom, onPull: onPull) }
            else if missing { Label("This photo could not be read.", systemImage: "photo").font(.subheadline).foregroundStyle(Theme.ink2) }
            else { ProgressView().tint(.white) }
        }
        .task(id: page.url) {
            let url = page.url
            let loaded = await Task.detached(priority: .userInitiated) { FileImage.load(url, maxPixel: 2400) }.value
            image = loaded
            missing = loaded == nil
        }
    }
}

private struct ZoomPhoto: UIViewRepresentable {
    let image: UIImage
    let inFront: Bool
    let onZoom: (Bool) -> Void
    let onPull: ((CGFloat, CGFloat, Bool) -> Void)?

    func makeUIView(context: Context) -> ZoomView { ZoomView(image) }
    func updateUIView(_ view: ZoomView, context: Context) {
        view.onZoom = onZoom
        view.onPull = onPull
        // A photo that has been swiped away is whole again when it comes back.
        if !inFront, view.zoomScale != 1 { view.setZoomScale(1, animated: false) }
    }
}

/// A photo that can be pinched, tapped twice for a closer look, moved about, and pulled down to close it.
private final class ZoomView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onZoom: (Bool) -> Void = { _ in }
    var onPull: ((CGFloat, CGFloat, Bool) -> Void)?
    private let picture: UIImageView
    private let puller = UIPanGestureRecognizer()
    private var laid = CGSize.zero
    private var zoomed = false

    init(_ image: UIImage) {
        picture = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
        puller.addTarget(self, action: #selector(pulled))
        puller.maximumNumberOfTouches = 1
        puller.delegate = self
        addGestureRecognizer(puller)
    }
    required init?(coder: NSCoder) { fatalError("ZoomView is made in code") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laid, bounds.width > 0, let image = picture.image, image.size.width > 0 else { return }
        laid = bounds.size
        zoomScale = 1
        let k = min(bounds.width / image.size.width, bounds.height / image.size.height)
        picture.frame = CGRect(x: 0, y: 0, width: image.size.width * k, height: image.size.height * k)
        contentSize = picture.frame.size
        centre()
    }
    private func centre() {
        let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        let now = zoomScale > 1.02
        if now != zoomed { zoomed = now; onZoom(now) }
    }
    @objc private func tappedTwice(_ g: UITapGestureRecognizer) {
        if zoomed { setZoomScale(1, animated: true); return }
        let p = g.location(in: picture), k: CGFloat = 2.8
        zoom(to: CGRect(x: p.x - bounds.width / k / 2, y: p.y - bounds.height / k / 2, width: bounds.width / k, height: bounds.height / k), animated: true)
    }
    @objc private func pulled(_ g: UIPanGestureRecognizer) {
        let far = g.translation(in: window).y
        switch g.state {
        case .changed: onPull?(far, 0, false)
        case .ended: onPull?(far, g.velocity(in: window).y, true)
        case .cancelled, .failed: onPull?(0, 0, true)
        default: break
        }
    }
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === puller else { return super.gestureRecognizerShouldBegin(g) }
        let v = puller.velocity(in: self)
        return onPull != nil && !zoomed && v.y > 0 && v.y > abs(v.x) * 1.3
    }
}
