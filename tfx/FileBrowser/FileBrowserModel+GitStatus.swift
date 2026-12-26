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
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled,
                      self.currentDirectory.standardizedFileURL == directory else { return }
                self.gitRepositoryIdentity = repository
                self.isGitRepositoryTrusted = trusted
                if !trusted { self.gitRepositoryStatus = nil }
            }

            guard let repository, trusted, !cancellation.isCancelled else { return }
            let status = GitStatusReader.readStatus(root: repository.root, scope: directory, cancellation: cancellation)
            guard !cancellation.isCancelled else { return }
            let latest = GitRepositoryIdentity.discover(near: directory)
            let stillTrusted = latest.map { GitRepositoryTrustStore.shared.isTrusted($0) } ?? false
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancellation.isCancelled,
                      self.currentDirectory.standardizedFileURL == directory else { return }
                self.gitRepositoryIdentity = latest
                self.isGitRepositoryTrusted = stillTrusted
                self.gitRepositoryStatus = stillTrusted && latest == repository ? status : nil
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
        alert.messageText = String(localized: "Enable Automatic Git Status?")
        alert.informativeText = [
            String(localized: "Only approve a repository you created or whose contents and local metadata you genuinely trust."),
            String(localized: "Automatic Git status supports ordinary, user-owned repositories on fixed internal storage with a real .git directory. Linked worktrees, external Git metadata, nested repositories, and nested mounts are rejected."),
            String(localized: "tfx checks Apple signatures and SHA-256 for Git from fixed, protected CLT or Xcode paths before launch. It never runs the /usr/bin/git shim or an unverified executable. Includes, filters, and helpers are rejected; Git protocols and lazy fetching are disabled."),
            String(localized: "Git runs without OS isolation. Process-group cancellation can race or miss descendants that escape the group. This approval affects automatic file-list status only; terminal and user-run Git commands are unchanged."),
            "\(String(localized: "Work tree:")) \(repository.root.path)\n\(String(localized: "Git directory:")) \(gitDirectory.path)"
        ].joined(separator: "\n\n")
        if commonDirectory != gitDirectory {
            alert.informativeText += "\n\(String(localized: "Common Git directory:")) \(commonDirectory.path)"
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

    /// Status to surface in the Git column for one file row, or nil when
    /// the directory is non-Git or the file is unchanged.
    func gitStatus(for item: FileItem) -> GitFileStatus? {
        gitRepositoryStatus?.status(for: item.url)
    }

    var isCurrentDirectoryGitRepository: Bool {
        // User-command visibility is independent of automatic status support.
        // A linked worktree may be a valid Git repository for user-invoked
        // commands even though automatic status rejects its external metadata.
        gitDiscoveryDirectory == currentDirectory.standardizedFileURL && gitRepositoryIdentity != nil
    }
}

private enum GitTrustError: LocalizedError {
    case unsupportedMetadata
    case metadataChanged

    var errorDescription: String? {
        switch self {
        case .unsupportedMetadata:
            return String(localized: "Automatic Git status is unavailable for this repository. It requires a user-owned local repository on fixed internal storage with a real .git directory, acceptable ownership and ACLs on its path, no linked objects, external Git metadata, nested repositories, or nested mounts, and readable allowlisted configuration.")
        case .metadataChanged:
            return String(localized: "Git repository metadata changed during approval. Trust was not saved. Review the repository and try again.")
        }
    }
}

#endif
