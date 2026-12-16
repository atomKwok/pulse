import AppKit
import UniformTypeIdentifiers

/// Opens the real menu bar item, panel and settings window with fixed sample
/// sessions and usage, then saves README screenshots. It reads no provider
/// accounts or session logs, and it captures only its own windows.

private enum Sample {
    static let projects: [(String, Double)] = [
        ("pulse", 0.32), ("atlas-api", 0.26), ("field-notes", 0.17), ("infra", 0.14), ("design-system", 0.11),
    ]

    static func models(_ agent: AgentKind) -> [(String, Double)] {
        switch agent {
        case .claude:
            return [("claude-opus-5-5", 0.55), ("claude-sonnet-5-5", 0.35), ("claude-haiku-5-5", 0.10)]
        case .codex:
            return [("gpt-6.2-sol", 0.7), ("gpt-6.1-terra", 0.3)]
        case .gemini:
            return [("gemini-4-neon", 0.6), ("gemini-3.8-flash", 0.4)]
        }
    }

    static func sessions(_ agent: AgentKind, now: TimeInterval) -> [Session] {
        switch agent {
        case .claude:
            return [
                Session(id: "c1", agent: .claude, project: "pulse", cli: true, state: .working,
                        sessionName: "Redraw the beat logo", lastActivity: now),
                Session(id: "c2", agent: .claude, project: "atlas-api", cli: false, state: .waiting,
                        sessionName: "Review the rate limiter", lastActivity: now - 90),
                Session(id: "c3", agent: .claude, project: "field-notes", cli: true, state: .idle,
                        sessionName: "Draft release notes", lastActivity: now - 1_800),
            ]
        case .codex:
            return [
                Session(id: "x1", agent: .codex, project: "infra", cli: true, state: .working,
                        sessionName: "Migrate CI runners", lastActivity: now - 30),
                Session(id: "x2", agent: .codex, project: "design-system", cli: false, state: .idle,
                        sessionName: "Audit color tokens", lastActivity: now - 3_600),
            ]
        case .gemini:
            return [
                Session(id: "g1", agent: .gemini, project: "pulse", cli: true, state: .idle,
                        sessionName: "Add Gemini quota support", lastActivity: now - 600),
            ]
        }
    }
}

private struct SampleUsage: UsageProbing {
    let agent: AgentKind

    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
        let calendar = Calendar.current
        let now = Date()
        var seed: UInt64 = agent == .claude ? 7 : (agent == .codex ? 11 : 17)
        func noise() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(UInt64(1) << 31)
        }

        var history = TokenHistory()
        let scale = agent == .claude ? 1.0 : (agent == .codex ? 0.45 : 0.35)
        for age in 0..<TokenHistory.days {
            let day = calendar.date(byAdding: .day, value: -age, to: now) ?? now
            let weekend = calendar.isDateInWeekend(day)
            let ramp = 0.55 + 0.45 * Double(TokenHistory.days - age) / Double(TokenHistory.days)
            let volume = (weekend ? 0.2 : 1.0) * ramp * (0.5 + noise()) * scale
            for (project, share) in Sample.projects {
                for (model, modelShare) in Sample.models(agent) {
                    let units = volume * share * modelShare * (0.6 + 0.8 * noise())
                    var hour = 9 + Int(noise() * 10)
                    if age == 0 { hour = min(hour, calendar.component(.hour, from: now)) }
                    let tokens = LocalTokenUsage(input: Int(units * 180_000), output: Int(units * 60_000),
                                                 cacheWrite: Int(units * 400_000), cacheRead: Int(units * 4_200_000))
                    history.include(tokens.priced(model: model), daysAgo: age, hour: hour, model: model, project: project)
                }
            }
        }

        switch agent {
        case .claude:
            return AgentUsageSnapshot(
                agent: .claude,
                fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: 24, resetsAt: now + 2 * 3_600 + 13 * 60),
                weekly: UsageWindow(kind: .weekly, usedPercentage: 68, resetsAt: now + 3 * 86_400 + 4 * 3_600),
                detail: "Max",
                additional: [UsageWindow(kind: .sonnet, usedPercentage: 31, resetsAt: now + 3 * 86_400 + 4 * 3_600)],
                source: .client,
                tokenHistory: history)
        case .codex:
            return AgentUsageSnapshot(
                agent: .codex,
                fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: 12, resetsAt: now + 3 * 3_600 + 40 * 60),
                weekly: UsageWindow(kind: .weekly, usedPercentage: 41, resetsAt: now + 5 * 86_400 + 2 * 3_600),
                detail: "Plus",
                source: .client,
                tokenHistory: history)
        case .gemini:
            return AgentUsageSnapshot(
                agent: .gemini,
                fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: 8, resetsAt: now + 4 * 3_600 + 10 * 60),
                weekly: UsageWindow(kind: .weekly, usedPercentage: 21, resetsAt: now + 3 * 86_400 + 8 * 3_600),
                detail: "Antigravity",
                source: .client,
                tokenHistory: history)
        }
    }
}

