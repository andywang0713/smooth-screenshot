import CoreGraphics

public enum ScreenMath {
    /// Quartz 全局坐标（主屏左上角为原点，y 向下）与 AppKit 全局坐标（主屏左下角为原点，y 向上）互换。
    /// 两次调用会回到原矩形。`primaryHeight` 是 Cocoa 原点为 (0, 0) 的那块屏幕的高度。
    public static func flipY(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    public static func flipY(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// 把一块屏幕上的选区换成 CGImage 裁切矩形。CGImage 的原点在图像左上角，y 向下。
    /// 像素比例用图像真实尺寸和屏幕点尺寸算出，避免视网膜缩放取整误差。
    /// 起点和尺寸分别取整，平移选区时不会因为两条边分别向外取整而多出一行或一列。
    public static func cropPixels(
        selection: CGRect,
        screen: CGRect,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CGRect? {
        guard screen.width > 0, screen.height > 0, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let intersection = selection.intersection(screen)
        guard !intersection.isNull, intersection.width >= 1, intersection.height >= 1 else { return nil }
        let scaleX = CGFloat(pixelWidth) / screen.width
        let scaleY = CGFloat(pixelHeight) / screen.height
        let width = min(CGFloat(pixelWidth), max(1, (intersection.width * scaleX).rounded()))
        let height = min(CGFloat(pixelHeight), max(1, (intersection.height * scaleY).rounded()))
        let x = min(max(0, ((intersection.minX - screen.minX) * scaleX).rounded()), CGFloat(pixelWidth) - width)
        let y = min(max(0, ((screen.maxY - intersection.maxY) * scaleY).rounded()), CGFloat(pixelHeight) - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 预览框与实际裁切使用同一组像素边界，避免把整数像素的截图拉伸到小数点尺寸。
    public static func pixelAlignedSelection(
        _ selection: CGRect,
        screen: CGRect,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CGRect? {
        guard let crop = cropPixels(selection: selection, screen: screen, pixelWidth: pixelWidth, pixelHeight: pixelHeight) else { return nil }
        let scaleX = CGFloat(pixelWidth) / screen.width
        let scaleY = CGFloat(pixelHeight) / screen.height
        return CGRect(
            x: screen.minX + crop.minX / scaleX,
            y: screen.maxY - crop.maxY / scaleY,
            width: crop.width / scaleX,
            height: crop.height / scaleY
        )
    }
}
