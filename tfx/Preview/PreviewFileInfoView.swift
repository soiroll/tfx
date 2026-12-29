#if os(macOS)
import Foundation
import Security
import ImageIO
import SwiftUI

struct PreviewFileInfo: Equatable, Sendable {
    let name: String
    let kind: String
    let size: String
    let location: String
    let created: String
    let modified: String
    let accessed: String
    let permissions: String
    let signature: String
    var dimensions: String = "-"

    static let loading = PreviewFileInfo(
        name: String(localized: "Loading"),
        kind: "-",
        size: "-",
        location: "-",
        created: "-",
        modified: "-",
        accessed: "-",
        permissions: "-",
        signature: "-"
    )
}

struct PreviewFileInfoView: View {
    let url: URL
    var isDirectory = false
    var items = PreviewConfiguration.InfoItem.allCases
    @State private var info = PreviewFileInfo.loading
    @State private var loadID = UUID()
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                FileIcon(url: url)
                Text(info.name)
                    .font(design.fonts.swiftUIFont(for: .header, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            LazyVGrid(
                columns: [
                    GridItem(.fixed(76), alignment: .trailing),
                    GridItem(.flexible(minimum: 80), alignment: .leading)
                ],
                alignment: .leading,
                spacing: 4
            ) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    infoRow(label(for: item), value(for: item))
                }
            }
            .font(design.fonts.swiftUIFont(for: .caption))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .foregroundStyle(theme.fileForeground)
        .background(theme.statusLineBackground.opacity(design.opacity.background))
        .task(id: "\(url.standardizedFileURL.path)|\(isDirectory)") {
            let request = UUID()
            loadID = request
            info = .loading
            let nextInfo = await PreviewFileInfoLoader.load(for: url, isDirectory: isDirectory)
            guard !Task.isCancelled, loadID == request else { return }
            info = nextInfo
        }
    }

    private func label(for item: PreviewConfiguration.InfoItem) -> LocalizedStringResource {
        switch item {
        case .kind: "Kind"
        case .size: "Size"
        case .dimensions: "寸法"
        case .location: isDirectory ? "Path" : "Where"
        case .created: "Created"
        case .modified: "Modified"
        case .accessed: "Accessed"
        case .permissions: "Permission"
        case .signature: "Signature"
        }
    }

    private func value(for item: PreviewConfiguration.InfoItem) -> String {
        switch item {
        case .kind: info.kind
        case .size: info.size
        case .dimensions: info.dimensions
        case .location: info.location
        case .created: info.created
        case .modified: info.modified
        case .accessed: info.accessed
        case .permissions: info.permissions
        case .signature: info.signature
        }
    }

    private func infoRow(_ label: LocalizedStringResource, _ value: String) -> some View {
        Group {
            Text(label)
                .foregroundStyle(theme.secondaryForeground)
                .lineLimit(1)
            Text(value)
                .foregroundStyle(theme.fileForeground)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
    }
}

enum PreviewFileInfoLoader {
    nonisolated static func load(for url: URL, isDirectory: Bool = false) async -> PreviewFileInfo {
        await Task.detached(priority: .utility) {
            loadSynchronously(for: url, isDirectory: isDirectory)
        }.value
    }

    nonisolated private static func loadSynchronously(for inputURL: URL, isDirectory directoryHint: Bool) -> PreviewFileInfo {
        let url = inputURL.standardizedFileURL
        if PrivacyProtectedDirectories.isProtectedDirectory(url) {
            return PreviewFileInfo(
                name: FolderDisplayNameCache.shared.displayName(for: url),
                kind: String(localized: "Folder"),
                size: String(localized: "Folder"),
                location: url.path(percentEncoded: false),
                created: "-",
                modified: "-",
                accessed: "-",
                permissions: "-",
                signature: "-"
            )
        }

        let keys: Set<URLResourceKey> = [
            .contentAccessDateKey,
            .contentModificationDateKey,
            .creationDateKey,
            .fileSizeKey,
            .isDirectoryKey,
            .localizedTypeDescriptionKey,
            .totalFileSizeKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let isDirectory = directoryHint || values?.isDirectory == true
        let displayName = FolderDisplayNameCache.shared.displayName(for: url)
        let kind = values?.localizedTypeDescription ?? (isDirectory ? String(localized: "Folder") : String(localized: "File"))
        let byteCount = (values?.totalFileSize ?? values?.fileSize).map(Int64.init)
        let size = sizeText(byteCount: byteCount, isDirectory: isDirectory)
        let location = isDirectory ? url.path(percentEncoded: false) : url.deletingLastPathComponent().path(percentEncoded: false)
        let permissions = permissionsText(from: attributes)
        let isApplicationBundle = url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
        let signature = isDirectory && !isApplicationBundle ? "-" : signatureText(for: url)

        return PreviewFileInfo(
            name: displayName,
            kind: kind,
            size: size,
            location: location,
            created: FileDisplayTextCache.shared.dateText(for: values?.creationDate),
            modified: FileDisplayTextCache.shared.dateText(for: values?.contentModificationDate),
            accessed: FileDisplayTextCache.shared.dateText(for: values?.contentAccessDate),
            permissions: permissions,
            signature: signature,
            dimensions: imageDimensions(for: url)
        )
    }

    nonisolated private static func imageDimensions(for url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return "-" }
        return "\(width.intValue) × \(height.intValue)"
    }

    nonisolated private static func sizeText(byteCount: Int64?, isDirectory: Bool) -> String {
        guard let byteCount, !isDirectory else {
            return isDirectory ? String(localized: "Folder") : "-"
        }

        return FileDisplayTextCache.shared.sizeText(byteCount: byteCount)
    }

    nonisolated private static func permissionsText(from attributes: [FileAttributeKey: Any]?) -> String {
        guard let permissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue else {
            return "-"
        }

        let formatted = POSIXPermissionDisplay.format(mode: permissions)
        return "\(formatted.permissions)  \(formatted.mode)"
    }

    nonisolated private static func signatureText(for url: URL) -> String {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            return "-"
        }

        var error: Unmanaged<CFError>?
        let checkStatus = SecStaticCodeCheckValidityWithErrors(staticCode, SecCSFlags(), nil, &error)
        error?.release()

        switch checkStatus {
        case errSecSuccess:
            return String(localized: "Valid")
        case errSecCSUnsigned:
            return String(localized: "Unsigned")
        default:
            return String(localized: "Invalid")
        }
    }
}
#endif
