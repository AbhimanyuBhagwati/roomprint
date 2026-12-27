// Measures the doors, windows and kitchen fronts of a scan from its photos on the Mac, with the phone's own code
// (ios/Roomprint/Scan/PhotoEdges.swift). tools/roomprint builds this program when it needs it, and runs it:
//   roomprint-edges SCAN-FOLDER < what-to-measure.json > edges.json
import Foundation

@main struct Edges {
    static func main() {
        guard CommandLine.arguments.count == 2 else { FileHandle.standardError.write(Data("roomprint-edges SCAN-FOLDER < what-to-measure.json > edges.json\n".utf8)); exit(2) }
        do {
            let job = FileHandle.standardInput.readDataToEndOfFile()
            FileHandle.standardOutput.write(try PhotoEdges.measure(URL(fileURLWithPath: CommandLine.arguments[1]), job: job))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
        }
    }
}
