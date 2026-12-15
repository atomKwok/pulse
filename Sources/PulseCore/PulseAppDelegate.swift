import AppKit

@MainActor
public final class PulseAppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: PulseRuntime?
    private var statusItemController: StatusItemController?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        runtime = PulseRuntime()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if let appIcon = PulseImages.appIcon() {
            NSApplication.shared.applicationIconImage = appIcon
        }

        guard let runtime else { return }
        self.statusItemController = StatusItemController(runtime: runtime)
    }
}
