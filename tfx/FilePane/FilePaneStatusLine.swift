#if os(macOS)
import SwiftUI

struct FilePaneStatusLine: View {
    @ObservedObject var model: FileBrowserModel
    @ObservedObject private var operationHistory = FileOperationHistoryPresentation.shared
    let isKeyboardTarget: Bool
    let activate: () -> Void
    /// True after the model has been loading long enough that a hint is
    /// worth showing. Driven by a `Task`-based delay below so a snappy
    /// local load does not flicker the indicator.
    @State private var showsLoadingHint = false
    @State private var loadingHintTask: Task<Void, Never>?
    @Environment(\.design) private var design
    @Environment(\.theme) private var theme

    var body: some View {
        // EVERY child of FilePane (including this status line) must
        // be shrinkable, because SwiftUI's `.frame(width: paneWidth)`
        // is only a *proposal*: if any descendant's intrinsic minimum
        // is larger than the proposed width, the pane overflows the
        // proposal and draws on top of adjacent panes (erasing their
        // active borders). The previous `.fixedSize(horizontal: true)`
        // on the middle status texts made this status line claim a
        // ~200pt minimum, which forced the whole file pane wider than
        // the layout allowed at the window's minimum width.
        //
        // Now every Text uses `.lineLimit(1).truncationMode(.tail)`
        // and the side texts keep their flexible `maxWidth: .infinity`
        // wrappers, so the row gracefully truncates from the right
        // when the pane is narrow.
        HStack(spacing: 6) {
            statusText
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Text("| Free \(model.availableCapacityText)")
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if model.isGitRepositoryTrusted {
                Button {
                    model.changeGitRepositoryTrust()
                } label: {
                    if let gitStatus = model.gitRepositoryStatus {
                        Label(gitStatus.branchDisplayText, systemImage: "lock.open")
                    } else {
                        Label("Git Status On", systemImage: "lock.open")
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .buttonStyle(.plain)
                .help("Revoke Git Repository Trust")
                .accessibilityLabel("Revoke Git Repository Trust")
                .layoutPriority(1)
            } else if model.gitRepositoryIdentity != nil && !model.isGitRepositoryTrusted {
                Button {
                    model.changeGitRepositoryTrust()
                } label: {
                    Label("Trust Git…", systemImage: "lock.shield")
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Review this repository before enabling automatic Git status")
                .layoutPriority(1)
            }
            if model.selectionCount > 0 {
                Text("| \(model.selectionCount) selected")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
            Menu {
                Button("Undo File Operation") { model.undoFileOperation() }
                    .disabled(!operationHistory.canUndo)
                Button("Redo File Operation") { model.redoFileOperation() }
                    .disabled(!operationHistory.canRedo)
                Text(operationHistory.status)
                if let logError = operationHistory.logError {
                    Divider()
                    Text("Operation log failed: \(logError)")
                    Button("Dismiss log warning") { operationHistory.logError = nil }
                }
            } label: {
                if operationHistory.logError != nil {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    Image(systemName: operationHistory.canUndo ? "arrow.uturn.backward" : "arrow.uturn.backward.circle")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(operationHistory.logError.map { "Operation log failed: \($0)" } ?? operationHistory.status)
            primarySelectionText
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }
        .font(design.fonts.swiftUIFont(for: .statusLine))
        .foregroundStyle(isKeyboardTarget ? theme.statusLineForegroundActive : theme.statusLineForegroundInactive)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.statusLineBackground.opacity(design.opacity.background))
        .contentShape(Rectangle())
        .onTapGesture {
            activate()
        }
        .onChange(of: model.isLoadingDirectory, initial: true) { _, isLoading in
            updateLoadingHint(isLoading: isLoading)
        }
    }

    private var statusText: Text {
        // The active type-ahead prefix takes precedence: it is
        // transient (clears after the type-ahead window closes) and
        // the user needs to see what has been typed to know where the
        // jump-to-name search currently stands.
        if !model.typeSelectDisplay.isEmpty {
            Text("Find: \(model.typeSelectDisplay)")
        } else if showsLoadingHint && model.isLoadingDirectory {
            Text("Loading…")
        } else if let subfolderSearchStatusText = model.subfolderSearchStatusText {
            Text(subfolderSearchStatusText)
        } else {
            Text("\(model.items.count) of \(model.allItemCount) items")
        }
    }

    private var primarySelectionText: Text {
        if let path = model.primarySelectedItem?.url.path(percentEncoded: false) {
            Text(path)
        } else {
            Text("No selection")
        }
    }

    private func updateLoadingHint(isLoading: Bool) {
        Task { @MainActor in
            await Task.yield()
            loadingHintTask?.cancel()
            if isLoading {
                let task = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled, !showsLoadingHint {
                        showsLoadingHint = true
                    }
                }
                loadingHintTask = task
            } else if showsLoadingHint {
                showsLoadingHint = false
            }
        }
    }
}
#endif
