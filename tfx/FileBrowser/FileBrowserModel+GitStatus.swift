#if os(macOS)
import AppKit
import Foundation

extension FileBrowserModel {
    /// Kick off a fresh Git status fetch for `currentDirectory`. Safe to
    /// call repeatedly — a previous in-flight fetch is cancelled before
    /// the new one starts, so only the most recent answer ever lands on
    /// the model.
    ///
    func refreshGitStatus() {
        let directory = currentDirectory.standardizedFileURL
        if gitDiscoveryDirectory != directory {
            gitStatusCancellation?.cancel()
            gitRepositoryIdentity = nil
            isGitRepositoryTrusted = false
            isGitStatusEnabled = true
            gitRepositoryStatus = nil
        }
        // Throttle with a trailing run: `reload()` calls this on
        // every navigation AND on every directory-watcher event
        // (builds, terminal work, log writers), and each call
        // spawns a `git status` process. During write storms that
        // kept a status process running near-continuously. The
        // trailing work item guarantees the *final* state is
        // always fetched, so badges never go permanently stale.
        let minimumInterval: TimeInterval = 1.0
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastGitStatusFetchTime
        if elapsed < minimumInterval {
            guard pendingGitStatusWorkItem == nil else { return }
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingGitStatusWorkItem = nil
                self.performGitStatusFetch()
            }
            pendingGitStatusWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + (minimumInterval - elapsed),
                execute: workItem
            )
            return
        }
        performGitStatusFetch()
    }

    private func performGitStatusFetch() {
        lastGitStatusFetchTime = CFAbsoluteTimeGetCurrent()
        let directory = currentDirectory.standardizedFileURL

        // Cancel any prior fetch *before* spawning the next one so the
        // late answer from the cancelled job is dropped at publish
        // time.
        gitStatusCancellation?.cancel()
        let cancellation = GitStatusCancellation()
        gitStatusCancellation = cancellation

        gitDiscoveryDirectory = directory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let repository = GitRepositoryIdentity.discover(near: directory)
            let trusted = repository.map { GitRepositoryTrustStore.shared.isTrusted($0) } ?? false
            let enabled = repository.map { GitRepositoryTrustStore.shared.isStatusEnabled(for: $0) } ?? true
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled,
                      self.currentDirectory.standardizedFileURL == directory else { return }
                self.gitRepositoryIdentity = repository
                self.isGitRepositoryTrusted = trusted
                self.isGitStatusEnabled = enabled
                if !trusted || !enabled { self.gitRepositoryStatus = nil }
            }

            guard let repository, trusted, enabled, !cancellation.isCancelled else { return }
            let status = GitStatusReader.readStatus(root: repository.root, scope: directory, cancellation: cancellation)
            guard !cancellation.isCancelled else { return }
            let latest = GitRepositoryIdentity.discover(near: directory)
            let stillTrusted = latest.map { GitRepositoryTrustStore.shared.isTrusted($0) } ?? false
            let stillEnabled = latest.map { GitRepositoryTrustStore.shared.isStatusEnabled(for: $0) } ?? true
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled,
                      self.currentDirectory.standardizedFileURL == directory else { return }
                self.gitRepositoryIdentity = latest
                self.isGitRepositoryTrusted = stillTrusted
                self.isGitStatusEnabled = stillEnabled
                self.gitRepositoryStatus = stillTrusted && stillEnabled && latest == repository ? status : nil
            }
        }
    }

    func refreshGitTrustImmediately() {
        gitStatusCancellation?.cancel()
        pendingGitStatusWorkItem?.cancel()
        pendingGitStatusWorkItem = nil
        gitRepositoryStatus = nil
        isGitRepositoryTrusted = false
        performGitStatusFetch()
    }

    func changeGitRepositoryTrust() {
        guard let repository = gitRepositoryIdentity,
              gitDiscoveryDirectory == currentDirectory.standardizedFileURL else { return }
        let store = GitRepositoryTrustStore.shared
        if isGitRepositoryTrusted {
            store.revoke(root: repository.root)
            NotificationCenter.default.post(name: .gitRepositoryTrustDidChange, object: nil)
            return
        }
        guard let gitDirectory = repository.gitDirectory,
              let commonDirectory = repository.commonDirectory, repository.fingerprint != nil else {
            show(GitTrustError.unsupportedMetadata)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Trust Git repository?")
        alert.informativeText = String(localized: "Automatic Git status reads may execute programs configured by this repository. Only approve a repository you trust.\n\nWork tree: \(repository.root.path)\nGit directory: \(gitDirectory.path)")
        if commonDirectory != gitDirectory {
            alert.informativeText += String(localized: "\nCommon Git directory: \(commonDirectory.path)")
        }
        alert.informativeText += "\n\n" + String(localized: "Both approval options expire if Git metadata changes or you revoke trust.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Trust for This Launch"))
        alert.addButton(withTitle: String(localized: "Trust Across Launches"))
        let duration: GitRepositoryTrustStore.ApprovalDuration
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            duration = .session
        case .alertThirdButtonReturn:
            duration = .persistent
        default:
            return
        }
        if !store.approve(repository, duration: duration) {
            show(GitTrustError.metadataChanged)
        }
        NotificationCenter.default.post(name: .gitRepositoryTrustDidChange, object: nil)
    }

    func toggleGitStatus() {
        guard let repository = gitRepositoryIdentity,
              gitDiscoveryDirectory == currentDirectory.standardizedFileURL else { return }
        let store = GitRepositoryTrustStore.shared
        store.setStatusEnabled(!store.isStatusEnabled(for: repository), for: repository)
        NotificationCenter.default.post(name: .gitRepositoryTrustDidChange, object: nil)
    }

    /// Status to surface in the Git column for one file row, or nil when
    /// the directory is non-Git or the file is unchanged.
    func gitStatus(for item: FileItem) -> GitFileStatus? {
        gitRepositoryStatus?.status(for: item.url)
    }

    var isCurrentDirectoryGitRepository: Bool {
        gitDiscoveryDirectory == currentDirectory.standardizedFileURL && gitRepositoryIdentity?.gitDirectory != nil
    }
}

private enum GitTrustError: LocalizedError {
    case unsupportedMetadata
    case metadataChanged

    var errorDescription: String? {
        switch self {
        case .unsupportedMetadata:
            return String(localized: "Git metadata could not be verified. Automatic status requires readable local configuration without includes.")
        case .metadataChanged:
            return String(localized: "Git repository metadata changed during approval. Review the repository and try again.")
        }
    }
}

#endif
