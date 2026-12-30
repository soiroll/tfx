#if os(macOS)
import Foundation
import ImageIO

struct ImagePixelDimensions: Sendable {
    nonisolated let width: Int
    nonisolated let height: Int

    nonisolated init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    nonisolated func compare(to rhs: Self) -> ComparisonResult {
        let lhsPixelCount = UInt64(width).multipliedFullWidth(by: UInt64(height))
        let rhsPixelCount = UInt64(rhs.width).multipliedFullWidth(by: UInt64(rhs.height))
        if lhsPixelCount.high != rhsPixelCount.high {
            return lhsPixelCount.high < rhsPixelCount.high ? .orderedAscending : .orderedDescending
        }
        if lhsPixelCount.low != rhsPixelCount.low {
            return lhsPixelCount.low < rhsPixelCount.low ? .orderedAscending : .orderedDescending
        }
        if width != rhs.width {
            return width < rhs.width ? .orderedAscending : .orderedDescending
        }
        if height != rhs.height {
            return height < rhs.height ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

enum FileImageDimensions {
    nonisolated static func dimensions(for url: URL) -> ImagePixelDimensions? {
        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0,
              height.intValue > 0 else { return nil }

        return ImagePixelDimensions(width: width.intValue, height: height.intValue)
    }

    nonisolated static func text(for url: URL) -> String {
        guard let dimensions = dimensions(for: url) else { return "-" }
        return "\(dimensions.width) × \(dimensions.height)"
    }
}
#endif
