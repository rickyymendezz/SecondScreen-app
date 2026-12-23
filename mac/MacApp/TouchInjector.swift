import CoreGraphics
import Foundation

/// Turns the device's touches into mouse events on the shared display.
/// macOS ignores these events until Accessibility is allowed.
final class TouchInjector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "secondscreen.touch", qos: .userInteractive)
    private let source = CGEventSource(stateID: .hidSystemState)
    private let onArmed: (_ x: Float, _ y: Float) -> Void
    private var translator = TouchTranslator()
    private var ticker: DispatchSourceTimer?
    private var enabled = true
    private var target = CGMainDisplayID()
    /// Where the button is held down, if it is.
    private var held: (point: CGPoint, clicks: Int64)?
    /// The last scroll phase passed on, until the scroll is over.
    private var scrolling: ScrollPhase?
    /// Parts of a pixel that are still to be scrolled.
    private var rest = CGSize.zero
    private var pen = PenTracker()
    /// Programs were told that a pen is at the screen.
    private var isPenNear = false

    /// `onArmed` runs on a private queue when a finger was held long enough.
    init(onArmed: @escaping (_ x: Float, _ y: Float) -> Void) {
        self.onArmed = onArmed
        source?.userData = PointerHider.mark
    }

    var isEnabled: Bool {
        get { queue.sync { enabled } }
        set {
            queue.async { [self] in
                enabled = newValue
                if !newValue { release() }
            }
        }
    }

    var display: CGDirectDisplayID {
        get { queue.sync { target } }
        set {
            queue.async { [self] in
                if newValue != target { release() }
                target = newValue
            }
        }
    }

    /// What the fingers did. `time` is by the device's clock, the size is the picture's on the device.
    func receive(_ fingers: [FingerTouch], time: Double, width: Float, height: Float) {
        queue.async { [self] in
            // A palm on the screen must not disturb the pen.
            guard enabled, !pen.isDown else { return }
            movePen(near: false)
            translator.receive(fingers, at: time, width: width, height: height, now: now).forEach(perform)
            updateTicker()
        }
    }

    func receive(_ samples: [PenSample], knows: PenAbilities) {
        queue.async { [self] in
            guard enabled else { return }
            let actions = pen.receive(samples, knows: knows)
            guard !actions.isEmpty else { return }
            if !isPenNear {
                releaseFingers()
                movePen(near: true)
            }
            actions.forEach(perform)
        }
    }

    func setStyle(_ style: TouchStyle) {
        queue.async { [self] in
            translator.change(to: style).forEach(perform)
            updateTicker()
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Runs only while a finger may be holding still or a flick is slowing down.
    private func updateTicker() {
        guard translator.needsTicks else {
            ticker?.cancel()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        let new = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        new.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        new.setEventHandler { [weak self] in
            guard let self else { return }
            self.translator.tick(now: self.now).forEach(self.perform)
            self.updateTicker()
        }
        ticker = new
        new.resume()
    }

    private func perform(_ action: GestureMachine.Action) {
        switch action {
        case let .down(point, clicks):
            letGo()
            let place = location(point)
            held = (place, Int64(clicks))
            post(.leftMouseDown, at: place, clicks: Int64(clicks))
        case let .drag(point):
            guard let clicks = held?.clicks else { return }
            let place = location(point)
            held = (place, clicks)
            post(.leftMouseDragged, at: place, clicks: clicks)
        case let .up(point):
            guard let clicks = held?.clicks else { return }
            held = (location(point), clicks)
            letGo()
        case let .rightClick(point):
            let place = location(point)
            post(.rightMouseDown, at: place, button: .right, clicks: 1)
            post(.rightMouseUp, at: place, button: .right, clicks: 1)
        case let .scroll(point, dx, dy, phase):
            // Scrolling affects whatever is under the pointer, so bring it along first.
            if phase == .began {
                letGo()
                rest = .zero
                post(.mouseMoved, at: location(point), clicks: 0)
            }
            let size = CGDisplayBounds(target).size
            rest.width += dx / translator.width * size.width
            rest.height += dy / translator.height * size.height
            scroll(phase)
        case let .armed(point):
            let place = translator.fraction(of: point)
            onArmed(place.x, place.y)
        }
    }

    /// Waits until the button is up and scrolling is over, so that it is safe to quit afterwards.
    func stop() {
        queue.sync { release() }
    }

    /// Forgets the fingers and lets go of everything.
    private func release() {
        pen.cancel().forEach(perform)
        movePen(near: false)
        releaseFingers()
    }

    private func releaseFingers() {
        _ = translator.cancel()
        updateTicker()
        letGo()
    }

    private func letGo() {
        if let held {
            self.held = nil
            post(.leftMouseUp, at: held.point, clicks: held.clicks)
        }
        switch scrolling {
        case .began, .changed: scroll(.ended)
        case .momentumBegan, .momentumChanged: scroll(.momentumEnded)
        case .ended, .momentumEnded, nil: break
        }
    }

    /// Scrolls the whole pixels collected so far, marked like a trackpad's so that apps scroll smoothly.
    private func scroll(_ phase: ScrollPhase) {
        let x = rest.width.rounded(.towardZero), y = rest.height.rounded(.towardZero)
        if x == 0, y == 0, phase == .changed || phase == .momentumChanged { return }
        rest.width -= x
        rest.height -= y
        scrolling = phase == .ended || phase == .momentumEnded ? nil : phase

        var fingers: CGScrollPhase?
        var momentum = CGMomentumScrollPhase.none
        switch phase {
        case .began: fingers = .began
        case .changed: fingers = .changed
        case .ended: fingers = .ended
        case .momentumBegan: momentum = .begin
        case .momentumChanged: momentum = .continuous
        case .momentumEnded: momentum = .end
        }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(fingers?.rawValue ?? 0))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        event.post(tap: .cghidEventTap)
    }

    private func location(_ point: Point) -> CGPoint {
        // Asked every time, because displays can be rearranged.
        let place = translator.fraction(of: point)
        return globalPosition(x: place.x, y: place.y, in: CGDisplayBounds(target))
    }

    private func post(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clicks: Int64) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clicks)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Pen

    /// Ties the pen's events to the announcement that it is near.
    private static let penDevice: Int64 = 1

    /// Programs find out from this that the events that follow come from a pen.
    private func movePen(near: Bool) {
        guard near != isPenNear, let event = CGEvent(source: source) else { return }
        isPenNear = near
        event.type = .tabletProximity
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: near ? 1 : 0)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: 1) // a pen, not its eraser
        event.setIntegerValueField(.tabletProximityEventPointerID, value: Self.penDevice)
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: Self.penDevice)
        event.setIntegerValueField(.tabletProximityEventSystemTabletID, value: Self.penDevice)
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: Self.penCapabilities)
        event.post(tap: .cghidEventTap)
    }

    /// From IOLLEvent.h: device, position, buttons, tilt and pressure.
    private static let penCapabilities: Int64 = 0x0001 | 0x0002 | 0x0004 | 0x0040 | 0x0080 | 0x0100 | 0x0400

    private func perform(_ action: PenTracker.Action) {
        switch action {
        case let .down(contact):
            // A real pen is over the place before it touches it.
            post(.mouseMoved, contact, isTouching: false)
            post(.leftMouseDown, contact, isTouching: true)
        case let .drag(contact): post(.leftMouseDragged, contact, isTouching: true)
        case let .up(contact): post(.leftMouseUp, contact, isTouching: false)
        }
    }

    private func post(_ type: CGEventType, _ contact: PenTracker.Contact, isTouching: Bool) {
        let place = globalPosition(x: contact.x, y: contact.y, in: CGDisplayBounds(target))
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: .left) else { return }
        let pressure = isTouching ? contact.pressure : 0
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        event.setIntegerValueField(.mouseEventClickState, value: type == .mouseMoved ? 0 : Int64(contact.clicks))
        event.setDoubleValueField(.mouseEventPressure, value: pressure)
        event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        event.setDoubleValueField(.tabletEventTiltX, value: contact.tiltX)
        event.setDoubleValueField(.tabletEventTiltY, value: contact.tiltY)
        event.setIntegerValueField(.tabletEventPointButtons, value: isTouching ? 1 : 0)
        event.setIntegerValueField(.tabletEventDeviceID, value: Self.penDevice)
        event.post(tap: .cghidEventTap)
    }
}
