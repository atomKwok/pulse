import AppKit

@MainActor
public final class AgentPulseAppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: AgentPulseRuntime?
    private var statusItemController: StatusItemController?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        runtime = AgentPulseRuntime()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if let appIcon = AgentPulseImages.appIcon() {
            NSApplication.shared.applicationIconImage = appIcon
        }

        guard let runtime else { return }
        self.statusItemController = StatusItemController(runtime: runtime)
    }
}
