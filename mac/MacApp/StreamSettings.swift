import Foundation

/// The only things the app saves.
struct StreamSettings: Equatable {
    enum Quality: String { case sharp, fast }
    /// The two touch settings as the one choice that the menu and the window offer.
    enum Touch: CaseIterable { case live, scroll, off }

    var frameRate = 60
    var quality = Quality.sharp
    var touch = true
    var touchStyle = TouchStyle.live
    var display = DisplayMode.mirror

    var touchChoice: Touch {
        get { touch ? (touchStyle == .live ? .live : .scroll) : .off }
        set {
            touch = newValue != .off
            if newValue != .off { touchStyle = newValue == .live ? .live : .scroll }
        }
    }

    private enum Key {
        static let frameRate = "frameRate", quality = "quality", touch = "touch", touchStyle = "touchStyle", display = "display"
    }

    static func load(from defaults: UserDefaults = .standard) -> StreamSettings {
        var settings = StreamSettings()
        if defaults.integer(forKey: Key.frameRate) == 30 { settings.frameRate = 30 }
        if let quality = defaults.string(forKey: Key.quality).flatMap(Quality.init) { settings.quality = quality }
        if let touch = defaults.object(forKey: Key.touch) as? Bool { settings.touch = touch }
        if let style = UInt8(exactly: defaults.integer(forKey: Key.touchStyle)).flatMap(TouchStyle.init) { settings.touchStyle = style }
        if let display = defaults.string(forKey: Key.display).flatMap(DisplayMode.init) { settings.display = display }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(frameRate, forKey: Key.frameRate)
        defaults.set(quality.rawValue, forKey: Key.quality)
        defaults.set(touch, forKey: Key.touch)
        defaults.set(Int(touchStyle.rawValue), forKey: Key.touchStyle)
        defaults.set(display.rawValue, forKey: Key.display)
    }
}
