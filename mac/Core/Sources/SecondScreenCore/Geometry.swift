import CoreGraphics

public struct Point: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    func distance(to other: Point) -> Double {
        ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
    }
}

/// Where a picture sits inside a view when it is scaled to fit without stretching.
public struct PictureFit: Equatable, Sendable {
    public let x, y, width, height: Double

    public init?(pictureWidth: Double, pictureHeight: Double, viewWidth: Double, viewHeight: Double) {
        guard pictureWidth > 0, pictureHeight > 0, viewWidth > 0, viewHeight > 0 else { return nil }
        let scale = min(viewWidth / pictureWidth, viewHeight / pictureHeight)
        width = pictureWidth * scale
        height = pictureHeight * scale
        x = (viewWidth - width) / 2
        y = (viewHeight - height) / 2
    }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
    }

    /// Position in the picture from 0 to 1, held at the edges.
    public func fraction(of point: Point) -> (x: Float, y: Float) {
        (Float(min(max((point.x - x) / width, 0), 1)), Float(min(max((point.y - y) / height, 0), 1)))
    }
}

/// The video size for a display shown on a device: never larger than either
/// one, same shape as the display, and even because video encoders need that.
public func videoSize(displayWidth: Int, displayHeight: Int,
                      deviceWidth: Int, deviceHeight: Int,
                      scale: Double) -> (width: Int, height: Int) {
    // The device may be held either way, so compare long side with long side.
    let deviceLong = Double(max(deviceWidth, deviceHeight))
    let deviceShort = Double(min(deviceWidth, deviceHeight))
    let displayLong = Double(max(displayWidth, displayHeight))
    let displayShort = Double(min(displayWidth, displayHeight))
    guard displayShort > 0, deviceShort > 0 else { return (2, 2) }
    let ratio = min(deviceLong / displayLong, deviceShort / displayShort, 1) * scale
    func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded()) * 2) }
    return (even(Double(displayWidth) * ratio), even(Double(displayHeight) * ratio))
}

/// What the device shows.
public enum DisplayMode: String, Sendable {
    /// A copy of the computer's main display.
    case mirror
    /// A display of its own, beside the others.
    case extend
}

/// The display to capture and touch, or nil if the device cannot have its own.
public func targetDisplay(mode: DisplayMode, main: UInt32, extended: UInt32?) -> UInt32? {
    switch mode {
    case .mirror: return main
    // The device's own display must never have become the main one.
    case .extend: return extended == main ? nil : extended
    }
}

/// The size in points of a display that fills the device held sideways, with two pixels per point.
public func extendedDisplaySize(deviceWidth: Int, deviceHeight: Int) -> (width: Int, height: Int) {
    func points(_ pixels: Int) -> Int { max(2, pixels / 4 * 2) }
    return (points(max(deviceWidth, deviceHeight)), points(min(deviceWidth, deviceHeight)))
}

/// Where a position in the picture, from 0 to 1, is among all displays.
public func globalPosition(x: Float, y: Float, in display: CGRect) -> CGPoint {
    // Stay one point inside, because the far edge belongs to the next display.
    CGPoint(x: display.minX + min(max(CGFloat(x), 0), 1) * max(display.width - 1, 0),
            y: display.minY + min(max(CGFloat(y), 0), 1) * max(display.height - 1, 0))
}
