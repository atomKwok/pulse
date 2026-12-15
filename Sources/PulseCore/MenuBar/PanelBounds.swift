import Foundation

enum PanelBounds {
    /// Preserve a dragged panel's top edge across resizes, including on
    /// displays to the left of or below the primary display.
    static func frame(size: CGSize, topLeft: CGPoint, visible: CGRect?) -> CGRect {
        let origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        guard let visible else { return CGRect(origin: origin, size: size) }
        let safe = visible.insetBy(dx: 8, dy: 8)
        let width = min(size.width, safe.width)
        let height = min(size.height, safe.height)
        return CGRect(x: min(max(origin.x, safe.minX), safe.maxX - width),
                      y: min(max(origin.y, safe.minY), safe.maxY - height),
                      width: width, height: height)
    }
}
