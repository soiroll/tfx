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
        #expect(try BoundedFileReader.readRegularFile(url, limit: 2) == bytes)
        #expect(throws: Error.self) { try BoundedFileReader.readRegularFile(url, limit: 1) }
        guard case let .success(text) = PreviewTextLoader.load(at: url) else {
            Issue.record("Small file rejected")
            return
        }
        #expect(text == "A�")
        guard case let .tooLarge(actualBytes) = PreviewTextLoader.load(at: url, limit: 1) else {
            Issue.record("Custom byte limit was not enforced")
            return
        }
        #expect(actualBytes == 2)
        #expect(PreviewTextLoader.tooLargeMessage(actualBytes: 8, limit: 4).contains("limit 4"))
        #expect(throws: Error.self) {
            try BoundedFileReader.readRegularFile(url.deletingLastPathComponent(), limit: 1024)
        }
    }
}
#endif
