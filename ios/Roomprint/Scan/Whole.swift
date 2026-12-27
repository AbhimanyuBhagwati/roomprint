import Foundation

/// Whether a file is there to its end. A battery that goes flat while it is written, or a disk that is full, can leave
/// half of it behind, or an empty one. Two bytes at either end are enough to tell.
enum Whole {
    /// A photo, or a picture made from photos. Half a JPEG can still be opened: the rest of it is grey, and would be taken for something in the room.
    static func picture(_ file: URL) -> Bool { ends(file) { !$0.elementsEqual([0xff, 0xd8]) || $1.elementsEqual([0xff, 0xd9]) } }
    /// One of a room's own files, which holds everything between two braces.
    static func json(_ file: URL) -> Bool { ends(file) { $1.last { $0 > 32 } == UInt8(ascii: "}") } }

    private static func ends(_ file: URL, _ right: (Data, Data) -> Bool) -> Bool {
        guard let open = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? open.close() }
        guard let first = try? open.read(upToCount: 2), first.count == 2, let size = try? open.seekToEnd(),
              (try? open.seek(toOffset: size - 2)) != nil, let last = try? open.readToEnd(), last.count == 2 else { return false }
        return right(first, last)
    }
}