/// Paper or ink behind the captured windows, with a plain menu bar strip that
/// carries the status item's own rendered pills.
private final class Backdrop: NSView {
    var dark = false
    var menuBarHeight: CGFloat = 0
    var pills: (rect: NSRect, image: NSImage)?

    static func paper(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.11, green: 0.106, blue: 0.094, alpha: 1)
             : NSColor(srgbRed: 0.957, green: 0.937, blue: 0.898, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.paper(dark: dark).setFill()
        bounds.fill()
        guard menuBarHeight > 0 else { return }
        let bar = NSRect(x: 0, y: bounds.maxY - menuBarHeight, width: bounds.width, height: menuBarHeight)
        (dark ? NSColor(white: 0, alpha: 0.3) : NSColor(white: 1, alpha: 0.55)).setFill()
        bar.fill()
        (dark ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.06)).setFill()
        NSRect(x: 0, y: bar.minY, width: bounds.width, height: 1).fill()
        if let pills {
            let size = pills.image.size
            let origin = NSPoint(x: pills.rect.midX - size.width / 2, y: pills.rect.midY - size.height / 2)
            pills.image.draw(in: NSRect(origin: origin, size: size))
        }
    }
}

@MainActor
private final class Studio {
    let app = NSApplication.shared
    let output: URL
    let suffix: String
    let backdrop: NSWindow
    let backdropView = Backdrop()

    init(output: URL, dark: Bool) {
        self.output = output
        suffix = dark ? "-dark" : ""
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        backdropView.dark = dark
        backdrop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.contentView = backdropView
    }

    /// Places the backdrop directly behind `window`, covering `rect`.
    func placeBackdrop(_ rect: NSRect, below window: NSWindow, menuBarHeight: CGFloat = 0,
                       pills: (frame: NSRect, image: NSImage)? = nil) async throws {
        backdrop.level = NSWindow.Level(rawValue: window.level.rawValue - 1)
        backdrop.setFrame(rect, display: false)
        backdropView.menuBarHeight = menuBarHeight
        backdropView.pills = pills.map { (NSRect(x: $0.frame.minX - rect.minX, y: $0.frame.minY - rect.minY,
                                                 width: $0.frame.width, height: $0.frame.height), $0.image) }
        backdropView.needsDisplay = true
        backdrop.orderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
    }

    /// Clicks a point given from the window's top-left corner.
    func click(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let point = NSPoint(x: x, y: window.frame.height - y)
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { fatalError("Event unavailable") }
            app.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(80))
        }
        try await Task.sleep(for: .milliseconds(600))
    }

    /// Composites only the given windows, front to back, inside `rect`. Any part
    /// of `rect` below the windows' display is filled with paper instead.
    func capture(_ windows: [NSWindow], rect requested: NSRect, name: String, cornerRadius: CGFloat) throws {
        let display = windows.first?.screen?.frame ?? NSScreen.screens[0].frame
        let rect = requested.intersection(display)
        let padding = rect.minY - requested.minY
        // Window list bounds use global coordinates measured down from the primary display's top.
        let top = NSScreen.screens[0].frame.maxY
        let bounds = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        var ids: [UnsafeRawPointer?] = windows.map { UnsafeRawPointer(bitPattern: $0.windowNumber) }
        guard let list = CFArrayCreate(nil, &ids, ids.count, nil),
              let image = CGImage(windowListFromArrayScreenBounds: bounds, windowArray: list, imageOption: .bestResolution)
        else { fatalError("Capture failed for \(name)") }

        let scale = CGFloat(image.width) / rect.width
        let height = image.height + Int((padding * scale).rounded())
        guard let context = CGContext(data: nil, width: image.width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("Context unavailable") }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: height)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: cornerRadius * scale,
                               cornerHeight: cornerRadius * scale, transform: nil))
        context.clip()
        context.setFillColor(Backdrop.paper(dark: backdropView.dark).cgColor)
        context.fill(frame)
        context.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
        guard let rounded = context.makeImage() else { fatalError("Rounding failed") }

        let url = output.appendingPathComponent(name + suffix + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot write \(url.path)") }
        CGImageDestinationAddImage(destination, rounded, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write \(url.path)") }
        print("Saved \(url.lastPathComponent) (\(image.width)×\(image.height))")
    }
}

