#if os(macOS)
import SwiftUI

struct FileSplitDragStart {
    let availableWidth: CGFloat
    let ratio: CGFloat
}

extension TerminalFileManagerView {
    @ViewBuilder
    var fileArea: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let height = max(0, geometry.size.height)
            let dividerWidth = TerminalFileManagerLayout.dividerWidth
            if isSplitViewVisible {
                let splitLayout = PaneLayoutResolver.fileSplit(
                    totalWidth: width,
                    dividerWidth: dividerWidth,
                    ratio: fileSplitRatio
                )
                HStack(spacing: 0) {
                    fileColumn(visiblePaneIDs.filter { !$0.isRightColumn }, height: height)
                        .frame(width: splitLayout.leftWidth)

                    FileSplitDragHandle(
                        canResize: splitLayout.canResize,
                        onStarted: {
                            fileSplitDragStart = FileSplitDragStart(
                                availableWidth: max(0, width - dividerWidth),
                                ratio: splitLayout.effectiveRatio
                            )
                        },
                        onChanged: { translation in
                            updateFileSplitRatio(
                                translation: translation,
                                totalWidth: width,
                                dividerWidth: dividerWidth
                            )
                        },
                        onEnded: {
                            fileSplitDragStart = nil
                        }
                    )
                    .frame(width: dividerWidth, height: height)

                    fileColumn(visiblePaneIDs.filter(\.isRightColumn), height: height)
                        .frame(width: splitLayout.rightWidth)
                }
                .frame(width: width, height: height)
                .clipped()
                .onChange(of: width) { _, width in
                    let ratio = PaneLayoutResolver.fileSplitRatioAfterResize(
                        totalWidth: width, dividerWidth: dividerWidth, ratio: fileSplitRatio
                    )
                    if ratio != fileSplitRatio { fileSplitRatio = ratio }
                }
            } else {
                fileColumn(visiblePaneIDs, height: height)
                    .frame(width: width)
                    .clipped()
            }
        }
        .overlay {
            if editorSession.document != nil && editorCoversAllPanes {
                editorView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.fileListBackground)
            } else if isQuickPreviewPresented && quickPreviewCoversAllPanes {
                quickPreviewView
            }
        }
    }

    private var editorView: some View {
        VimEditorView(
            session: editorSession,
            activate: { activateEditorPane() },
            cycleFocus: { cycleKeyboardFocus(reverse: $0) }
        )
    }

    private var quickPreviewView: some View {
        QuickPreviewOverlay(items: modelForPane(quickPreviewPaneID).selectedItems) {
            isQuickPreviewPresented = false
        }
    }

    @ViewBuilder
    private func fileColumn(_ panes: [BrowserPaneID], height: CGFloat) -> some View {
        if panes.count == 2 {
            let dividerHeight = min(height, TerminalFileManagerLayout.dividerWidth)
            let rowHeight = (height - dividerHeight) / 2
            VStack(spacing: 0) {
                filePane(panes[0])
                    .frame(height: rowHeight)
                    .clipped()
                Rectangle()
                    .fill(theme.paneBorderInactive)
                    .frame(height: dividerHeight)
                filePane(panes[1])
                    .frame(height: rowHeight)
                    .clipped()
            }
        } else if let pane = panes.first {
            filePane(pane)
                .frame(maxWidth: .infinity)
                .frame(height: height)
        }
    }

    func updateFileSplitRatio(
        translation: Double,
        totalWidth: CGFloat,
        dividerWidth: CGFloat
    ) {
        let availableWidth = max(0, totalWidth - dividerWidth)
        guard availableWidth > TerminalFileManagerLayout.minimumFilePaneWidth * 2 else { return }

        let start = fileSplitDragStart ?? FileSplitDragStart(
            availableWidth: availableWidth,
            ratio: PaneLayoutResolver.fileSplit(
                totalWidth: totalWidth,
                dividerWidth: dividerWidth,
                ratio: fileSplitRatio
            ).effectiveRatio
        )
        if fileSplitDragStart == nil {
            fileSplitDragStart = start
        }

        let minimum = TerminalFileManagerLayout.minimumFilePaneWidth
        let proposedLeftWidth = start.availableWidth * start.ratio + CGFloat(translation)
        let clampedLeftWidth = min(max(proposedLeftWidth, minimum), availableWidth - minimum)
        fileSplitRatio = clampedLeftWidth / availableWidth
    }

    func filePane(_ paneID: BrowserPaneID) -> some View {
        let paneModel = modelForPane(paneID)

        return VStack(spacing: 0) {
            if tabs(for: paneID).count >= 2 {
                filePaneTabStrip(paneID)
            }

            if !editorCoversAllPanes && editorSession.document != nil && editorSession.paneID == paneID {
                editorView
            } else {
            FilePane(
                model: paneModel,
                paneID: paneID,
                isActivePane: activePane == paneID,
                isKeyboardTarget: activePane == paneID && activeArea == .files,
                isListingCovered: (editorSession.document != nil && editorCoversAllPanes) || (isQuickPreviewPresented && (quickPreviewCoversAllPanes || quickPreviewPaneID == paneID)),
                columnWidths: fileColumnWidthsBinding(for: paneID),
                columnConfiguration: FileListColumnConfiguration(rawValue: fileColumnConfigurationRaw),
                activate: {
                    activePane = paneID
                    activeArea = .files
                },
                executeUserCommand: { command, selection in
                    activePane = paneID
                    activeArea = .files
                    executeUserCommand(command, selection: selection, in: paneModel)
                },
                reloadRelatedPanes: reloadAllPanes
            )
            }
        }
        .id(paneID)
        .overlay {
            if isQuickPreviewPresented && !quickPreviewCoversAllPanes && quickPreviewPaneID == paneID {
                quickPreviewView
            }
        }
        .onAppear {
            let session = editorSession
            paneModel.canLeaveEditor = { [weak session] in session?.close(ifOwning: paneID) ?? true }
        }
    }

    func fileColumnWidthsBinding(for paneID: BrowserPaneID) -> Binding<FileListColumnWidths> {
        if paneID == .left || paneID == .bottomLeft {
            return Binding(
                get: {
                    FileListColumnWidths(
                        rawValue: fileColumnWidthsRaw,
                        fallbackNameWidth: fileNameColumnWidth
                    )
                },
                set: { newValue in
                    fileColumnWidthsRaw = newValue.rawValue
                    fileNameColumnWidth = newValue.width(for: .name)
                }
            )
        }

        return Binding(
            get: { rightFileColumnWidths },
            set: { rightFileColumnWidths = $0 }
        )
    }

    func filePaneTabStrip(_ paneID: BrowserPaneID) -> some View {
        let paneTabs = tabs(for: paneID)
        let activeID = activeTabID(for: paneID)
        let isPaneActive = activePane == paneID

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(paneTabs) { tab in
                    HStack(spacing: 4) {
                        Button {
                            switchToTab(tab, in: paneID)
                        } label: {
                            Text(tabTitle(for: tab.directory))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 72, maxWidth: 144, minHeight: 24, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .help(tab.directory.path)

                        if shouldShowCloseButton(forTabID: tab.id, activeID: activeID, tabCount: paneTabs.count) {
                            Button {
                                closeActiveTab(in: paneID)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .frame(width: 14, height: 24)
                            }
                            .buttonStyle(.plain)
                            .help("Close Tab")
                        }
                    }
                    .font(design.fonts.swiftUIFont(for: .caption))
                    .foregroundStyle(tab.id == activeID ? theme.folderTreeSelectedForeground : theme.secondaryForeground)
                    .padding(.horizontal, 8)
                    .background(tab.id == activeID ? theme.titleBarBackgroundActive : theme.headerBackground)
                }

                Button {
                    openNewTab(in: paneID)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 24)
                        .foregroundStyle(theme.headerForeground)
                }
                .buttonStyle(.plain)
                .help("New Tab")
            }
        }
        .frame(height: 25)
        .background(theme.headerBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(isPaneActive ? theme.paneBorderActive : theme.paneBorderInactive)
                .frame(height: 1)
        }
    }

    func shouldShowCloseButton(forTabID tabID: FilePaneTab.ID, activeID: FilePaneTab.ID, tabCount: Int) -> Bool {
        tabID == activeID && (tabCount > 1 || visiblePaneIDs.count == 2)
    }

    func tabTitle(for directory: URL) -> String {
        let name = directory.lastPathComponent
        return name.isEmpty ? "/" : name
    }
}

#endif
