import AppKit

/// Leaves the mouse pointer out of the picture while fingers are in use, until the real mouse moves.
@MainActor
final class PointerHider {
    /// Marks the events that this app makes, to tell them from the real mouse.
    nonisolated static let mark: Int64 = 0x5353_4D4B

    private let onChange: (_ isHidden: Bool) -> Void
    private var monitor: Any?
    private var lastTouch = 0.0
    private(set) var isHidden = false

    init(onChange: @escaping (_ isHidden: Bool) -> Void) { self.onChange = onChange }

    func touched() {
        lastTouch = ProcessInfo.processInfo.systemUptime
        guard !isHidden else { return }
        isHidden = true
        onChange(true)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .scrollWheel]) { [weak self] event in
            let isOwn = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.mark
            MainActor.assumeIsolated {
                // Events that follow a touch closely come from it, whatever their mark says.
                guard let self, !isOwn, event.timestamp - self.lastTouch > 0.3 else { return }
                self.show()
            }
        }
    }

    func show() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard isHidden else { return }
        isHidden = false
        onChange(false)
    }
}
