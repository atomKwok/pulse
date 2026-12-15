import AppKit

@testable import PulseCore

enum FontFixtures {
    static var isAvailable: Bool {
        PulseFont.isAvailable
    }

    static var resolvedFontName: String {
        PulseFont.nsFont(size: 12).fontName
    }
}
