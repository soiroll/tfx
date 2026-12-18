#if os(macOS)
import Foundation
import Testing
@testable import tfx

struct PreviewTextLoaderTests {
    @Test func enforcesByteLimitAndDecodesMalformedUTF8() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data([65, 255])
        try bytes.write(to: url)
        #expect(try PreviewTextLoader.readRegularFile(url, limit: 2) == bytes)
        #expect(throws: Error.self) { try PreviewTextLoader.readRegularFile(url, limit: 1) }
        guard case let .success(text) = PreviewTextLoader.load(at: url) else {
            Issue.record("Small file rejected")
            return
        }
        #expect(text == "A�")
        #expect(throws: Error.self) {
            try PreviewTextLoader.readRegularFile(url.deletingLastPathComponent(), limit: 1024)
        }
    }
}
#endif
