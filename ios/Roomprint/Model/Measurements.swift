import Foundation

/// Every size in a room, worked out and worded by the shared core (`measures`).
struct Measurements: Decodable {
    struct Group: Decodable, Identifiable {
        var title: String
        var note: String?
        var rows: [Row]
        var id: String { title }
    }
    struct Row: Decodable, Identifiable, Equatable {
        var id: String
        var name: String
        var dims: [Dim]
        var metres: String
        var feet: String
        var means: String
        var detail: String?
        var area: Double?              // a room's floor, in square metres
        var uneven: Bool?              // a room that is not a plain rectangle: its sizes are its longest and widest
        var unsure: Bool?
        var added: Bool?
        var fixed: Bool?

        func sizes(_ units: Units) -> String { units == .m ? metres : feet }
        /// Whether any of its sizes is known this way: tape, backed, check or rough.
        func has(_ standing: String) -> Bool { dims.contains { $0.standing == standing } }
    }
    /// One size. `m` is the best figure there is; `sure` says where it came from:
    /// tape, lidar (measured from the depth points), agrees or differs (the scanner's
    /// figure, checked against those points), scan (the scanner's estimate) or design.
    struct Dim: Decodable, Identifiable, Equatable {
        var key: String
        var m: Double
        var by: String
        var sure: String
        var pm: Double?
        var scan: Double?
        var lidar: Double?
        var tape: Double?
        var off: Double?
        var shared: Bool?
        var note: String
        var noteFt: String?
        var shown: String
        var shownFt: String
        var pmShown: String?
        var pmShownFt: String?
        var id: String { key }

        func value(_ units: Units) -> String { units == .m ? shown : shownFt }
        func plusMinus(_ units: Units) -> String? { units == .m ? pmShown : pmShownFt }
        func words(_ units: Units) -> String { units == .ft ? (noteFt ?? note) : note }
        /// Only the scanner's word for it: shown with an "about" sign.
        var rough: Bool { sure == "scan" || sure == "differs" }
        /// How it is known, as the summary counts it. A height that is only the ceiling's
        /// over again, or a size a design set, is counted nowhere.
        var standing: String? {
            switch sure {
            case "tape": return "tape"
            case "lidar": return shared == true ? nil : "backed"
            case "agrees": return "backed"
            case "differs": return "check"
            case "scan": return "rough"
            default: return nil
            }
        }
    }
    struct Accuracy: Decodable {
        var checked: Int
        var lidar: Int
        var agrees: Int
        var differs: Int
        var rough: Int
        var message: String
        var messageFt: String?
        var backed: Int { lidar + agrees }
        /// How many sizes are known each way, by the names the list's filters use.
        func count(_ standing: String) -> Int {
            switch standing {
            case "tape": return checked
            case "backed": return backed
            case "check": return differs
            case "rough": return rough
            default: return checked + backed + differs + rough
            }
        }
        func words(_ units: Units) -> String { units == .ft ? (messageFt ?? message) : message }
    }
    var groups: [Group]
    var accuracy: Accuracy
    var text: String

    /// The row for a thing, wall, door, window or room, and the heading it is under.
    func row(_ id: String) -> (row: Row, group: String)? {
        for group in groups { if let row = group.rows.first(where: { $0.id == id }) { return (row, group.title) } }
        return nil
    }
}

/// tape.json: sizes measured by hand. A null size is one that was taken back.
struct TapeFile: Codable {
    struct Entry: Codable {
        var m: Double?
        var at: String
        enum CodingKeys: String, CodingKey { case m, at }
        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(m, forKey: .m)
            try box.encode(at, forKey: .at)
        }
    }
    var version = 1
    var tape: [String: [String: Entry]] = [:]
}

extension ScanStore {
    nonisolated private static func tapeURL(_ folder: URL) -> URL { folder.appendingPathComponent("tape.json") }

    nonisolated static func tape(in folder: URL) -> TapeFile {
        (try? Data(contentsOf: tapeURL(folder))).flatMap { try? JSONDecoder().decode(TapeFile.self, from: $0) } ?? TapeFile()
    }
    nonisolated static func tapeJSON(in folder: URL) -> String {
        (try? JSONEncoder().encode(tape(in: folder).tape)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    /// Every size of the room as scanned, or of `roomJSON` when a design is being looked at.
    nonisolated static func measurements(of scan: Scan, roomJSON: String? = nil) throws -> Measurements {
        let room = try roomJSON ?? String(contentsOf: scan.folder.appendingPathComponent("room.json"), encoding: .utf8)
        return try Core.shared.measures(roomJSON: room, tapeJSON: tapeJSON(in: scan.folder))
    }
    /// Keeps the hand-measured sizes of one thing, in metres. Nil takes a size back.
    /// Follow it with `rewrite`, so the description and the plan carry the new figures.
    nonisolated static func saveTape(_ values: [String: Double?], id: String, for scan: Scan) throws {
        // One that cannot be read is put aside, not written over: somebody measured what is in it by hand.
        if let old = try? Data(contentsOf: tapeURL(scan.folder)), (try? JSONDecoder().decode(TapeFile.self, from: old)) == nil {
            try? old.write(to: scan.folder.appendingPathComponent("tape-unreadable.json"), options: .atomic)
        }
        var file = tape(in: scan.folder)
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = clock.string(from: Date())
        for (key, metres) in values where file.tape[id]?[key]?.m != metres {
            file.tape[id, default: [:]][key] = TapeFile.Entry(m: metres, at: now)
        }
        try JSONEncoder().encode(file).write(to: tapeURL(scan.folder), options: .atomic)
    }
}
