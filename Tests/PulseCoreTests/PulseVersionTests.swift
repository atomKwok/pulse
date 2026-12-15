import Testing
@testable import PulseCore

@Suite struct PulseVersionTests {
    @Test func usesBundleVersion() {
        #expect(PulseVersion.resolved(bundleVersion: "1.2.3") == "1.2.3")
    }

    @Test func trimsBundleVersion() {
        #expect(PulseVersion.resolved(bundleVersion: " 1.2.3\n") == "1.2.3")
    }

    @Test func fallsBackForMissingBundleVersion() {
        #expect(PulseVersion.resolved(bundleVersion: nil) == "development")
        #expect(PulseVersion.resolved(bundleVersion: "  ") == "development")
    }
}
