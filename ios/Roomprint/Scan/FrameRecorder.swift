import ARKit
import CoreImage
import Foundation

/// Keeps photos, camera positions and depth maps while Apple's scanner runs.
///
/// The scanner's own result is boxes and walls. Colours, materials, rugs and small things
/// are only in the camera pictures, and the per-pixel distances are only in the depth
/// maps, so both are saved next to the camera's position for each kept frame. A frame is
/// kept when no earlier one was taken from about the same place in about the same direction,
/// so going back over a room adds little and a whole home fits, and at a moment when the phone
/// is not turning fast (`Steady`). A door or a window that is seen from the front gets a few more,
/// because it is measured in them (`DoorSight`).
final class FrameRecorder {
    let folder: URL
    private(set) var photoCount = 0
    private(set) var depthCount = 0
    private(set) var sawDepth = false
    /// The ceiling's height is measured from the photos that take it in.
    private var ceiling = CeilingTip()
    var ceilingPhotos: Int { ceiling.seen }

    /// Which doors and windows still have to be looked at from the front.
    private var sight = DoorSight()
    private var newest: (camera: DoorSight.Camera, time: TimeInterval)?

    private var entries: [(index: Int, entry: [String: Any])] = []
    private var failed = Set<Int>()
    private var kept: [simd_float4x4] = []
    private var steady = Steady()
    private var previous: (pose: simd_float4x4, time: TimeInterval)?
    private var lastTime: TimeInterval = 0
    private var firstTime: TimeInterval?
    private var waiting = 0
    private let queue = DispatchQueue(label: "app.roomprint.frames", qos: .userInitiated)
    private let imageContext = CIContext(options: [.useSoftwareRenderer: false])
    private let limit = 600
    private let longSide: CGFloat = 1440

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("depth"), withIntermediateDirectories: true)
    }

    /// Call on the main thread, about ten times a second, with the session's newest frame.
    func consider(_ frame: ARFrame) {
        let depth = frame.sceneDepth ?? frame.smoothedSceneDepth
        if depth != nil { sawDepth = true }
        guard photoCount < limit, waiting < 3, case .normal = frame.camera.trackingState else { return }
        let pose = frame.camera.transform
        // How fast the phone is turning, any way round, from the frame before this one.
        guard let before = previous, frame.timestamp > before.time else { previous = (pose, frame.timestamp); return }
        previous = (pose, frame.timestamp)
        let turning = Self.turn(before.pose, pose) * 180 / .pi / Float(frame.timestamp - before.time)
        let k = frame.camera.intrinsics, size = frame.camera.imageResolution
        let camera = DoorSight.Camera(pose: pose, focal: SIMD2(k.columns.0.x, k.columns.1.y), centre: SIMD2(k.columns.2.x, k.columns.2.y), size: SIMD2(Float(size.width), Float(size.height)))
        newest = (camera, frame.timestamp)
        let forDoor = frame.timestamp - lastTime > 0.6 && sight.wants(camera)
        guard steady.take(due: forDoor || isNewView(pose, at: frame.timestamp), turning: turning, now: frame.timestamp) else { return }
        sight.took(camera)
        // Does this photo take in the ceiling? The depth map itself is asked. Without one, a camera
        // tilted more than about 25 degrees above level is taken to (it looks along its own -z).
        ceiling.took(ceiling: depth.map { Self.seesCeiling($0, camera: frame.camera) } ?? (-pose.columns.2.y > 0.42), walked: kept.last.map { simd_distance($0.columns.3, pose.columns.3) } ?? 0)
        kept.append(pose)
        lastTime = frame.timestamp
        if firstTime == nil { firstTime = frame.timestamp }
        photoCount += 1
        let index = photoCount
        let name = String(format: "%03d", index)

        var entry: [String: Any] = [
            "file": "photos/\(name).jpg",
            "transform": RawExport.floats(pose),
            "intrinsics": [Double(k.columns.0.x), Double(k.columns.1.y), Double(k.columns.2.x), Double(k.columns.2.y)],
            "imageSize": [Double(size.width), Double(size.height)],
            "rotation": 90,                    // the app is upright only; the sensor image is turned to match
            "turning": (Double(turning) * 10).rounded() / 10,
            "time": frame.timestamp - (firstTime ?? frame.timestamp)
        ]
        var depthData: Data?
        var confidenceData: Data?
        if let depth {
            let map = depth.depthMap
            depthData = Self.bytes(of: map, bytesPerPixel: 4)
            var info: [String: Any] = ["file": "depth/\(name).f32", "size": [CVPixelBufferGetWidth(map), CVPixelBufferGetHeight(map)]]
            if let confidence = depth.confidenceMap {
                confidenceData = Self.bytes(of: confidence, bytesPerPixel: 1)
                info["confidenceFile"] = "depth/\(name).u8"
            }
            entry["depth"] = info
            depthCount += 1
        }
        entries.append((index, entry))

        // The picture is turned upright and written off the main thread. Holding the pixel
        // buffer keeps one camera frame alive until then, which is why `waiting` is capped.
        let image = CIImage(cvPixelBuffer: frame.capturedImage)
        let folder = self.folder
        waiting += 1
        queue.async { [weak self] in
            guard let self else { return }
            let scale = min(1, self.longSide / max(image.extent.width, image.extent.height))
            let upright = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).oriented(.right)
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            var ok = false
            if let jpeg = self.imageContext.jpegRepresentation(of: upright, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [quality: 0.8]) {
                ok = (try? jpeg.write(to: folder.appendingPathComponent("photos/\(name).jpg"))) != nil
            }
            if let depthData { try? depthData.write(to: folder.appendingPathComponent("depth/\(name).f32")) }
            if let confidenceData { try? confidenceData.write(to: folder.appendingPathComponent("depth/\(name).u8")) }
            DispatchQueue.main.async {
                self.waiting -= 1
                if !ok { self.failed.insert(index) }
            }
        }
    }

    /// The doors, windows and walls the scanner has made out by now.
    func learn(_ doors: [DoorSight.Door], _ walls: [DoorSight.Wall]) {
        if let newest { sight.learn(doors, walls, now: newest.time) }
    }
    /// Time for a look up at the ceiling. Ask only when the answer is shown, as with the doors.
    func wantsCeiling() -> Bool {
        guard sawDepth, photoCount < limit, let newest else { return false }
        return ceiling.wanted(photos: photoCount, now: newest.time)
    }
    /// A door or a window near by that somebody should stand in front of. Ask only when the answer is shown: it keeps count of how long.
    func doorTip() -> DoorSight.Tip? {
        guard photoCount >= 10, photoCount < limit, let newest else { return nil }
        return sight.tip(newest.camera, now: newest.time)
    }

    /// Whether no kept photo was taken from about here in about this direction.
    private func isNewView(_ pose: simd_float4x4, at time: TimeInterval) -> Bool {
        guard let last = kept.last else { return true }
        guard time - lastTime > 0.4 else { return false }
        // The first 300 may be close together; after that only clearly new views count.
        let near: Float = kept.count < 300 ? 0.35 : 0.6, turn: Float = kept.count < 300 ? 0.35 : 0.55
        guard simd_distance(last.columns.3, pose.columns.3) > near || Self.angle(last, pose) > turn else { return false }
        return !kept.contains { simd_distance($0.columns.3, pose.columns.3) < near && Self.angle($0, pose) < turn }
    }

    /// The list as it stands now. The newest one or two pictures may still be on their way to the disk.
    var soFar: [[String: Any]] { entries.filter { !failed.contains($0.index) }.map(\.entry) }

    /// Waits for the last pictures to be written, then hands back the list for raw.json.
    func finish(_ done: @escaping ([[String: Any]]) -> Void) {
        queue.async {
            DispatchQueue.main.async {
                done(self.soFar)
            }
        }
    }

    /// Whether this frame's depth map takes in the ceiling (see `CeilingSight`).
    private static func seesCeiling(_ depth: ARDepthData, camera: ARCamera) -> Bool {
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return false }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return false }
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map), rowBytes = CVPixelBufferGetBytesPerRow(map)
        guard rowBytes >= width * 4 else { return false }
        // How sure the sensor is of each distance, when it says and the two maps are the same size.
        var sure: ((Int, Int) -> UInt8)?
        let confidence = depth.confidenceMap
        if let confidence { CVPixelBufferLockBaseAddress(confidence, .readOnly) }
        defer { if let confidence { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) } }
        if let confidence, let marks = CVPixelBufferGetBaseAddress(confidence),
           CVPixelBufferGetWidth(confidence) == width, CVPixelBufferGetHeight(confidence) == height {
            let markRow = CVPixelBufferGetBytesPerRow(confidence)
            sure = { u, v in marks.load(fromByteOffset: v * markRow + u, as: UInt8.self) }
        }
        let k = camera.intrinsics, size = camera.imageResolution
        let sx = Float(size.width) / Float(width), sy = Float(size.height) / Float(height)
        return CeilingSight.sees(width: width, height: height,
                                 focal: SIMD2(k.columns.0.x / sx, k.columns.1.y / sy), centre: SIMD2(k.columns.2.x / sx, k.columns.2.y / sy),
                                 pose: camera.transform,
                                 depth: { u, v in base.load(fromByteOffset: v * rowBytes + u * 4, as: Float32.self) }, confidence: sure)
    }

    /// The angle between the directions two camera poses look in, in radians.
    private static func angle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        acos(max(-1, min(1, simd_dot(simd_normalize(a.columns.2), simd_normalize(b.columns.2)))))
    }

    /// The whole turn between two camera poses, any way round, in radians.
    private static func turn(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let trace = simd_dot(a.columns.0, b.columns.0) + simd_dot(a.columns.1, b.columns.1) + simd_dot(a.columns.2, b.columns.2)
        return acos(max(-1, min(1, (trace - 1) / 2)))
    }

    private static func bytes(of buffer: CVPixelBuffer, bytesPerPixel: Int) -> Data? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard rowBytes >= width * bytesPerPixel else { return nil }
        var data = Data(capacity: width * height * bytesPerPixel)
        for row in 0..<height {
            data.append(base.advanced(by: row * rowBytes).assumingMemoryBound(to: UInt8.self), count: width * bytesPerPixel)
        }
        return data
    }

    /// Writes the session's triangle mesh, if it built one, as a binary PLY in the scan's
    /// own coordinates. Returns the number of vertices and triangles written.
    static func writeMesh(_ anchors: [ARMeshAnchor], to url: URL) -> (vertices: Int, faces: Int)? {
        var vertexBytes = Data(), faceBytes = Data()
        var vertexTotal = 0, faceTotal = 0
        for anchor in anchors {
            let geometry = anchor.geometry, vertices = geometry.vertices, faces = geometry.faces
            guard vertices.format == .float3, faces.bytesPerIndex == 4, faces.indexCountPerPrimitive == 3 else { continue }
            let offset = UInt32(vertexTotal)
            let source = vertices.buffer.contents().advanced(by: vertices.offset)
            for i in 0..<vertices.count {
                let p = source.advanced(by: i * vertices.stride).assumingMemoryBound(to: Float.self)
                let world = anchor.transform * simd_float4(p[0], p[1], p[2], 1)
                var xyz = (world.x, world.y, world.z)
                withUnsafeBytes(of: &xyz) { vertexBytes.append(contentsOf: $0) }
            }
            let indices = faces.buffer.contents().assumingMemoryBound(to: UInt32.self)
            for f in 0..<faces.count {
                faceBytes.append(3)
                var triple = (indices[f * 3] + offset, indices[f * 3 + 1] + offset, indices[f * 3 + 2] + offset)
                withUnsafeBytes(of: &triple) { faceBytes.append(contentsOf: $0) }
            }
            vertexTotal += vertices.count
            faceTotal += faces.count
        }
        guard vertexTotal > 0 else { return nil }
        let header = "ply\nformat binary_little_endian 1.0\ncomment Roomprint mesh, metres, scan coordinates\nelement vertex \(vertexTotal)\nproperty float x\nproperty float y\nproperty float z\nelement face \(faceTotal)\nproperty list uchar uint vertex_indices\nend_header\n"
        var file = Data(header.utf8)
        file.append(vertexBytes)
        file.append(faceBytes)
        guard (try? file.write(to: url)) != nil else { return nil }
        return (vertexTotal, faceTotal)
    }
}
