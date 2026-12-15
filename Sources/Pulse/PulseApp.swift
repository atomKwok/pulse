import PulseCore
import AppKit

@main
enum PulseApp {
    @MainActor private static var appDelegate: PulseAppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = PulseAppDelegate()
        appDelegate = delegate
        app.delegate = delegate

        app.run()
    }
}
