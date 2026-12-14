import AppKit
import CoreText
import SwiftUI

enum AgentPulseFont {
    static let postScriptName = "BricolageGrotesque-14ptMedium"
    static let isAvailable: Bool = {
        for weight in ["Medium", "Bold"] {
            let name = "BricolageGrotesque-" + weight
            let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Resources/\(name).ttf")
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return NSFont(name: postScriptName, size: 12) != nil
    }()

    static func nsFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let bold = weight.rawValue >= NSFont.Weight.semibold.rawValue || size >= 15
        if isAvailable, let font = NSFont(name: bold ? "BricolageGrotesque-14ptBold" : postScriptName, size: size) {
            return font
        }
        return .systemFont(ofSize: size, weight: weight)
    }
}

extension View {
    func agentPulseFont(size: CGFloat, weight: NSFont.Weight = .regular) -> some View {
        font(Font(AgentPulseFont.nsFont(size: size, weight: weight)))
    }
}
