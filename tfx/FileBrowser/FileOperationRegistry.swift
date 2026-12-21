#if os(macOS)
import AppKit
import Foundation
import Combine

/// Process-wide ownership of queued and running transfers and their recent results.
/// Registration and completion run on the main thread. The lock protects admission
/// and snapshots, and published UI state is updated after releasing the lock.
/// Closing a pane leaves its jobs registered until their worker completes.
final class FileOperationRegistry: ObservableObject, @unchecked Sendable {
    static let shared = FileOperationRegistry()

    @Published private(set) var visibleOperations: [FileOperationProgressViewModel] = []
    private let lock = NSLock()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tfx.fileOperations"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var terminationApplication: NSApplication?
    private var pendingPreparations = 0
    private(set) var history: [FileOperationProgressViewModel] = []
    private var operations: [ObjectIdentifier: FileOperationProgressViewModel] = [:]

    var hasActiveOperation: Bool {
        lock.lock(); defer { lock.unlock() }
        return !operations.isEmpty || pendingPreparations > 0
    }

    func register(_ operation: FileOperationProgressViewModel) {
        lock.lock()
        operations[ObjectIdentifier(operation)] = operation
        let snapshot = Array(operations.values) + history
        lock.unlock()
        visibleOperations = snapshot
    }

    func unregister(_ operation: FileOperationProgressViewModel) {
        lock.lock()
        guard operations.removeValue(forKey: ObjectIdentifier(operation)) != nil else {
            lock.unlock()
            return
        }
        if !history.contains(where: { $0 === operation }) {
            history.append(operation)
            if history.count > 100 { history.removeFirst(history.count - 100) }
        }
        let snapshot = Array(operations.values) + history
        let application = operations.isEmpty && pendingPreparations == 0 ? terminationApplication : nil
        if application != nil { terminationApplication = nil }
        lock.unlock()
        visibleOperations = snapshot
        application?.reply(toApplicationShouldTerminate: true)
    }

    func dismissFinished() {
        lock.lock()
        history.removeAll()
        let snapshot = Array(operations.values)
        lock.unlock()
        visibleOperations = snapshot
    }

    /// Admission is checked on the main thread before retaining a job's requests.
    func canAcceptOperation() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return terminationApplication == nil && operations.count < 34
    }

    func beginPreparation() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard terminationApplication == nil, pendingPreparations < 32 else { return false }
        pendingPreparations += 1
        return true
    }

    func endPreparation() {
        lock.lock()
        pendingPreparations -= 1
        let application = operations.isEmpty && pendingPreparations == 0 ? terminationApplication : nil
        if application != nil { terminationApplication = nil }
        lock.unlock()
        application?.reply(toApplicationShouldTerminate: true)
    }

    var isTerminating: Bool {
        lock.lock(); defer { lock.unlock() }
        return terminationApplication != nil
    }

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        queue.addOperation(work)
    }

    func cancelAll() {
        lock.lock()
        let snapshot = Array(operations.values)
        lock.unlock()
        for op in snapshot {
            op.cancel()
        }
    }

    /// Keep the process alive until cancellation reaches a safe boundary.
    func handleApplicationTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard hasActiveOperation else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "A file operation is in progress")
        alert.informativeText = String(localized: "Cancel operations and quit after files are safely preserved?")
        alert.addButton(withTitle: String(localized: "Cancel Operations and Quit"))
        alert.addButton(withTitle: String(localized: "Keep Running"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        lock.lock()
        terminationApplication = application
        let active = !operations.isEmpty || pendingPreparations > 0
        if !active { terminationApplication = nil }
        lock.unlock()
        guard active else { return .terminateNow }
        cancelAll()
        return .terminateLater
    }
}

#endif
