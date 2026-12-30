#if os(macOS)
import SwiftUI

extension TerminalFileManagerView {
    var navigationControls: some View {
        Group {
            Button {
                model.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canGoBack)
            .keyboardShortcut(shortcutStore.info(.goBack))
            .quickHelp("Back", shortcut: shortcutStore.info(.goBack), text: $hoverHelpText)

            Button {
                model.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canGoForward)
            .keyboardShortcut(shortcutStore.info(.goForward))
            .quickHelp("Forward", shortcut: shortcutStore.info(.goForward), text: $hoverHelpText)

            Button {
                model.goUp()
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(shortcutStore.info(.goUp))
            .quickHelp("Parent folder", shortcut: shortcutStore.info(.goUp), text: $hoverHelpText)

            Button {
                model.togglePinnedFolder(model.currentDirectory)
            } label: {
                Image(systemName: model.isFolderPinned(model.currentDirectory) ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(model.isFolderPinned(model.currentDirectory) ? "Unpin current folder" : "Pin current folder")
            .accessibilityLabel(model.isFolderPinned(model.currentDirectory) ? "Unpin current folder" : "Pin current folder")

            FileOperationHistoryMenu(model: model)
        }
    }
}
private struct FileOperationHistoryMenu: View {
    @ObservedObject var model: FileBrowserModel
    @ObservedObject private var history = FileOperationHistoryPresentation.shared

    var body: some View {
        Menu {
            Button("Undo File Operation") { model.undoFileOperation() }
                .disabled(!history.canUndo)
            Button("Redo File Operation") { model.redoFileOperation() }
                .disabled(!history.canRedo)
            Text(history.status)
            if let error = history.logError {
                Divider()
                Text("Operation log failed: \(error)")
                Button("Dismiss log warning") { history.logError = nil }
            }
        } label: {
            if history.logError != nil {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Image(systemName: history.canUndo ? "arrow.uturn.backward" : "arrow.uturn.backward.circle")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(history.logError.map { "Operation log failed: \($0)" } ?? history.status)
    }
}
#endif
