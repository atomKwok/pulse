import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let runtime: PulseRuntime
    private let statusItem: NSStatusItem
    private var statusItemView: NSStatusBarButton? { statusItem.button }
    private var popoverPanel: AnchoredPopoverPanel?
    private var popoverHostingController: NSHostingController<AnyView>?
    private var settingsWindowController: NSWindowController?
    private var pinnedPanel: PinnedOverlayPanel?
    private var pinnedHostingController: NSHostingController<AnyView>?
    private var hotKey: GlobalHotKey?
    private var cancellables: Set<AnyCancellable> = []
    private var globalClickMonitor: Any?
    private var appResignObserver: NSObjectProtocol?
    private var popoverPresentationID: UUID?
    private var isStatusItemUpdatePending = false
    private var lastLayout: [PanelLayout] = []
    private var renderedStatusItemState: StatusItemVisualState?

    init(runtime: PulseRuntime) {
        self.runtime = runtime
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        super.init()

        configureStatusItem()
        configurePopover()
        #if !PANEL_PROBE
        configureHotKey()
        #endif
        bindUpdates()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification))
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.resizeVisibleSurfaces() }
            }
            .store(in: &cancellables)
        updateStatusItem()
    }

    isolated deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
        }
    }

    private func configureStatusItem() {
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem.button?.setAccessibilityLabel("Pulse")
    }

    private func configurePopover() {
        let rootView = AnyView(DropdownPopoverSurface(content: makePopoverDropdownView()))
        let hostingController = NSHostingController(rootView: rootView)
        // We size the surfaces explicitly before showing them; automatic
        // preferred-size updates would resize the window *after* it has been
        // positioned, growing it upward past the menu bar.
        hostingController.sizingOptions = []
        popoverHostingController = hostingController
        popoverPanel = AnchoredPopoverPanel(contentViewController: hostingController)
    }

    private func makeDropdownView(dismiss: @escaping () -> Void) -> AgentStatusPanel {
        AgentStatusPanel(
            store: runtime.store,
            usageStore: runtime.usageStore,
            appearance: runtime.appearance,
            activeAgentSettings: runtime.activeAgentSettings,
            appLauncher: runtime.appLauncher,
            openSettings: { [weak self] in
                self?.showSettingsWindow()
            },
            resize: { [weak self] in
                // Keep the old content onscreen until the disclosure and frame change can flush together.
                if let panel = self?.popoverPanel, panel.isVisible { panel.disableScreenUpdatesUntilFlush() }
                if let panel = self?.pinnedPanel, panel.isVisible { panel.disableScreenUpdatesUntilFlush() }
                self?.resizeVisibleSurfaces()
            },
            dismiss: dismiss, refreshAll: { [weak self] in self?.runtime.refreshAll() }
        )
    }

    private func configureHotKey() {
        hotKey = GlobalHotKey { [weak self] in
            self?.togglePinnedPanel()
        }
        applyHotkeyShortcut()

        runtime.hotkeySettings.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.applyHotkeyShortcut()
                }
            }
            .store(in: &cancellables)
    }

    private func applyHotkeyShortcut() {
        let shortcut = runtime.hotkeySettings.shortcut
        hotKey?.register(keyCode: UInt32(shortcut.keyCode), modifiers: shortcut.carbonModifiers)
    }

    private func bindUpdates() {
        for publisher in [
            runtime.objectWillChange,
            runtime.store.objectWillChange,
            runtime.usageStore.objectWillChange,
            runtime.appearance.objectWillChange,
            runtime.activeAgentSettings.objectWillChange,
            runtime.appLauncher.objectWillChange,
        ] {
            publisher
                .sink { [weak self] _ in
                    self?.scheduleStatusItemUpdate()
                }
                .store(in: &cancellables)
        }
    }

    private func resizeVisibleSurfaces() {
        if let panel = popoverPanel, panel.isVisible {
            positionPopoverPanel(panel, size: dropdownContentSize(for: popoverHostingController))
        }
        if let panel = pinnedPanel, panel.isVisible {
            let screen = panel.screen ?? statusItemView?.window?.screen ?? NSScreen.main
            let size = dropdownContentSize(for: pinnedHostingController, screen: screen)
            let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            let frame = PanelBounds.frame(size: size, topLeft: topLeft, visible: screen?.visibleFrame)
            applyFrame(frame, to: panel)
        }
    }

    // Changing size first would briefly move the top edge of a bottom-anchored AppKit window.
    private func applyFrame(_ frame: NSRect, to panel: NSPanel) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true, animate: false)
    }

    private func scheduleStatusItemUpdate() {
        guard !isStatusItemUpdatePending else {
            return
        }

        isStatusItemUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            self.isStatusItemUpdatePending = false
            self.updateStatusItem()
            let layout = self.runtime.activeAgentSettings.activeAgents.map { agent in
                PanelLayout(agent: agent,
                    count: min(4, self.runtime.store.snapshots[agent]?.sessions.count ?? 0),
                    usage: self.runtime.usageStore.snapshot(for: agent),
                    unavailable: self.runtime.appLauncher.unavailableAgents.contains(agent))
            }
            if layout != self.lastLayout {
                self.lastLayout = layout
                self.resizeVisibleSurfaces()
            }
        }
    }

    private func updateStatusItem() {
        guard let statusItemView else {
            return
        }

        let snapshots = runtime.activeAgentSettings.activeAgents.compactMap {
            runtime.store.snapshots[$0]
        }
        let pills = snapshots.map { snapshot in
            let usage = runtime.usageStore.snapshot(for: snapshot.agent)
            let effectiveState = MenuBarPillBuilder.effectiveState(
                agent: snapshot.agent,
                state: snapshot.state,
                hasUsage: !usage.windows.isEmpty
            )
            return MenuBarPillBuilder.pill(
                agent: snapshot.agent,
                effectiveState: effectiveState,
                fiveHour: usage.fiveHour.usedPercentage ?? (usage.weekly.usedPercentage == nil ? usage.additional.first { $0.kind == .individual }?.usedPercentage : nil),
                weekly: usage.weekly.usedPercentage
            )
        }
        let visualState = StatusItemVisualState(
            pills: pills,
            brandColors: Dictionary(
                uniqueKeysWithValues: AgentKind.allCases.map { agent in
                    (agent, runtime.appearance.rgb(for: agent))
                }
            )
        )

        if visualState != renderedStatusItemState,
           renderPills(visualState, into: statusItemView) {
            renderedStatusItemState = visualState
        }

        statusItemView.setAccessibilityHelp(snapshots.map { snapshot in
            let usage = runtime.usageStore.snapshot(for: snapshot.agent)
            let values = usage.windows.map { $0.id + " " + (UsageWindowFormatter.percentText($0.usedPercentage) ?? "") }
            return ([snapshot.agent.displayName, snapshot.state.displayName] + values).joined(separator: " · ")
        }.joined(separator: ", "))
    }

    @discardableResult
    private func renderPills(_ state: StatusItemVisualState, into statusItemView: NSStatusBarButton) -> Bool {
        let measuringFont = PulseFont.nsFont(size: MenuBarPillsContent.fontSize, weight: .bold)
        let widths = MenuBarPillLayout.sectionWidths(pills: state.pills) { text in
            (text as NSString).size(withAttributes: [.font: measuringFont]).width
        }

        let content = MenuBarPillsContent(
            pills: state.pills,
            brandColor: { agent in
                Color(nsColor: state.brandColors[agent]?.nsColor ?? RGBColor.default(for: agent).nsColor)
            },
            labelSectionWidth: widths.label,
            usageSectionWidth: widths.usage
        )

        let renderer = ImageRenderer(content: content)
        renderer.scale = statusItemView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        guard let image = renderer.nsImage else {
            return false
        }
        image.isTemplate = false
        statusItemView.image = image
        return true
    }

    #if PANEL_PROBE
    func showProbe() -> NSPanel? {
        togglePopover()
        // Outside clicks during the synthetic layout check should not dismiss its panel.
        stopDismissMonitoring()
        return popoverPanel
    }

    var probeStatusItem: (frame: NSRect, image: NSImage)? {
        guard let window = statusItem.button?.window, let image = statusItem.button?.image else { return nil }
        return (window.frame, image)
    }

    func showSettingsProbe() -> NSWindow? {
        showSettingsWindow()
        return settingsWindowController?.window
    }
    #endif

    @objc private func togglePopover() {
        if let popoverPanel, popoverPanel.isVisible {
            closePopover()
            return
        }

        closePinnedPanel()
        let panel = popoverPanel ?? makePopoverPanel()
        popoverPanel = panel
        let presentationID = UUID()
        popoverPresentationID = presentationID
        positionPopoverPanel(panel, size: dropdownContentSize(for: popoverHostingController))
        panel.makeKeyAndOrderFront(nil)
        runtime.panelDidOpen()
        startDismissMonitoring(for: presentationID)
    }

    private func makePopoverDropdownView() -> AgentStatusPanel {
        makeDropdownView(dismiss: { [weak self] in
            self?.closePopover()
        })
    }

    private func makePopoverPanel() -> AnchoredPopoverPanel {
        let rootView = AnyView(DropdownPopoverSurface(content: makePopoverDropdownView()))
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []
        popoverHostingController = hostingController
        return AnchoredPopoverPanel(contentViewController: hostingController)
    }

    /// Measures the dropdown content at the moment of showing, clamped to the
    /// visible screen so the surface can never extend past the menu bar or off
    /// screen. Asks SwiftUI's layout directly (`sizeThatFits`) — with automatic
    /// sizing disabled, the hosting view's `fittingSize` has no constraints to
    /// answer from and undersizes.
    private func dropdownContentSize(for hostingController: NSHostingController<AnyView>?, screen: NSScreen? = nil) -> NSSize {
        let width = AgentStatusPanel.width
        guard let hostingController else {
            return NSSize(width: width, height: 400)
        }

        let fitted = hostingController.sizeThatFits(in: NSSize(width: width, height: 10_000))
        let display = screen ?? statusItemView?.window?.screen ?? NSScreen.main
        let maxHeight = (display?.visibleFrame.height ?? 800) - 20
        return NSSize(width: width, height: min(max(ceil(fitted.height), 200), maxHeight))
    }

    private func closePopover(presentationID: UUID? = nil) {
        guard presentationID == nil || presentationID == popoverPresentationID else {
            return
        }

        popoverPanel?.orderOut(nil)
        runtime.usageStore.setVisible(false)
        popoverPresentationID = nil
        stopDismissMonitoring()
    }

    /// A global monitor closes the custom panel for clicks sent to other apps.
    /// The presentation ID makes a delayed monitor callback harmless after the
    /// user has reopened the panel.
    private func startDismissMonitoring(for presentationID: UUID) {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    self?.closePopover(presentationID: presentationID)
                }
            }
        }

        if appResignObserver == nil {
            appResignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.closePopover(presentationID: presentationID)
                }
            }
        }
    }

    private func stopDismissMonitoring() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }

        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }
    }

    // MARK: - Pinned overlay (hotkey)

    private func togglePinnedPanel() {
        if let pinnedPanel, pinnedPanel.isVisible {
            closePinnedPanel()
            return
        }

        closePopover()

        let panel = pinnedPanel ?? makePinnedPanel()
        pinnedPanel = panel
        // Size to the current content before positioning: position math uses
        // the panel's frame, and a late auto-resize would grow the window
        // upward past the menu bar.
        panel.setContentSize(dropdownContentSize(for: pinnedHostingController))
        positionPinnedPanel(panel)
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        runtime.panelDidOpen()
    }

    private func closePinnedPanel() {
        pinnedPanel?.orderOut(nil)
        runtime.usageStore.setVisible(false)
    }

    private func makePinnedPanel() -> PinnedOverlayPanel {
        // The overlay stays above other apps (hidesOnDeactivate = false), so it
        // needs rounded corners (unlike the popover, which supplies its own
        // chrome). Its content provides the shared material.
        // The pinned overlay stays up when a row opens an agent app; only the
        // click-through popover dismisses itself.
        let rootView = AnyView(
            makeDropdownView(dismiss: {})
                .background(DropdownBackground())
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        let hostingController = NSHostingController(rootView: rootView)
        // Sizing is done explicitly in togglePinnedPanel before positioning;
        // automatic preferred-size updates would resize the already-placed
        // window upward past the menu bar.
        hostingController.sizingOptions = []
        pinnedHostingController = hostingController
        return PinnedOverlayPanel(contentViewController: hostingController)
    }

    private func statusItemFrameOnScreen() -> (frame: NSRect, screen: NSScreen?)? {
        guard let statusItemView, let statusItemWindow = statusItemView.window else {
            return nil
        }

        let frame = statusItemWindow.convertToScreen(
            statusItemView.convert(statusItemView.bounds, to: nil)
        )
        return (frame, statusItemWindow.screen)
    }

    private func positionPinnedPanel(_ panel: NSPanel) {
        guard let statusItemFrame = statusItemFrameOnScreen() else {
            panel.center()
            return
        }

        let size = panel.frame.size
        let visibleFrame = statusItemFrame.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let margin: CGFloat = 8

        let x = min(max(statusItemFrame.frame.midX - size.width / 2, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin)
        let y = min(statusItemFrame.frame.minY - size.height - margin, visibleFrame.maxY - size.height - margin)
        panel.setFrameOrigin(NSPoint(x: x, y: max(y, visibleFrame.minY + margin)))
    }

    private func positionPopoverPanel(_ panel: NSPanel, size: NSSize) {
        guard let statusItemFrame = statusItemFrameOnScreen() else {
            panel.setContentSize(size)
            panel.center()
            return
        }

        let visibleFrame = statusItemFrame.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let margin: CGFloat = 8
        let x = min(max(statusItemFrame.frame.midX - size.width / 2, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin)
        let y = min(statusItemFrame.frame.minY - size.height, visibleFrame.maxY - size.height)
        let origin = NSPoint(x: x, y: max(y, visibleFrame.minY + margin))
        applyFrame(NSRect(origin: origin, size: size), to: panel)
    }

    private func showSettingsWindow() {
        closePopover()
        closePinnedPanel()
        if let window = settingsWindowController?.window {
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let hostingController = NSHostingController(
            rootView: PulseSettingsView(
                runtime: runtime,
                activeAgentSettings: runtime.activeAgentSettings,
                notificationPreferences: runtime.notificationPreferences
            )
        )
        hostingController.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hostingController
        window.setContentSize(NSSize(width: 700, height: 640))
        window.center()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 540)
        window.title = "Pulse Settings"
        window.collectionBehavior = [.moveToActiveSpace]

        let controller = NSWindowController(window: window)
        settingsWindowController = controller
        controller.showWindow(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }


}

private struct PanelLayout: Equatable {
    let agent: AgentKind
    let count: Int
    let usage: AgentUsageSnapshot
    let unavailable: Bool
}

private struct StatusItemVisualState: Equatable {
    let pills: [MenuBarPill]
    let brandColors: [AgentKind: RGBColor]
}

/// A borderless, draggable panel that floats above other apps and does not hide
/// when Pulse is deactivated, so the hotkey overlay stays pinned.
final class PinnedOverlayPanel: NSPanel {
    init(contentViewController: NSViewController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: AgentStatusPanel.width, height: 360),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.contentViewController = contentViewController
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
}

/// A custom, status-item-anchored panel that draws its own arrow so the entire
/// surface uses the same material.
final class AnchoredPopoverPanel: NSPanel {
    init(contentViewController: NSViewController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: AgentStatusPanel.width, height: 360),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.contentViewController = contentViewController
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
}
