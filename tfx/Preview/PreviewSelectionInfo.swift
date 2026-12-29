#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

struct PreviewSelectionInfo: View {
    let urls: [URL]
    let directoryURLs: Set<URL>
    @State private var total: Int64?
    @State private var loadID = UUID()
    @Environment(\.theme) private var theme

    var body: some View {
        HStack {
            Text("\(urls.count) selected")
            Spacer()
            Text(total.map { FileDisplayTextCache.shared.sizeText(byteCount: $0) } ?? "…")
        }
        .font(.caption)
        .padding(10)
        .background(theme.statusLineBackground)
        .task(id: urls) {
            let request = UUID()
            loadID = request
            total = nil
            let targets = urls
            let directories = directoryURLs
            let sum = await Task.detached(priority: .utility) {
                targets.reduce(Int64(0)) { sum, url in
                    guard !directories.contains(url.standardizedFileURL),
                          let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                          values.isDirectory != true else { return sum }
                    let (next, overflow) = sum.addingReportingOverflow(Int64(values.fileSize ?? 0))
                    return overflow ? Int64.max : next
                }
            }.value
            guard !Task.isCancelled else { return }
            guard loadID == request else { return }
            total = sum
        }
    }
}

struct PreviewImage: View {
    let url: URL
    @State private var image: NSImage?
    @State private var finished = false
    @State private var loadID = UUID()

    static func supports(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else if !finished {
                ProgressView().frame(height: 60)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            let request = UUID()
            loadID = request
            image = nil
            finished = false
            let target = url
            let loaded = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(target as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ] as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            guard loadID == request else { return }
            finished = true
            image = loaded.map { NSImage(cgImage: $0, size: .zero) }
        }
    }
}
#endif
