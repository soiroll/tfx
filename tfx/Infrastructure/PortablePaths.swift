#if os(macOS)
import Foundation

/// Locations for app-owned files that travel with the application bundle.
nonisolated enum PortablePaths {
    /// The directory beside `tfx.app`, matching the location used by
    /// `config.toml` and user scripts.
    static func directory(bundleURL: URL = Bundle.main.bundleURL) -> URL {
        bundleURL.deletingLastPathComponent()
    }
}
#endif
