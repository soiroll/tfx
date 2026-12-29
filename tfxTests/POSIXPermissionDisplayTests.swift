#if os(macOS)
import Testing
@testable import tfx

@Suite("POSIX permission display")
struct POSIXPermissionDisplayTests {
    @Test(arguments: [
        (0o644, "rw-r--r--", "644"),
        (0o700, "rwx------", "700"),
        (0o4755, "rwsr-xr-x", "4755"),
        (0o2644, "rw-r-Sr--", "2644"),
        (0o1777, "rwxrwxrwt", "1777"),
        (0o1644, "rw-r--r-T", "1644"),
        (0o100755, "rwxr-xr-x", "755")
    ])
    func formats(mode: Int, permissions: String, octal: String) {
        let result = POSIXPermissionDisplay.format(mode: mode)
        #expect(result.permissions == permissions)
        #expect(result.mode == octal)
    }
}
#endif
