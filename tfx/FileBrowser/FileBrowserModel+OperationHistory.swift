#if os(macOS)
import Foundation

extension FileBrowserModel {
    func showFileOperationLogError(_ message: String) {
        FileOperationHistoryPresentation.shared.logError = message
        // A file-operation failure may already be presented. Keep its error and surface
        // the independent log failure in the shared history menu.
        guard !isShowingError else { return }
        show(NSError(domain: "tfx.OperationLog", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "The file operation result is unchanged. Operation log could not be saved: \(message)"
        ]), title: "Operation log failed")
    }

    func undoFileOperation() { applyFileOperationHistory(redo: false) }
    func redoFileOperation() { applyFileOperationHistory(redo: true) }

    private func applyFileOperationHistory(redo: Bool) {
        guard !FileOperationRegistry.shared.hasActiveOperation else {
            show(SafeFileCopierError.operationBusy)
            return
        }
        guard FileOperationRegistry.shared.beginPreparation() else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try FileOperationHistory.shared.apply(redo: redo) }
            DispatchQueue.main.async {
                FileOperationRegistry.shared.endPreparation()
                switch outcome {
                case .success(let applied):
                    self.notifyDirectoriesChanged(Array(Set(applied.receipts.flatMap {
                        [$0.source.deletingLastPathComponent(), $0.destination.deletingLastPathComponent()]
                    })))
                    if let logError = applied.logError { self.showFileOperationLogError(logError) }
                case .failure(let error):
                    if let directories = (error as NSError).userInfo["affectedDirectories"] as? [URL] {
                        self.notifyDirectoriesChanged(directories)
                    }
                    self.show(error)
                    if let logError = (error as NSError).userInfo["operationLogError"] as? String {
                        self.showFileOperationLogError(logError)
                    }
                }
                self.reload()
            }
        }
    }
}
#endif
