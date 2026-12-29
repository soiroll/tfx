#if os(macOS)
import XCTest
@testable import tfx

final class EditorDocumentTests: XCTestCase {
    func testPreservesBOMAndCRLF() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sample.txt")
        var source = Data([0xef, 0xbb, 0xbf])
        source.append(Data("one\r\ntwo\r\n".utf8))
        try source.write(to: url)
        var document = try EditorDocument.open(url)
        XCTAssertEqual(document.text, "one\ntwo\n")
        try document.save("one\nthree\n")
        var expected = Data([0xef, 0xbb, 0xbf])
        expected.append(Data("one\r\nthree\r\n".utf8))
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    func testRejectsUnsafeTextAndExternalChanges() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sample.txt")
        for contents in [Data([0xff]), Data([0]), Data("a\r\nb\n".utf8), Data("a\rb".utf8)] {
            try contents.write(to: url)
            XCTAssertThrowsError(try EditorDocument.open(url))
        }
        try Data("original".utf8).write(to: url)
        var document = try EditorDocument.open(url)
        try Data("external".utf8).write(to: url)
        XCTAssertThrowsError(try document.save("edited"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "external")
        XCTAssertEqual(document.text, "original")
    }
}
#endif
