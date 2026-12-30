#if os(macOS)
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import Testing
@testable import tfx

@Suite("TerminalFileManagerLayout")
struct TerminalFileManagerLayoutTests {
    @Test
    func visiblePaneRowsAndColumnsFollowTheActivePane() {
        for pane in BrowserPaneID.allCases {
            let single = BrowserPaneID.visiblePanes(verticalSplit: false, horizontalSplit: false, activePane: pane)
            let horizontal = BrowserPaneID.visiblePanes(verticalSplit: false, horizontalSplit: true, activePane: pane)
            let vertical = BrowserPaneID.visiblePanes(verticalSplit: true, horizontalSplit: false, activePane: pane)
            let four = BrowserPaneID.visiblePanes(verticalSplit: true, horizontalSplit: true, activePane: pane)
            #expect(single == [pane])
            #expect(Set(horizontal) == [pane, pane.oppositeRow])
            #expect(Set(vertical) == [pane, pane.oppositeColumn])
            #expect(four == BrowserPaneID.allCases)
            #expect(horizontal == BrowserPaneID.visiblePanes(
                verticalSplit: false, horizontalSplit: true, activePane: pane.oppositeRow
            ))
            #expect(vertical == BrowserPaneID.visiblePanes(
                verticalSplit: true, horizontalSplit: false, activePane: pane.oppositeColumn
            ))
        }
    }

    @Test
    func stackedFilePanesIncreaseTheMainHeightMinimum() {
        let single = TerminalFileManagerLayout.minimumWindowHeight(isTerminalPaneVisible: true)
        let stacked = TerminalFileManagerLayout.minimumWindowHeight(
            isTerminalPaneVisible: true, isHorizontalSplitVisible: true
        )
        #expect(stacked == single + TerminalFileManagerLayout.minimumMainAreaHeight + TerminalFileManagerLayout.dividerWidth)

        let layout = PaneLayoutResolver.verticalPanes(
            totalHeight: 650, dividerHeight: 1, isTerminalVisible: true, displayedTerminalHeight: 450,
            minimumMainHeight: TerminalFileManagerLayout.minimumFileAreaHeight(isHorizontalSplitVisible: true)
        )
        #expect(layout.mainHeight >= TerminalFileManagerLayout.minimumMainAreaHeight * 2 + 1)
    }

    @Test
    func previewWidthUsesCurrentWindowConstraints() {
        let totalWidth: CGFloat = 980.0
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: totalWidth,
            dividerWidth: TerminalFileManagerLayout.dividerWidth,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 486,
            storedPreviewWidth: 320
        )

        #expect(layout.previewWidth >= TerminalFileManagerLayout.minimumPreviewPaneWidth)
        #expect(layout.folderWidth >= TerminalFileManagerLayout.minimumFolderTreeWidth)
        #expect(layout.fileAreaWidth >= TerminalFileManagerLayout.minimumFileAreaWidth(isSplitViewVisible: true))
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == totalWidth)
    }

    @Test
    func mainPaneLayoutDoesNotGrowFolderBeyondStoredWidth() {
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: 1_400,
            dividerWidth: 1,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 220,
            storedPreviewWidth: 320
        )

        #expect(layout.folderWidth == 220)
        #expect(layout.previewWidth == 320)
        #expect(layout.fileAreaWidth == 858)
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == 1_400)
    }

    @Test
    func mainPaneLayoutUsesTransientPreviewWidthDuringWindowResize() {
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: 1_400,
            dividerWidth: 1,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 220,
            storedPreviewWidth: 320,
            displayedPreviewWidth: 520
        )

        #expect(layout.folderWidth == 220)
        #expect(layout.previewWidth == 520)
        #expect(layout.fileAreaWidth == 658)
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == 1_400)
    }

    @Test
    func mainPaneLayoutShrinksPreviewBeforeFolderTree() {
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: 930,
            dividerWidth: 1,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 260,
            storedPreviewWidth: 360
        )

        #expect(layout.folderWidth == 260)
        #expect(layout.previewWidth == 267)
        #expect(layout.fileAreaWidth == TerminalFileManagerLayout.minimumFilePaneWidth * 2 + 1)
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == 930)
    }

    @Test
    func mainPaneLayoutShrinksFolderTreeLast() {
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: 823,
            dividerWidth: 1,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 260,
            storedPreviewWidth: 360
        )

        #expect(layout.previewWidth == TerminalFileManagerLayout.minimumPreviewPaneWidth)
        #expect(layout.folderWidth == 180)
        #expect(layout.fileAreaWidth == TerminalFileManagerLayout.minimumFilePaneWidth * 2 + 1)
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == 823)
    }

    @Test
    func mainPaneLayoutClampsTransientPreviewBeforeShrinkingFolderTree() {
        let layout = PaneLayoutResolver.mainPanes(
            totalWidth: 823,
            dividerWidth: 1,
            isFolderVisible: true,
            isPreviewVisible: true,
            isSplitViewVisible: true,
            storedFolderWidth: 260,
            storedPreviewWidth: 360,
            displayedPreviewWidth: 100
        )

        #expect(layout.previewWidth == TerminalFileManagerLayout.minimumPreviewPaneWidth)
        #expect(layout.folderWidth == TerminalFileManagerLayout.minimumFolderTreeWidth)
        #expect(layout.fileAreaWidth == TerminalFileManagerLayout.minimumFilePaneWidth * 2 + 1)
        #expect(layout.folderWidth + layout.fileAreaWidth + layout.previewWidth + 2 == 823)
    }

    @Test
    @MainActor
    func previewHostWidthStaysStableWhenPaneContentChanges() {
        for isSplitViewVisible in [false, true] {
            let pane = MainPaneSplitView(
                folderContent: AnyView(Color.clear.frame(width: 240, height: 40)),
                fileAreaContent: AnyView(Color.clear.frame(width: 500, height: 40)),
                previewContent: AnyView(Color.clear.frame(width: 320, height: 40)),
                isFolderVisible: true,
                isPreviewVisible: true,
                folderWidth: .constant(220),
                previewWidth: .constant(320),
                isSplitViewVisible: isSplitViewVisible,
                fileAreaMinimumWidth: TerminalFileManagerLayout.minimumFileAreaWidth(
                    isSplitViewVisible: isSplitViewVisible
                ),
                minimumWindowHeight: TerminalFileManagerLayout.minimumWindowHeight(isTerminalPaneVisible: false)
            )
            let coordinator = pane.makeCoordinator()
            let split = MainPaneContainer(frame: NSRect(x: 0, y: 0, width: 1_400, height: 600))
            coordinator.install(in: split)
            let folderHost = coordinator.folderHost!
            let fileAreaHost = coordinator.fileAreaHost!
            let previewHost = coordinator.previewHost!

            let window = NSWindow(
                contentRect: split.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.contentView = split
            defer { window.contentView = nil }
            coordinator.applyResolvedFrames(in: split)
            let initialPreviewFrame = previewHost.frame
            #expect(initialPreviewFrame.width == 320)

            coordinator.updateHost(
                folderHost,
                with: AnyView(Color.clear.frame(width: 1_100, height: 40))
            )
            coordinator.updateHost(
                fileAreaHost,
                with: AnyView(Color.clear.frame(width: 900, height: 40))
            )
            coordinator.updateHost(
                previewHost,
                with: AnyView(Color.clear.frame(width: 1_200, height: 40))
            )

            for host in [folderHost, fileAreaHost, previewHost] {
                #expect(host.sizingOptions.isEmpty)
            }
            #expect(previewHost.frame == initialPreviewFrame)
            split.layoutSubtreeIfNeeded()
            #expect(previewHost.frame == initialPreviewFrame)

            let configuration = PreviewConfigurationStore()
            let shortcuts = ShortcutStore()
            let file = URL(fileURLWithPath: #filePath)
            let folder = file.deletingLastPathComponent()
            for urls in [[file], [folder], [file, folder], []] {
                coordinator.updateHost(previewHost, with: AnyView(
                    PreviewPane(urls: urls, directoryURLs: Set(urls.filter { $0 == folder }.map(\.standardizedFileURL)))
                        .environmentObject(configuration)
                        .environmentObject(shortcuts)
                ))
                split.layoutSubtreeIfNeeded()
                #expect(previewHost.frame == initialPreviewFrame)
            }

            #expect(split.previewDivider.frame.midX == initialPreviewFrame.minX - 0.5)
            #expect(split.folderDivider.frame.midX == folderHost.frame.maxX + 0.5)

            split.setFrameSize(NSSize(width: 800, height: 600))
            #expect(previewHost.frame.maxX == split.bounds.width)
            split.setFrameSize(NSSize(width: 1_400, height: 600))
            #expect(previewHost.frame == initialPreviewFrame)
        }
    }

    @Test
    @MainActor
    func previewDividerDragPersistsIntentionalShrinkAfterInitialClamp() throws {
        for isSplitViewVisible in [false, true] {
            var storedPreviewWidth = 813.0
            let pane = MainPaneSplitView(
                folderContent: AnyView(Color.clear),
                fileAreaContent: AnyView(Color.clear),
                previewContent: AnyView(Color.clear),
                isFolderVisible: true,
                isPreviewVisible: true,
                folderWidth: .constant(180),
                previewWidth: Binding(
                    get: { storedPreviewWidth },
                    set: { storedPreviewWidth = $0 }
                ),
                isSplitViewVisible: isSplitViewVisible,
                fileAreaMinimumWidth: TerminalFileManagerLayout.minimumFileAreaWidth(
                    isSplitViewVisible: isSplitViewVisible
                ),
                minimumWindowHeight: TerminalFileManagerLayout.minimumWindowHeight(isTerminalPaneVisible: false)
            )
            let coordinator = pane.makeCoordinator()
            let split = MainPaneContainer(frame: NSRect(x: 0, y: 0, width: 1_080, height: 600))
            coordinator.install(in: split)
            let previewHost = coordinator.previewHost!

            coordinator.applyResolvedFrames(in: split)
            let clampedPreviewWidth = previewHost.frame.width
            #expect(clampedPreviewWidth < CGFloat(storedPreviewWidth))
            #expect(storedPreviewWidth == 813)

            let window = NSWindow(
                contentRect: split.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.contentView = split
            defer { window.contentView = nil }
            let divider = split.previewDivider
            let start = split.convert(NSPoint(x: divider.frame.midX, y: 100), to: nil)
            func send(_ type: NSEvent.EventType, dx: CGFloat) throws {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: start.x + dx, y: start.y),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                switch type {
                case .leftMouseDown: divider.mouseDown(with: event)
                case .leftMouseDragged: divider.mouseDragged(with: event)
                case .leftMouseUp: divider.mouseUp(with: event)
                default: break
                }
            }

            try send(.leftMouseDown, dx: 0)
            try send(.leftMouseUp, dx: 0)
            #expect(storedPreviewWidth == 813)
            try send(.leftMouseDown, dx: 0)
            try send(.leftMouseDragged, dx: clampedPreviewWidth - 320)
            #expect(previewHost.frame.width == 320)
            try send(.leftMouseUp, dx: clampedPreviewWidth - 320)

            #expect(storedPreviewWidth == 320)
            coordinator.applyResolvedFrames(in: split)
            #expect(previewHost.frame.width == 320)
        }
    }

    @Test
    func fileSplitStartsAtEqualWidths() {
        let split = PaneLayoutResolver.fileSplit(
            totalWidth: 801,
            dividerWidth: 1,
            ratio: 0.5
        )

        #expect(split.leftWidth == 400)
        #expect(split.rightWidth == 400)
        #expect(split.effectiveRatio == 0.5)
        #expect(split.canResize)
    }

    @Test
    func columnWidthsUseLegacyNameWidthFallback() {
        let widths = FileListColumnWidths(rawValue: "", fallbackNameWidth: 480)

        #expect(widths.width(for: .name) == 480)
        #expect(widths.width(for: .size) == Double(FileListColumn.size.defaultWidth))
    }

    @Test
    func nonFinitePersistedColumnWidthsUseDefaults() {
        var widths = FileListColumnWidths(rawValue: "name:nan,size:inf")
        #expect(widths.width(for: .name) == Double(FileListColumn.name.defaultWidth))
        #expect(widths.width(for: .size) == Double(FileListColumn.size.defaultWidth))
        widths.setWidth(-.infinity, for: .name)
        #expect(!widths.rawValue.isEmpty)
    }

    @Test
    func columnWidthsClampAndSerializeAllColumns() {
        var widths = FileListColumnWidths(rawValue: "name:1,size:999", fallbackNameWidth: 320)

        #expect(widths.width(for: .name) == Double(FileListColumn.name.minimumWidth))
        #expect(widths.width(for: .size) == Double(FileListColumn.size.maximumWidth))

        widths.setWidth(72, for: .kind)
        let restored = FileListColumnWidths(rawValue: widths.rawValue, fallbackNameWidth: 320)

        #expect(restored.width(for: .kind) == 72)
        #expect(restored.width(for: .name) == Double(FileListColumn.name.minimumWidth))
        #expect(restored.width(for: .size) == Double(FileListColumn.size.maximumWidth))

        let narrowName = FileListColumnWidths(rawValue: "name:40")
        #expect(narrowName.width(for: .name) == 40)
    }

    @Test
    func dimensionsColumnIsVisibleInDefaultAndExistingConfigurations() {
        let defaults = FileListColumnConfiguration(rawValue: FileListColumnConfiguration.defaultRawValue)
        let existing = FileListColumnConfiguration(rawValue: "name:1,size:1,kind:1")

        #expect(defaults.isVisible(.dimensions))
        #expect(existing.isVisible(.dimensions))
        #expect(FileListColumn.dimensions.sortKey == .dimensions)

        var hiddenDimensions = defaults
        hiddenDimensions.setVisible(false, for: .dimensions)
        let restored = FileListColumnConfiguration(rawValue: hiddenDimensions.rawValue)
        #expect(!restored.isVisible(.dimensions))
    }

    @Test
    func imageDimensionsReadsPixelSizeAndReturnsDashForNonImages() throws {
        let imageURL = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-\(UUID().uuidString).png")
        let textURL = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: imageURL)
            try? FileManager.default.removeItem(at: textURL)
        }

        let context = try #require(CGContext(
            data: nil,
            width: 3,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        try Data("not an image".utf8).write(to: textURL)

        #expect(FileImageDimensions.text(for: imageURL) == "3 × 2")
        #expect(FileImageDimensions.text(for: textURL) == "-")
    }

    @Test
    func fileSplitAppliesCustomRatio() {
        let split = PaneLayoutResolver.fileSplit(
            totalWidth: 1_001,
            dividerWidth: 1,
            ratio: 2.0 / 3.0
        )

        #expect(split.leftWidth == 667)
        #expect(split.rightWidth == 333)
        #expect(abs(split.effectiveRatio - 0.667) < 0.001)
    }

    @Test
    func fileSplitClampsAtRightMinimum() {
        let split = PaneLayoutResolver.fileSplit(
            totalWidth: 601,
            dividerWidth: 1,
            ratio: 0.8
        )

        #expect(split.leftWidth == 400)
        #expect(split.rightWidth == 200)
        #expect(abs(split.effectiveRatio - (2.0 / 3.0)) < 0.001)
    }

    @Test
    func fileSplitClampsAtLeftMinimum() {
        let split = PaneLayoutResolver.fileSplit(
            totalWidth: 601,
            dividerWidth: 1,
            ratio: 0.2
        )

        #expect(split.leftWidth == 200)
        #expect(split.rightWidth == 400)
        #expect(abs(split.effectiveRatio - (1.0 / 3.0)) < 0.001)
    }

    @Test
    func fileSplitRefreshIgnoresTemporaryWidthsAndRounding() {
        var ratio: CGFloat = 0.61
        for width: CGFloat in [586, 0, 300, 587, 586] {
            ratio = PaneLayoutResolver.fileSplitRatioAfterResize(
                totalWidth: width, dividerWidth: 1, ratio: ratio
            )
            #expect(ratio == 0.61)
        }
        #expect(PaneLayoutResolver.fileSplitRatioAfterResize(
            totalWidth: 401, dividerWidth: 1, ratio: ratio
        ) == 0.5)
    }

    @Test
    func fileSplitUsesClampedVisibleRatioForNextWidthChange() {
        let wide = PaneLayoutResolver.fileSplit(
            totalWidth: 1_001,
            dividerWidth: 1,
            ratio: 0.8
        )
        let narrow = PaneLayoutResolver.fileSplit(
            totalWidth: 601,
            dividerWidth: 1,
            ratio: wide.effectiveRatio
        )
        let widenedAgain = PaneLayoutResolver.fileSplit(
            totalWidth: 1_001,
            dividerWidth: 1,
            ratio: narrow.effectiveRatio
        )

        #expect(wide.leftWidth == 800)
        #expect(wide.rightWidth == 200)
        #expect(narrow.leftWidth == 400)
        #expect(narrow.rightWidth == 200)
        #expect(widenedAgain.leftWidth == 667)
        #expect(widenedAgain.rightWidth == 333)
    }

    @Test
    func windowMinimumHeightIncludesTerminalWhenVisible() {
        #expect(
            TerminalFileManagerLayout.minimumWindowHeight(isTerminalPaneVisible: false)
                == TerminalFileManagerLayout.minimumWindowHeight
        )
        #expect(
            TerminalFileManagerLayout.minimumWindowHeight(isTerminalPaneVisible: true)
                == TerminalFileManagerLayout.minimumWindowHeight
                    + TerminalFileManagerLayout.minimumTerminalPaneHeight
                    + TerminalFileManagerLayout.dividerWidth
        )
    }

    @Test
    func verticalPaneLayoutUsesDisplayedTerminalHeight() {
        let layout = PaneLayoutResolver.verticalPanes(
            totalHeight: 700,
            dividerHeight: 1,
            isTerminalVisible: true,
            displayedTerminalHeight: 320
        )

        #expect(layout.terminalHeight == 320)
        #expect(layout.mainHeight == 379)
        #expect(layout.mainHeight + layout.terminalHeight + 1 == 700)
    }

    @Test
    func verticalPaneLayoutClampsTerminalAtMinimumBeforeMainShrinks() {
        let layout = PaneLayoutResolver.verticalPanes(
            totalHeight: 321,
            dividerHeight: 1,
            isTerminalVisible: true,
            displayedTerminalHeight: 20
        )

        #expect(layout.terminalHeight == TerminalFileManagerLayout.minimumTerminalPaneHeight)
        #expect(layout.mainHeight == TerminalFileManagerLayout.minimumMainAreaHeight)
        #expect(layout.mainHeight + layout.terminalHeight + 1 == 321)
    }

    @Test
    func verticalPaneLayoutGivesAllHeightToMainWhenTerminalHidden() {
        let layout = PaneLayoutResolver.verticalPanes(
            totalHeight: 700,
            dividerHeight: 0,
            isTerminalVisible: false,
            displayedTerminalHeight: 320
        )

        #expect(layout.terminalHeight == 0)
        #expect(layout.mainHeight == 700)
    }
}
#endif
