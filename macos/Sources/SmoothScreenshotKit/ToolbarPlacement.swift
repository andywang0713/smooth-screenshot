import CoreGraphics

public enum ToolbarPlacement {
    /// AppKit coordinates: below has the smaller y. Preserve the captured rectangle unchanged.
    public static func frame(selection: CGRect, screen: CGRect, preferred: CGSize, preferTopWhenOverlapping: Bool = false) -> CGRect {
        let padding: CGFloat = 8, gap: CGFloat = 8
        let safe = screen.insetBy(dx: padding, dy: padding)
        let height = min(preferred.height, safe.height)
        let width = min(preferred.width, safe.width)
        let x = min(max(safe.minX, selection.midX - width / 2), safe.maxX - width)
        let below = CGRect(x: x, y: selection.minY - gap - height, width: width, height: height)
        if safe.contains(below) { return below }
        let above = CGRect(x: x, y: selection.maxY + gap, width: width, height: height)
        if safe.contains(above) { return above }
        let y = min(max(safe.minY, selection.midY - height / 2), safe.maxY - height)
        let rightSpace = safe.maxX - selection.maxX - gap
        let leftSpace = selection.minX - safe.minX - gap
        let usefulWidth = min(width, 220)
        if rightSpace >= usefulWidth, rightSpace >= leftSpace {
            return CGRect(x: selection.maxX + gap, y: y, width: min(width, rightSpace), height: height)
        }
        if leftSpace >= usefulWidth {
            let w = min(width, leftSpace)
            return CGRect(x: selection.minX - gap - w, y: y, width: w, height: height)
        }
        // Full-screen or virtually full-screen: no usable strip exists outside the capture.
        return CGRect(x: x, y: preferTopWhenOverlapping ? safe.maxY - height : safe.minY, width: width, height: height)
    }
}
