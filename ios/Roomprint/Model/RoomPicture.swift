import SwiftUI
import os

/// A room as it is first seen in 3D, cut out along its edges, and where on the whole screen it stands.
/// The same picture is on the room's card and, for a moment, in the place of the live 3D
/// room when it opens: that is how the one becomes the other without a jump.
struct RoomPicture: Equatable {
    let image: UIImage
    let box: CGRect

    static func == (a: RoomPicture, b: RoomPicture) -> Bool { a.image === b.image }
}

/// Whether the app is in front. The phone draws nothing in 3D for one that is not.
@MainActor
final class Front {
    static let shared = Front()
    /// How often it has been left so far.
    private(set) var left = 0
    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.left += 1 } }
    }
    /// Waits until it is, and hands back how often it had been left by then.
    func wait() async -> Int {
        while UIApplication.shared.applicationState == .background, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(400)) }
        return left
    }
}

/// Makes these pictures, one at a time and away from the screen, and keeps them.
actor RoomPictures {
    static let shared = RoomPictures()
    /// Those that were wanted last, the newest at the end. Each takes 5 MB: more than these few are read from their files again.
    private struct Shelf {
        private var all: [(key: String, picture: RoomPicture)] = []
        mutating func take(_ key: String) -> RoomPicture? {
            guard let i = all.firstIndex(where: { $0.key == key }) else { return nil }
            all.append(all.remove(at: i))
            return all.last?.picture
        }
        /// In the place of an earlier picture of the same scan, whose key begins the same way.
        mutating func put(_ picture: RoomPicture, _ key: String, _ start: String) {
            all.removeAll { $0.key.hasPrefix(start) }
            all.append((key, picture))
            if all.count > 12 { all.removeFirst() }
        }
    }
    private static let shelf = OSAllocatedUnfairLock(uncheckedState: Shelf())
    /// Something else needs the memory. What is on the screen stays there.
    static func rest() { shelf.withLockUnchecked { $0 = Shelf() } }
    /// The picture if it is at hand this very moment, so that a card has it from the first time it is seen.
    static func atHand(_ scan: Scan, _ size: CGSize) -> RoomPicture? { key(scan, size).flatMap { key in shelf.withLockUnchecked { $0.take(key) } } }

    nonisolated private static var folder: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pictures", isDirectory: true) }

    /// Goes up when rooms are drawn in another way, so pictures from before are made again.
    private static let look = 5
    private static func key(_ scan: Scan, _ size: CGSize) -> String? {
        scan.built.map { scan.id + "@\(look)-\(Int($0.timeIntervalSince1970 * 1000))-\(Int((scan.pictured?.timeIntervalSince1970 ?? 0) * 1000))-\(Int(size.width))x\(Int(size.height))@" }
    }
    /// The picture when it has been made before. Never makes one.
    func kept(of scan: Scan, size: CGSize) -> RoomPicture? {
        guard let key = Self.key(scan, size), size.width > 0 else { return nil }
        if let have = Self.shelf.withLockUnchecked({ $0.take(key) }) { return have }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []
        // The file's name says where on the screen it goes.
        if let name = files.first(where: { $0.hasPrefix(key) }), let image = UIImage(contentsOfFile: Self.folder.appendingPathComponent(name).path) {
            let n = name.dropFirst(key.count).dropLast(4).split(separator: "_").compactMap { Double($0) }
            if n.count == 4 { return keep(RoomPicture(image: image.preparingForDisplay() ?? image, box: CGRect(x: n[0], y: n[1], width: n[2], height: n[3])), key, scan.id + "@") }
        }
        return nil
    }
    /// The picture of a scan as it was last worked out. Nil when the room cannot be drawn.
    func picture(of scan: Scan, size: CGSize, scale: CGFloat) async -> RoomPicture? {
        // What was being drawn when the app was left may have come out black: it is drawn again once the app is back.
        for _ in 0..<4 {
            let before = await Front.shared.wait()
            if let have = kept(of: scan, size: size) { return have }
            guard !Task.isCancelled, let key = Self.key(scan, size), size.width > 0, await Easel.turn(first: !Easel.knows(scan.pictured == nil ? .plain : .real)) else { return nil }
            defer { Easel.over() }
            let made = draw(scan, size: size, scale: scale)
            if await Front.shared.left == before { return made.map { save($0, key, scan.id + "@") } }
        }
        return nil
    }
    private func draw(_ scan: Scan, size: CGSize, scale: CGFloat) -> RoomPicture? {
        guard let whole = (try? RoomModel.of(scan)).flatMap({ Studio.picture(of: $0, size: size, scale: scale) })?.cgImage else { return nil }
        let box = Self.filled(whole, size: size).insetBy(dx: -3, dy: -3).integral.intersection(CGRect(origin: .zero, size: size))
        guard let cut = whole.cropping(to: CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale)),
              // Dots of its own: a cut-out holds on to all of the picture it was cut from, and that is as large as the screen.
              let paper = CGContext(data: nil, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: 0, space: cut.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        paper.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        return paper.makeImage().map { RoomPicture(image: UIImage(cgImage: $0, scale: scale, orientation: .up), box: box) }
    }
    private func save(_ made: RoomPicture, _ key: String, _ start: String) -> RoomPicture {
        let fm = FileManager.default, box = made.box
        try? fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        for old in (try? fm.contentsOfDirectory(atPath: Self.folder.path)) ?? [] where old.hasPrefix(start) { try? fm.removeItem(at: Self.folder.appendingPathComponent(old)) }
        try? made.image.pngData()?.write(to: Self.folder.appendingPathComponent(key + "\(Int(box.minX))_\(Int(box.minY))_\(Int(box.width))_\(Int(box.height)).png"), options: .atomic)
        return keep(RoomPicture(image: made.image.preparingForDisplay() ?? made.image, box: box), key, start)
    }
    private func keep(_ picture: RoomPicture, _ key: String, _ start: String) -> RoomPicture {
        Self.shelf.withLockUnchecked { $0.put(picture, key, start) }
        return picture
    }
    /// The part of a picture with something on it, in points of a screen of this size.
    nonisolated private static func filled(_ image: CGImage, size: CGSize) -> CGRect {
        let w = Int(size.width), h = Int(size.height)          // one dot for each point is close enough
        var dots = [UInt8](repeating: 0, count: w * h)
        let drawn = dots.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return CGRect(origin: .zero, size: size) }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where dots[y * w + x] > 6 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 < x0 ? CGRect(origin: .zero, size: size) : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}
