import XCTest

/// Tests leave nothing behind on the Mac that runs them.
final class TestHygieneTests: XCTestCase {
    /// No test writes real preferences: a `UserDefaults(suiteName:)` suite leaves a plist in
    /// ~/Library/Preferences on every run, even after its domain is removed (2,144 of PrayBar's had
    /// piled up by 2026-12-08). Tests use `BarMemoryDefaults`.
    func testNoTestMakesARealDefaultsSuite() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            // Code only: comments may name what not to do.
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            let type = "User" + "Defaults"
            for needle in [type + "(suiteName", type + ".standard", type + "()"] where code.contains(needle) {
                offenders.append("\(file.lastPathComponent): \(needle)")
            }
        }
        XCTAssertEqual(offenders, [])
    }
}
