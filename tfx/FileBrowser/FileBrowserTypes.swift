#if os(macOS)
import Foundation

enum BrowserPaneID: String, CaseIterable {
    case left
    case right
    case bottomLeft
    case bottomRight

    var isRightColumn: Bool {
        self == .right || self == .bottomRight
    }

    var isBottomRow: Bool {
        self == .bottomLeft || self == .bottomRight
    }

    var oppositeColumn: Self {
        switch self {
        case .left: .right
        case .right: .left
        case .bottomLeft: .bottomRight
        case .bottomRight: .bottomLeft
        }
    }

    var oppositeRow: Self {
        switch self {
        case .left: .bottomLeft
        case .right: .bottomRight
        case .bottomLeft: .left
        case .bottomRight: .right
        }
    }

    static func visiblePanes(verticalSplit: Bool, horizontalSplit: Bool, activePane: Self) -> [Self] {
        allCases.filter { pane in
            (verticalSplit || pane.isRightColumn == activePane.isRightColumn)
                && (horizontalSplit || pane.isBottomRow == activePane.isBottomRow)
        }
    }
}

enum ActiveArea: String {
    case files
    case folderTree
    case terminal
}

enum FolderTreeSelectionSection: Hashable {
    case pinned
    case tree
}

struct FolderTreeRowID: Hashable {
    let url: URL
    let section: FolderTreeSelectionSection
}

enum FileListRowID: Hashable {
    case parentDirectory
    case item(URL)
}

struct DirectoryHeader {
    let urls: [URL]
    let availableCapacityText: String
}

enum FileSortKey: String, CaseIterable, Identifiable {
    case fastName
    case name
    case size
    case dimensions
    case kind
    case modified
    case created

    var id: String {
        rawValue
    }

    var title: LocalizedStringResource {
        switch self {
        case .fastName:
            return "Name"
        case .name:
            return "Name (Natural)"
        case .size:
            return "Size"
        case .dimensions:
            return "Dimensions"
        case .kind:
            return "Kind"
        case .modified:
            return "Modified"
        case .created:
            return "Created"
        }
    }
}

struct FileClipboard {
    enum Operation: Equatable {
        case copy
        case move
    }

    let urls: [URL]
    let operation: Operation
}

struct FileDropOperationResult {
    let destinationURL: URL
    let removedSourceURL: URL?
    let affectedDirectories: Set<URL>
}

struct FileOperationItemResult {
    enum Outcome { case moved, copied, notMoved, unknown }
    let sourceURL: URL
    let destinationURL: URL
    let outcome: Outcome
    let message: String?
}

struct FileOperationRequest {
    let sourceURL: URL
    let destinationURL: URL
    let shouldReplaceDestination: Bool
    let isSkipped: Bool
    let requestedDestinationURL: URL
    let expectedReplacement: SafeFileCopier.FileStamp?
    let expectedSource: SafeFileCopier.FileStamp?

    init(sourceURL: URL, destinationURL: URL, shouldReplaceDestination: Bool,
         expectedReplacement: SafeFileCopier.FileStamp? = nil,
         expectedSource: SafeFileCopier.FileStamp? = nil, requestedDestinationURL: URL? = nil, isSkipped: Bool = false) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.isSkipped = isSkipped
        self.requestedDestinationURL = requestedDestinationURL ?? destinationURL
        self.shouldReplaceDestination = shouldReplaceDestination
        self.expectedReplacement = expectedReplacement
        self.expectedSource = expectedSource ?? SafeFileCopier.currentStamp(sourceURL)
    }
}

struct FileMouseRangeSelectionState {
    let anchorItemID: FileItem.ID
    let originalSelectedItemIDs: Set<FileItem.ID>
    let addsToExistingSelection: Bool
}

struct FileMouseBlankSelectionState {
    let originalSelectedItemIDs: Set<FileItem.ID>
    let addsToExistingSelection: Bool
}

struct FileDragItem {
    let url: URL
    let iconCacheKey: String
}

enum FileConflictDecision {
    case use(URL, shouldReplace: Bool, expectedReplacement: SafeFileCopier.FileStamp? = nil)
    case skip
    case cancel
}

enum ConflictResolution {
    case replace
    case keepBoth
    case skip
    case cancel
}

struct FileConflictResolutionChoice {
    let resolution: ConflictResolution
    let appliesToAll: Bool
}

struct InlineNameEdit: Equatable {
    enum Mode: Equatable {
        case rename
        case newItem
    }

    let url: URL
    let originalName: String
    var text: String
    let mode: Mode
}
#endif
