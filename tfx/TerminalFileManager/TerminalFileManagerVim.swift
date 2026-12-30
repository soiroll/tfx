#if os(macOS)
import AppKit

extension TerminalFileManagerView {
    func openEditorOrPreview() {
        guard editorSession.close(), let item = activeModel.primarySelectedItem, item.name != ".." else { return }
        guard activeModel.selectedItems.count == 1, let document = try? EditorDocument.open(item.url) else {
            showQuickPreview()
            return
        }
        let models = visiblePaneIDs.map { modelForPane($0) }
        editorSession.didSave = { models.forEach { $0.reload() } }
        editorCoversAllPanes = previewConfigurationStore.configuration.quickPreviewScope.coversAllPanes(isEditor: true)
        editorSession.open(document, pane: activePane)
    }

    func showQuickPreview() {
        guard editorSession.close() else { return }
        quickPreviewPaneID = activePane
        quickPreviewCoversAllPanes = previewConfigurationStore.configuration.quickPreviewScope.coversAllPanes(isEditor: false)
        isQuickPreviewPresented = true
    }

    func handleVimKey(_ event: NSEvent) -> Bool {
        guard activeArea == .files, vimEnabled else { vimPending = ""; return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        let key = event.characters ?? ""
        if flags == .control, event.charactersIgnoringModifiers == "r" { activeModel.redoFileOperation(); return true }
        guard flags.isEmpty else { vimPending = ""; return false }
        if let time = vimPendingTime, Date().timeIntervalSince(time) > 1 { vimPending = "" }
        let input = vimPending + key
        vimPending = ""
        switch input {
        case "g", "d", "y": vimPending = key; vimPendingTime = Date()
        case "h": activeModel.goUp()
        case "l":
            if let item = activeModel.primarySelectedItem, item.isDirectory { activeModel.navigate(to: item.url) }
        case "j": activeModel.moveFileSelection(delta: 1)
        case "k": activeModel.moveFileSelection(delta: -1)
        case "gg":
            if let item = activeModel.items.first { activeModel.select(item) }
        case "G":
            if let item = activeModel.items.last { activeModel.select(item) }
        case "yy": activeModel.copySelectedItems()
        case "x": activeModel.cutSelectedItems()
        case "p": activeModel.pasteItems()
        case "dd": activeModel.moveSelectedItemsToTrash()
        case "r": activeModel.renameSelectedItem()
        case "o": activeModel.createFile()
        case "u": activeModel.undoFileOperation()
        case "gt": selectAdjacentTab(delta: 1)
        case "gT": selectAdjacentTab(delta: -1)
        case "/": isSearchFocused = true
        default:
            if input.count > key.count { return handleVimKey(event) }
            return false
        }
        return true
    }
}
#endif
