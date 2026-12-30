#if os(macOS)
import Foundation

/// One row in the file list.
///
/// Equality and hashing are explicit (rather than synthesized) so SwiftUI's
/// `ForEach(model.items)` diff only inspects fields that affect the visible
/// row. The synthesized comparison would walk all 13+ String properties on
/// every row on every diff pass; URL + size + modified + isHidden +
/// isDirectory is enough to catch external mutations while keeping the
/// per-row comparison cheap.
struct FileItem: Identifiable, Hashable {
    let url: URL
    /// `url` after `URL.standardizedFileURL` resolution, cached
    /// at construction time. Selection sets, the per-pane
    /// `allItemLookup` / `visibleItemIndexLookup` dictionaries,
    /// the preview-URL pipeline, and the row-identity calculation
    /// all key off this. Caching avoids re-normalizing on every
    /// `selectedItemIDs.contains(item.id)` /
    /// `allItemLookup[id.standardizedFileURL]` hit during click,
    /// arrow-key navigation, drag-select, etc. — each
    /// `URL.standardizedFileURL` call allocates a path string and
    /// a fresh URL value, so the savings add up across a
    /// directory of hundreds of items.
    let standardizedID: URL
    let isDirectory: Bool
    let isZipArchive: Bool
    let isArchiveEntry: Bool
    let isHidden: Bool
    let isSymbolicLink: Bool
    let isFinderAlias: Bool
    let size: Int64
    let modified: Date?
    let created: Date?
    let nameValue: String
    let searchNameValue: String
    let iconCacheKeyValue: String
    let kindSortKeyValue: String
    let sizeTextValue: String
    let modifiedTextValue: String
    let createdTextValue: String
    let tagsValue: [FileTag]
    /// Snapshot of `FileKindCache` at construction time. Captured
    /// here (rather than re-queried per row body invocation)
    /// because every visible row hit `FileKindCache.shared.kind`
    /// on every scroll-driven body re-evaluation, which copied a
    /// fresh `NSString(string: url.path)` and bridged the cached
    /// value back to Swift per call. Trade-off: rows in a freshly-
    /// loaded directory will keep the cheap fallback ("PDF" /
    /// extension) until the next navigation populates the cache
    /// before items are constructed; the previously-lazy "next
    /// frame after background fill" upgrade no longer applies.
    let kindTextValue: String
    /// Distinguishes reloads of the same path for asynchronous row metadata.
    let metadataGeneration = UUID()

    /// Identity for `Identifiable` / `Set<FileItem.ID>` / lookup
    /// dictionaries. Resolves to the standardized URL so selection
    /// state stored as `FileItem.ID` is already normalized — no
    /// per-access `URL.standardizedFileURL` allocations downstream.
    nonisolated var id: URL { standardizedID }
    nonisolated var name: String { nameValue }
    nonisolated var isApplicationBundle: Bool {
        isDirectory && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }
    /// True when this row is a sensible "open-with-files" drop
    /// target. Restricted to `.app` bundles only — even a
    /// non-directory file with a +x mode bit is NOT treated as
    /// an execute-on-drop target, because doing so would
    /// surprise users who expect a plain file drop to land in
    /// the current folder. Plain executables fall through to
    /// the pane's current-directory drop just like any other
    /// non-folder file.
    var isExecutableTarget: Bool {
        isApplicationBundle
    }
    nonisolated var searchName: String { searchNameValue }
    nonisolated var iconCacheKey: String { iconCacheKeyValue }
    nonisolated var sizeText: String { sizeTextValue }
    nonisolated var kindSortKey: String { kindSortKeyValue }
    nonisolated var kindText: String { kindTextValue }
    nonisolated var modifiedText: String { modifiedTextValue }
    nonisolated var createdText: String { createdTextValue }
    nonisolated var tags: [FileTag] { tagsValue }

    nonisolated private static func isDirectoryOrDirectorySymlink(_ url: URL, values: URLResourceValues?) -> Bool {
        // URLResourceValues.isDirectory follows POSIX symlinks, so plain
        // symlink-to-directory entries are already reported as directories.
        if values?.isDirectory == true {
            return true
        }

        // Finder aliases ("bookmark"-style aliases) are *not* POSIX symlinks
        // and need an explicit resolve. The `.isAliasFileKey` value is
        // pre-fetched in `FileItem.init`, so this branch only runs for actual
        // aliases and avoids the cost of re-reading resource values.
        if values?.isAliasFile == true,
           let aliasTarget = try? URL(resolvingAliasFileAt: url, options: []) {
            var targetIsDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: aliasTarget.path, isDirectory: &targetIsDirectory)
                && targetIsDirectory.boolValue
        }

        // When `values` is nil the upstream resource-values fetch failed
        // (typically a permission error). Fall back to a single stat as a
        // defensive default so we still classify the entry correctly when we
        // can read it via FileManager.
        if values == nil {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }

