import SwiftUI

/// The menu bar pills, rendered as a SwiftUI view (drawn to an image by the
/// status item). Each pill is a capsule split into a label section (work-status
/// color) and a usage section (brand color). Section widths are uniform across
/// pills, so every pill is the same size and the labels line up consistently.
struct MenuBarPillsContent: View {
    let pills: [MenuBarPill]
    var brandColor: (AgentKind) -> Color
    let labelSectionWidth: CGFloat
    let usageSectionWidth: CGFloat

    static let fontSize: CGFloat = 11
    private let pillHeight: CGFloat = 18
    private let pillSpacing: CGFloat = 6

    var body: some View {
        HStack(spacing: pillSpacing) {
            ForEach(pills) { pill in
                pillView(pill)
            }
        }
        .fixedSize()
    }

    private func pillView(_ pill: MenuBarPill) -> some View {
        HStack(spacing: 0) {
            section(pill.label, width: labelSectionWidth)
                .foregroundStyle(pill.state == .idle ? Color.white : .black)
                .background(AgentPulseColors.pillStatusFill(for: pill.state, brand: brandColor(pill.agent)))
            section(pill.usageText, width: usageSectionWidth)
                .foregroundStyle(ink(on: brandColor(pill.agent)))
                .background(brandColor(pill.agent))
        }
        .clipShape(Capsule(style: .continuous))
    }

    private func ink(on tint: Color) -> Color {
        let color = RGBColor(color: tint)
        func channel(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let brightness = 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
        return brightness < 0.179 ? .white : .black
    }

    private func section(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .agentPulseFont(size: Self.fontSize, weight: .bold)
            .monospacedDigit()
            .frame(width: width, height: pillHeight)
    }
}

/// Computes the uniform pill section widths (shared by the renderer and tests).
enum MenuBarPillLayout {
    static let horizontalPadding: CGFloat = 7

    static func sectionWidths(
        pills: [MenuBarPill],
        measure: (String) -> CGFloat
    ) -> (label: CGFloat, usage: CGFloat) {
        let label = (pills.map { measure($0.label) }.max() ?? 0) + horizontalPadding * 2
        let usage = (pills.map { measure($0.usageText) }.max() ?? 0) + horizontalPadding * 2
        return (label.rounded(.up), usage.rounded(.up))
    }
}
