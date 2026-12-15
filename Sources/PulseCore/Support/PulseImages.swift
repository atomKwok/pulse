import AppKit

enum PulseImages {
    // Size the SVG before SwiftUI rasterizes it at the display scale.
    static let panelIcon = appIcon(size: NSSize(width: 48, height: 48))

    static func appIcon(size: NSSize? = nil) -> NSImage? {
        resourceImage(
            named: "pulse-icon",
            extension: "svg",
            size: size,
            accessibilityDescription: "Pulse"
        )
    }

    private static let symbols = Dictionary(uniqueKeysWithValues: AgentKind.allCases.compactMap { agent in
        resourceImage(named: agent.rawValue + "-logo", extension: "svg", size: NSSize(width: 64, height: 64))
            .map { (agent, $0) }
    })

    static func symbol(for agent: AgentKind) -> NSImage? {
        symbols[agent]
    }

    private static func resourceImage(
        named name: String,
        extension fileExtension: String,
        size: NSSize?,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        let urls = [
            Bundle.main.url(forResource: name, withExtension: fileExtension),
            sourceResourceURL(named: name, extension: fileExtension)
        ].compactMap { $0 }

        for url in urls {
            guard let image = NSImage(contentsOf: url) else {
                continue
            }

            if let size {
                image.size = size
            }
            image.accessibilityDescription = accessibilityDescription
            return image
        }

        return nil
    }

    private static func sourceResourceURL(named name: String, extension fileExtension: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("\(name).\(fileExtension)")
    }
}
