#if os(macOS)
import Foundation
import ImageIO
import UniformTypeIdentifiers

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
    nonisolated private static let listingReader = ListingReader()

    nonisolated static func isListingCandidate(_ item: FileItem) -> Bool {
        guard !item.isDirectory, !item.isArchiveEntry, !item.isSymbolicLink, !item.isFinderAlias,
              let type = UTType(filenameExtension: item.url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated static func listingDimensions(for item: FileItem, cancellation: FilterSortCancellation) -> ImagePixelDimensions? {
        guard isListingCandidate(item), !cancellation.isCancelled else { return nil }
        return listingReader.queue.sync { listingReader.read(item, cancellation: cancellation) }
    }

    nonisolated static func listingDimensionsAsync(for item: FileItem, cancellation: FilterSortCancellation) async -> ImagePixelDimensions? {
        guard isListingCandidate(item), !cancellation.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            listingReader.queue.async {
                continuation.resume(returning: listingReader.read(item, cancellation: cancellation))
            }
        }
    }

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

    /// The listing's lazy cells and pixel-count sorts share a single worker
    /// and a bounded cache. A reload supplies fresh metadata generations.
    nonisolated private final class ListingReader: @unchecked Sendable {
        let queue = DispatchQueue(label: "tfx.listing-image-dimensions", qos: .utility)
        private let cache = NSCache<NSUUID, Result>()

        private final class Result {
            let dimensions: ImagePixelDimensions?
            init(_ dimensions: ImagePixelDimensions?) { self.dimensions = dimensions }
        }

        init() { cache.countLimit = 4_096 }

        /// Called on `queue`. Cancelled requests do not open a file or cache
        /// a result. An ImageIO operation already running must finish first.
        func read(_ item: FileItem, cancellation: FilterSortCancellation) -> ImagePixelDimensions? {
            guard !cancellation.isCancelled else { return nil }
            let key = item.metadataGeneration as NSUUID
            if let result = cache.object(forKey: key) { return result.dimensions }

            let url = URL(fileURLWithPath: item.url.path)
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
                .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
            ])
            guard values?.isRegularFile == true,
                  values?.isSymbolicLink != true, values?.isAliasFile != true,
                  values?.ubiquitousItemDownloadingStatus != .notDownloaded,
                  !cancellation.isCancelled else { return nil }

            let dimensions = FileImageDimensions.dimensions(for: url)
            guard !cancellation.isCancelled else { return nil }
            cache.setObject(Result(dimensions), forKey: key)
            return dimensions
        }
    }
}
#endif
