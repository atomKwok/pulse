import SwiftUI
#if SIGNED_UPDATES
import Sparkle
#endif

@MainActor
final class UpdateService {
    #if SIGNED_UPDATES
    let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif
}

struct UpdateSettings: View {
    let service: UpdateService
    @State private var automatic = false

    var body: some View {
        #if SIGNED_UPDATES
        Toggle("Automatically check for updates", isOn: $automatic)
            .onAppear { automatic = service.controller.updater.automaticallyChecksForUpdates }
            .onChange(of: automatic) { _, value in
                service.controller.updater.automaticallyChecksForUpdates = value
            }
        Button("Check for updates…") { service.controller.checkForUpdates(nil) }
        if let url = Bundle.main.url(forResource: "Sparkle-License", withExtension: "txt") {
            Button("Update framework license") { NSWorkspace.shared.open(url) }
        }
        #else
        Text("Update checks are disabled in this build. Install a newer build manually.")
            .foregroundStyle(.secondary)
        #endif
    }
}
