import Testing

@testable import PulseCore

@Suite struct PulseFontTests {
    @Test func customFontRegistersAndResolves() {
        #expect(FontFixtures.isAvailable)
        #expect(FontFixtures.resolvedFontName == "BricolageGrotesque-14ptMedium")
    }
}
