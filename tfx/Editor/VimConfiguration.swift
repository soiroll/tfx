#if os(macOS)
import Foundation

enum VimConfiguration {
    static let reloadNotification = Notification.Name("tfx.vimConfigurationReload")
    static func loadEnabled() -> Bool {
        guard let source = try? DesignConfigurationLoader.loadSource() else { return true }
        var section = ""
        for line in source.components(separatedBy: .newlines) {
            let line = line.split(separator: "#", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if line.hasPrefix("[") && line.hasSuffix("]") { section = String(line.dropFirst().dropLast()); continue }
            guard section == "vim" else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 && parts[0] == "enabled" { return parts[1] != "false" }
        }
        return true
    }
}
#endif