/// An expanded panel taller than the screen scrolls; show its usage charts.
@MainActor private func scrollToBottom(_ view: NSView) {
    if let scroll = view as? NSScrollView, let document = scroll.documentView {
        let bottom = document.isFlipped ? max(0, document.bounds.height - scroll.contentSize.height) : 0
        document.scroll(NSPoint(x: 0, y: bottom))
    } else {
        view.subviews.forEach { scrollToBottom($0) }
    }
}

@main
struct ReadmeScreenshots {
    @MainActor static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let arguments = Array(CommandLine.arguments.dropFirst())
        let output = URL(fileURLWithPath: arguments.first ?? "docs/screenshots", isDirectory: true)
        let dark = arguments.contains("--dark")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        Task { @MainActor in
            let defaults = UserDefaults.standard
            defaults.set(TokenPeriod.month.rawValue, forKey: "usage.period")
            defaults.set(ActiveAgentSelection.all.rawValue, forKey: "usage.agents")
            defaults.set(UsageMetric.value.rawValue, forKey: "usage.metric")

            let usage = UsageStore(probes: [
                .claude: SampleUsage(agent: .claude),
                .codex: SampleUsage(agent: .codex),
                .gemini: SampleUsage(agent: .gemini),
            ], startRefreshLoop: false)
            await usage.refresh()
            let runtime = PulseRuntime(previewUsage: usage)
            let now = Date().timeIntervalSince1970
            for agent in AgentKind.allCases {
                runtime.store.update(agent, sessions: Sample.sessions(agent, now: now)) { _, _ in }
            }
            let controller = StatusItemController(runtime: runtime)
            let studio = Studio(output: output, dark: dark)
            try await Task.sleep(for: .milliseconds(800))

            guard let panel = controller.showProbe(), panel.isVisible, let item = controller.probeStatusItem
            else { fatalError("Panel unavailable") }
            try await Task.sleep(for: .milliseconds(600))
            // The panel opens on whichever display shows the menu bar item.
            let screen = panel.screen?.frame ?? NSScreen.screens[0].frame
            let margin: CGFloat = 36
            @MainActor func panelRect() -> NSRect {
                NSRect(x: panel.frame.minX - margin, y: panel.frame.minY - margin,
                       width: panel.frame.width + margin * 2, height: screen.maxY - panel.frame.minY + margin)
            }
            let menuBar = screen.maxY - item.frame.minY

            // Menu bar item and panel with Claude's sessions open.
            try await studio.click(panel, x: 60, y: 207)
            try await studio.placeBackdrop(panelRect(), below: panel, menuBarHeight: menuBar, pills: item)
            try studio.capture([panel, studio.backdrop], rect: panelRect(), name: "panel", cornerRadius: 18)

            // Usage details with trends, models and projects.
            try await studio.click(panel, x: 60, y: 207)
            try await studio.click(panel, x: 230, y: 568)
            if let content = panel.contentView { scrollToBottom(content) }
            try await Task.sleep(for: .milliseconds(400))
            try await studio.placeBackdrop(panelRect(), below: panel, menuBarHeight: menuBar, pills: item)
            try studio.capture([panel, studio.backdrop], rect: panelRect(), name: "usage", cornerRadius: 18)

            // Settings, Appearance tab.
            guard let settings = controller.showSettingsProbe() else { fatalError("Settings unavailable") }
            settings.level = .floating
            settings.setContentSize(NSSize(width: 700, height: 540))
            try await Task.sleep(for: .milliseconds(600))
            try await studio.click(settings, x: 100, y: 223)
            let settingsRect = settings.frame.insetBy(dx: -margin, dy: -margin)
            try await studio.placeBackdrop(settingsRect, below: settings)
            try studio.capture([settings, studio.backdrop], rect: settingsRect, name: "settings", cornerRadius: 18)
            exit(0)
        }
        app.run()
    }
}
