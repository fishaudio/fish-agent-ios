import Foundation
import XCTest

/// Rules about where things are in the sources.
final class SourceLayoutTests: XCTestCase {
    private func sources() throws -> [(name: String, text: String)] {
        let root = repositoryRoot.appendingPathComponent("Sources/FishAgent")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" }.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    /// No LiveKit type appears in the public API, so an app can move to a
    /// newer LiveKit without the SDK changing. Keeping LiveKit to the two
    /// files that translate it is what makes that easy to see.
    func testOnlyTheRoomAdapterAndTheEnvironmentImportLiveKit() throws {
        let importing = try sources().filter { $0.text.range(of: #"(?m)^\s*(@\w+(\([^)]*\))?\s+)*import\s+LiveKit\b"#, options: .regularExpression) != nil }
        XCTAssertEqual(Set(importing.map(\.name)), ["LiveKitRoomAdapter.swift", "AppleEnvironment.swift"])
    }

    /// Everything outside `Internal` is what apps see, and nothing in `Internal` is public.
    func testNothingInInternalIsPublic() throws {
        let root = repositoryRoot.appendingPathComponent("Sources/FishAgent/Internal")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertFalse(files.isEmpty)
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let found = text.range(of: #"(?m)^\s*(public|open)\s"#, options: .regularExpression)
            XCTAssertNil(found, "\(file.lastPathComponent) declares something public")
        }
    }
}