        return false
    }

    nonisolated static func == (lhs: FileItem, rhs: FileItem) -> Bool {
        lhs.url == rhs.url
            && lhs.size == rhs.size
            && lhs.modified == rhs.modified
            && lhs.isHidden == rhs.isHidden
            && lhs.isDirectory == rhs.isDirectory
            && lhs.isSymbolicLink == rhs.isSymbolicLink
            && lhs.isFinderAlias == rhs.isFinderAlias
            && lhs.isZipArchive == rhs.isZipArchive
            && lhs.isArchiveEntry == rhs.isArchiveEntry
            && lhs.tagsValue == rhs.tagsValue
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }

    nonisolated static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isHiddenKey, .isAliasFileKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .tagNamesKey
    ]

    nonisolated init(url: URL) {
        self.url = url
        self.standardizedID = url.standardizedFileURL

        isArchiveEntry = false
        let values = try? url.resourceValues(forKeys: Self.resourceKeys)
        isDirectory = Self.isDirectoryOrDirectorySymlink(url, values: values)
        isZipArchive = !isDirectory && ZipArchiveBrowser.isZipArchive(url)
        let fileName = url.lastPathComponent
        isHidden = values?.isHidden == true || fileName.hasPrefix(".")
        isSymbolicLink = values?.isSymbolicLink == true
        isFinderAlias = !isSymbolicLink && values?.isAliasFile == true
        size = Int64(values?.fileSize ?? 0)
        modified = values?.contentModificationDate
        created = values?.creationDate
        // `FileManager.displayName(atPath:)` is only meaningfully different
        // from `lastPathComponent` for system / localized directories
        // (e.g. Documents → 「書類」). For plain files it returns the same
        // string after a relatively expensive locale-aware lookup — skip it
        // entirely there. Especially impactful on network volumes where
        // each `displayName` call costs a round trip.
        let fallbackName = fileName.isEmpty ? url.path : fileName
        if isDirectory {
            let localizedName = FolderDisplayNameCache.shared.displayName(for: url)
            nameValue = localizedName.isEmpty ? fallbackName : localizedName
        } else {
            nameValue = fallbackName
        }
        searchNameValue = nameValue.localizedLowercase
        let extensionName = url.pathExtension.lowercased()
        iconCacheKeyValue = isDirectory ? "directory" : (extensionName.isEmpty ? "file" : "file.\(extensionName)")
        sizeTextValue = isDirectory ? "-" : FileDisplayTextCache.shared.sizeText(byteCount: size)
        modifiedTextValue = FileDisplayTextCache.shared.dateText(for: modified)
        createdTextValue = FileDisplayTextCache.shared.dateText(for: created)
        tagsValue = values?.tagNames?.map(FileTag.init(rawTagName:)) ?? []
        // Use the no-side-effect cache reads so a freshly-loaded
        // directory doesn't fire N parallel background fills (and
        // the LaunchServices / SQLite stderr noise that comes
        // with them). The metadata-prefetch pass populates the
        // cache; once warm, subsequent navigations into the same
        // directory pick up the localized type snapshot here.
        let baseKind: String
        if isSymbolicLink {
            kindSortKeyValue = "S-link"
            baseKind = String(localized: "S-link")
        } else if isFinderAlias {
            kindSortKeyValue = "Finder alias"
            baseKind = String(localized: "Finder alias")
        } else if isDirectory {
            kindSortKeyValue = "Folder"
            baseKind = String(localized: "Folder")
        } else {
            kindSortKeyValue = extensionName
            if let cachedKind = FileKindCache.shared.cachedKind(forKey: NSString(string: url.path)), !cachedKind.isEmpty {
                baseKind = cachedKind
            } else {
                baseKind = extensionName.isEmpty ? "-" : extensionName.uppercased()
            }
        }
        kindTextValue = Self.kindText(baseKind, isHidden: isHidden)
    }

    nonisolated init(zipEntry: ZipArchiveEntry, archiveURL: URL) {
        let virtualURL = ZipArchiveBrowser.virtualURL(archiveURL: archiveURL, innerPath: zipEntry.path)
        self.url = virtualURL
        self.standardizedID = virtualURL.standardizedFileURL

        isZipArchive = false
        isArchiveEntry = true
        isDirectory = zipEntry.isDirectory
        isHidden = virtualURL.lastPathComponent.hasPrefix(".")
        isSymbolicLink = false
        isFinderAlias = false
        size = zipEntry.size
        modified = zipEntry.modified
        created = nil
        nameValue = virtualURL.lastPathComponent
        searchNameValue = nameValue.localizedLowercase
        let extensionName = virtualURL.pathExtension.lowercased()
        iconCacheKeyValue = isDirectory ? "directory" : (extensionName.isEmpty ? "file" : "file.\(extensionName)")
        kindSortKeyValue = isDirectory ? "Folder" : extensionName
        sizeTextValue = isDirectory ? "-" : FileDisplayTextCache.shared.sizeText(byteCount: size)
        modifiedTextValue = FileDisplayTextCache.shared.dateText(for: modified)
        createdTextValue = "-"
        // Zip-archive entries do not carry macOS Finder tags.
        tagsValue = []
        // Zip entries don't live on disk in the usual sense, so the
        // localized-type / POSIX-permissions lookups would just miss
        // — bake in the cheap fallbacks here.
        let baseKind = isDirectory ? String(localized: "Folder") : (extensionName.isEmpty ? "-" : extensionName.uppercased())
        kindTextValue = Self.kindText(baseKind, isHidden: isHidden)
    }

    nonisolated private static func kindText(_ baseKind: String, isHidden: Bool) -> String {
        isHidden ? String(localized: "Hidden \(baseKind)") : baseKind
    }
}
#endif
