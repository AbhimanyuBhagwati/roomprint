import Foundation
import RoomPlan
import simd

/// Turns Apple's scan result into plain JSON (raw.json). Nothing is worked out here:
/// straightening, naming and measuring all happen in the shared core, so an old scan
/// gains from every improvement to the core without being scanned again.
enum RawExport {
    /// The time where the scan was made, with its offset: 2026-12-25T21:26:31-05:00. In universal
    /// time an evening scan would carry the next day's date.
    static func localTime(_ date: Date, zone: TimeZone = .current) -> String {
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = zone
        return stamp.string(from: date)
    }

    static func dictionary(for room: CapturedRoom, name: String, id: String, date: Date) -> [String: Any] {
        var surfaces: [[String: Any]] = []
        for surface in room.walls + room.doors + room.windows + room.openings + room.floors {
            var entry: [String: Any] = [
                "dimensions": floats(surface.dimensions),
                "transform": floats(surface.transform),
                "confidence": word(for: surface.confidence),
                "id": surface.identifier.uuidString,
                "story": surface.story,
                "edges": surface.completedEdges.map { edgeName($0) }.sorted()
            ]
            switch surface.category {
            case .wall: entry["category"] = "wall"
            case .opening: entry["category"] = "opening"
            case .window: entry["category"] = "window"
            case .door(let isOpen): entry["category"] = "door"; entry["isOpen"] = isOpen
            case .floor: entry["category"] = "floor"
            @unknown default: entry["category"] = "unknown"
            }
            if let parent = surface.parentIdentifier { entry["parent"] = parent.uuidString }
            if !surface.polygonCorners.isEmpty { entry["corners"] = surface.polygonCorners.map { floats($0) } }
            if let curve = surface.curve {
                entry["curve"] = [
                    "radius": Double(curve.radius), "center": [Double(curve.center.x), Double(curve.center.y)],
                    "startDegrees": curve.startAngle.converted(to: .degrees).value, "endDegrees": curve.endAngle.converted(to: .degrees).value
                ]
            }
            surfaces.append(entry)
        }

        let objects: [[String: Any]] = room.objects.map { object in
            var attributes: [String: String] = [:]
            for attribute in object.attributes { attributes[String(describing: type(of: attribute))] = attribute.rawValue }
            var entry: [String: Any] = [
                "category": String(describing: object.category),
                "dimensions": floats(object.dimensions),
                "transform": floats(object.transform),
                "confidence": word(for: object.confidence),
                "id": object.identifier.uuidString,
                "story": object.story,
                "attributes": attributes
            ]
            if let parent = object.parentIdentifier { entry["parent"] = parent.uuidString }
            return entry
        }

        let sections: [[String: Any]] = room.sections.map { ["label": $0.label.rawValue, "center": floats($0.center), "story": $0.story] }

        return [
            "rawFormat": "roomprint-raw", "rawVersion": "0.1",
            "id": id, "name": name,
            "capturedAt": localTime(date),
            "device": Device.model, "system": Device.system,
            "app": "Roomprint for iPhone " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""),
            "method": "Apple RoomPlan (LiDAR + camera)",
            "roomPlanVersion": room.version,
            "surfaces": surfaces, "objects": objects, "sections": sections
        ]
    }

    /// JSON has no word for a number that is none, and one such number would lose the whole scan. It is
    /// written as nothing instead, and the shared logic leaves that wall or thing out.
    static func sound(_ value: Any) -> Any {
        if let map = value as? [String: Any] { return map.mapValues(sound) }
        if let numbers = value as? [Double] { return numbers.allSatisfy(\.isFinite) ? numbers : numbers.map { $0.isFinite ? $0 as Any : NSNull() } }
        if let list = value as? [Any] { return list.map(sound) }
        if let number = value as? Double, !number.isFinite { return NSNull() }
        return value
    }

    private static func word(for confidence: CapturedRoom.Confidence) -> String {
        switch confidence {
        case .high: return "high"
        case .medium: return "medium"
        case .low: return "low"
        @unknown default: return "unknown"
        }
    }
    private static func edgeName(_ edge: CapturedRoom.Surface.Edge) -> String {
        switch edge {
        case .top: return "top"
        case .right: return "right"
        case .bottom: return "bottom"
        case .left: return "left"
        @unknown default: return "unknown"
        }
    }
    static func floats(_ v: simd_float3) -> [Double] { [Double(v.x), Double(v.y), Double(v.z)] }
    /// Sixteen numbers, column by column.
    static func floats(_ m: simd_float4x4) -> [Double] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [Double($0.x), Double($0.y), Double($0.z), Double($0.w)] }
    }
}

enum Device {
    /// The hardware name, such as "iPhone18,1".
    static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
