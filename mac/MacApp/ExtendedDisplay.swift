import AppKit

/// The device's own screen in Extend mode. Outlives a short loss of the cable, so that windows stay in place.
@MainActor
final class ExtendedDisplay {
    private static let gracePeriod = Duration.seconds(5)

    private var display: VirtualDisplay?
    private var size: (width: Int, height: Int)?
    private var removal: Task<Void, Never>?

    /// Returns the display for a device with this many pixels, and makes it if needed.
    func prepare(deviceWidth: Int, deviceHeight: Int) async throws -> CGDirectDisplayID {
        removal?.cancel()
        removal = nil
        let wanted = extendedDisplaySize(deviceWidth: deviceWidth, deviceHeight: deviceHeight)
        if let display, let size, size == wanted, CGDisplayIsOnline(display.displayID) != 0 { return display.displayID }
        remove()
        guard let new = VirtualDisplay(name: "SecondScreen", width: UInt32(wanted.width), height: UInt32(wanted.height)) else {
            throw CaptureError.noExtendedDisplay
        }
        display = new
        size = wanted
        // macOS needs a moment to arrange it.
        for _ in 0..<30 where CGDisplayIsActive(new.displayID) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        guard display === new, CGDisplayIsActive(new.displayID) != 0, CGMainDisplayID() != new.displayID else {
            if display === new { remove() }
            throw CaptureError.noExtendedDisplay
        }
        return new.displayID
    }

    func removeAfterGracePeriod() {
        guard display != nil else { return }
        removal?.cancel()
        removal = Task { [weak self] in
            try? await Task.sleep(for: Self.gracePeriod)
            if !Task.isCancelled { self?.remove() }
        }
    }

    func remove() {
        removal?.cancel()
        removal = nil
        display = nil
        size = nil
    }
}
