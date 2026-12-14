import AppKit

public enum HostAppOpener {
    @MainActor
    @discardableResult
    public static func open(bundleID: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSLog("Requested application unavailable")
            return false
        }

        do {
            try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            NSLog("Could not open requested application")
            return false
        }
    }
}
