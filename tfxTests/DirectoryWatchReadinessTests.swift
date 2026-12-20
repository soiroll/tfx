#if os(macOS)
import Testing
@testable import tfx

struct DirectoryWatchReadinessTests {
    @Test func listingBeforeRegistrationRequiresOneCatchUp() {
        let readiness = DirectoryWatchReadiness()
        readiness.markListingStarted()
        readiness.markListingStarted()
        #expect(readiness.markRegistered())
        #expect(!readiness.markRegistered())
        #expect(readiness.consumeCatchUp())
        #expect(!readiness.consumeCatchUp())
    }

    @Test func newerListingAfterRegistrationSupersedesCatchUp() {
        let readiness = DirectoryWatchReadiness()
        readiness.markListingStarted()
        #expect(readiness.markRegistered())
        readiness.markListingStarted()
        #expect(!readiness.consumeCatchUp())
    }

    @Test func registeredWatcherNeedsNoCatchUpForLaterListings() {
        let readiness = DirectoryWatchReadiness()
        #expect(!readiness.markRegistered())
        readiness.markListingStarted()
        #expect(!readiness.markRegistered())
    }
}
#endif
