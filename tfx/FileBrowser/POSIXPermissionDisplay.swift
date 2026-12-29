#if os(macOS)
import Darwin
import Foundation

enum POSIXPermissionDisplay {
    nonisolated static func format(mode: Int) -> (permissions: String, mode: String) {
        let masked = mode & 0o7777
        var characters: [Character] = []
        for shift in [6, 3, 0] {
            characters.append(masked & (0o4 << shift) != 0 ? "r" : "-")
            characters.append(masked & (0o2 << shift) != 0 ? "w" : "-")
            characters.append(masked & (0o1 << shift) != 0 ? "x" : "-")
        }
        for (index, bit, lower, upper) in [(2, 0o4000, Character("s"), Character("S")), (5, 0o2000, "s", "S"), (8, 0o1000, "t", "T")] {
            if masked & bit != 0 {
                characters[index] = characters[index] == "x" ? lower : upper
            }
        }
        return (String(characters), String(format: "%03o", masked))
    }

    nonisolated static func read(url: URL) -> (permissions: String, mode: String)? {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return nil }
        return format(mode: Int(information.st_mode))
    }
}
#endif
