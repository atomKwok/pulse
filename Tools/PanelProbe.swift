import AppKit

/// Run on a logged-in Mac. Only the synthetic panel is sampled. No images
/// are persisted, and the test does not touch provider data or send alerts.
private struct SampleUsage: UsageProbing {
    let agent: AgentKind
    func fetch(trigger: RefreshTrigger) async -> AgentUsageSnapshot {
        AgentUsageSnapshot(agent: agent,
            fiveHour: UsageWindow(kind: .fiveHour, usedPercentage: agent == .claude ? 100 : nil),
            weekly: UsageWindow(kind: .weekly, usedPercentage: 100), detail: "Pro")
    }
}

private struct Sample: Sendable {
    let height: Int
    let inkAtTop: Bool
    let fullBar: Bool
    let sampleTime = CACurrentMediaTime()

    init?(_ id: CGWindowID) {
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, id,
            [.boundsIgnoreFraming, .nominalResolution]), image.width == 360, image.height > 200 else { return nil }
        height = image.height
        let width = image.width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        inkAtTop = pixels[(24 * width + 180) * 4 + 3] > 128
        // The extra scrollbar in a premature layout narrows the full-width
        // usage track. Sample inside its right end, away from text.
        fullBar = (132...192).contains { y in
            let i = (y * width + 337) * 4
            return Int(pixels[i]) - Int(pixels[i + 2]) > 60
        }
    }
}

@main
struct PanelProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let usage = UsageStore(probes: [.claude: SampleUsage(agent: .claude), .codex: SampleUsage(agent: .codex)],
                                   startRefreshLoop: false)
            await usage.refresh()
            let runtime = AgentPulseRuntime(previewUsage: usage)
            for agent in AgentKind.allCases {
                let sessions = (0..<6).map { Session(id: String($0), agent: agent, project: "Example", cli: false, state: .idle) }
                runtime.store.update(agent, sessions: sessions) { _, _ in }
            }
            let controller = StatusItemController(runtime: runtime)
            try await Task.sleep(for: .milliseconds(400))
            if let idle = Int(ProcessInfo.processInfo.environment["PULSE_IDLE_SECONDS"] ?? ""), idle > 0 {
                print("Synthetic idle sample, PID \(getpid())")
                fflush(stdout)
                try await Task.sleep(for: .seconds(idle))
            }
            let start = CACurrentMediaTime()
            guard let panel = controller.showProbe(), panel.isVisible else { fatalError("Panel unavailable") }
            print("Open request completed in \(Int((CACurrentMediaTime() - start) * 1000)) ms")
            try await Task.sleep(for: .milliseconds(400))
            let closed = panel.frame
            let id = CGWindowID(panel.windowNumber)
            let cycles = min(100, max(1, Int(CommandLine.arguments.dropFirst().first ?? "") ?? 2))
            let sampler = Task.detached {
                var frames = [Sample]()
                while !Task.isCancelled {
                    if let sample = Sample(id) { frames.append(sample) }
                    try? await Task.sleep(for: .milliseconds(4))
                }
                return frames
            }
            var opened = 0
            for offset in [207.0, 322.0] {
                for step in 0..<(cycles * 2) {
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let point = NSPoint(x: 54, y: panel.frame.height - offset)
                        guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { fatalError("Event unavailable") }
                        app.postEvent(event, atStart: false)
                        try await Task.sleep(for: .milliseconds(45))
                    }
                    try await Task.sleep(for: .milliseconds(170))
                    guard panel.isVisible, panel.frame.maxY == closed.maxY else { fatalError("Panel moved or closed") }
                    if step.isMultiple(of: 2) {
                        guard panel.frame.height > closed.height else { fatalError("Disclosure did not open") }
                        opened = Int(panel.frame.height)
                    } else if panel.frame != closed { fatalError("Panel did not return to its initial frame") }
                }
            }
            sampler.cancel()
            let frames = await sampler.value
            let bad = frames.filter { !$0.inkAtTop || !$0.fullBar || ![Int(closed.height), opened].contains($0.height) }
            for frame in bad.prefix(8) {
                print("At \(frame.sampleTime - start)s height \(frame.height), anchored \(frame.inkAtTop), full track \(frame.fullBar)")
            }
            print("\(frames.count) samples, \(bad.count) intermediate layouts, \(cycles * 4) toggles")
            withExtendedLifetime(controller) {
                exit(bad.isEmpty && frames.contains { $0.height == opened } && frames.contains { $0.height == Int(closed.height) } ? 0 : 1)
            }
        }
        app.run()
    }
}
