/// What a finger does.
public enum TouchStyle: UInt8, Sendable {
    /// Presses at once and holds until it lifts, for buttons and faders.
    case live = 1
    /// Scrolls, like a page on an iPad.
    case scroll
}

/// Turns finger movement into mouse actions, in view coordinates.
///
/// In the live style the newest finger is the mouse button, without any delay.
/// A computer has only one, so a new finger lets go of what the last one held,
/// unless that one is moving a fader. Two fingers scroll only if they land
/// together and then move together. The first of them has pressed by then,
/// because a press without delay cannot be taken back.
///
/// In the scroll style a press is not sent to the computer until it is clear what it is: lifting
/// makes it a click, and moving or a second finger makes it a scroll. Holding
/// still arms it. Lifting is then a right click, and moving is a drag.
public struct GestureMachine {
    public enum Action: Equatable {
        case down(Point, clicks: Int)
        case drag(Point)
        case up(Point)
        case rightClick(Point)
        case scroll(at: Point, dx: Double, dy: Double, phase: ScrollPhase)
        /// The finger was held long enough. For the device to show, not for the computer.
        case armed(Point)
    }

    static let holdTime = 0.5
    static let moveTolerance = 10.0
    static let doubleTapTime = 0.35
    static let doubleTapDistance = 30.0
    /// Fingers that land this close together may be about to scroll. The second one waits that long to show it.
    static let pairTime = 0.06
    static let pairDistance = 150.0
    static let decisionTime = 0.12

    private struct Finger {
        let id: Int
        let start: Point
        var last: Point
    }

    private enum State {
        case idle
        /// A finger that stopped a moving page only scrolls. It does not click or arm.
        case pressed(id: Int, start: Point, time: Double, stoppedPage: Bool)
        case armed(id: Int, start: Point)
        case dragging(id: Int, start: Point, last: Point, hasMoved: Bool)
        /// Live style: the first finger holds the button, and the second one landed with it.
        case deciding(first: Finger, second: Finger, time: Double)
        case scrolling(center: Point, hasBegun: Bool)
        case coasting(Momentum, at: Point)
        /// The gesture is over, but fingers are still down.
        case finished
    }

    public private(set) var style = TouchStyle.live
    private var state = State.idle
    private var fingers: [Int: Point] = [:]
    private var flick = FlickTracker(at: 0)
    private var lastTap: (point: Point, time: Double, clicks: Int)?

    public init() {}

    /// Ends what the fingers were doing in the old style.
    public mutating func change(to new: TouchStyle) -> [Action] {
        style = new
        return cancel()
    }

    /// Whether `tick` has to be called for every frame.
    public var needsTicks: Bool {
        switch state {
        case let .pressed(_, _, _, stoppedPage): return !stoppedPage
        case .coasting, .deciding: return true
        case .idle, .armed, .dragging, .scrolling, .finished: return false
        }
    }

    /// Call for every new touch, with only the ones on the picture. A touch beside it still stops a moving page.
    public mutating func began(_ touches: [Int: Point], at time: Double) -> [Action] {
        fingers.merge(touches) { $1 }
        if style == .live { return pressAtOnce(touches, at: time) }
        switch state {
        case .idle:
            press(at: time, stoppedPage: false)
        case let .coasting(_, point):
            press(at: time, stoppedPage: true)
            return [.scroll(at: point, dx: 0, dy: 0, phase: .momentumEnded)]
        case .pressed where fingers.count > 1:
            state = .scrolling(center: center, hasBegun: false)
        case let .scrolling(_, hasBegun):
            state = .scrolling(center: center, hasBegun: hasBegun)
        case .pressed, .armed, .dragging, .deciding, .finished:
            break // Extra fingers do not disturb a drag.
        }
        return []
    }

    public mutating func moved(_ touches: [Int: Point], at time: Double) -> [Action] {
        for (id, point) in touches where fingers[id] != nil { fingers[id] = point }
        switch state {
        case let .pressed(id, start, _, _):
            guard let point = fingers[id], point.distance(to: start) > Self.moveTolerance else { return tick(at: time) }
            state = .scrolling(center: start, hasBegun: false)
            return scroll(at: time)
        case let .armed(id, start):
            guard let point = fingers[id], point.distance(to: start) > Self.moveTolerance else { return [] }
            state = .dragging(id: id, start: start, last: point, hasMoved: true)
            return [.down(start, clicks: 1), .drag(point)]
        case let .dragging(id, start, last, hasMoved):
            guard let point = fingers[id], point != last else { return [] }
            state = .dragging(id: id, start: start, last: point,
                              hasMoved: hasMoved || point.distance(to: start) > Self.moveTolerance)
            return [.drag(point)]
        case let .deciding(first, second, _):
            return decide(first, second, at: time)
        case .scrolling:
            return scroll(at: time)
        case .idle, .coasting, .finished:
            return []
        }
    }

    public mutating func ended(_ touches: [Int: Point], at time: Double) -> [Action] {
        var actions = moved(touches, at: time)
        let lifted = touches.keys.filter { fingers.removeValue(forKey: $0) != nil }
        guard !lifted.isEmpty else { return actions }
        // Lifting shows that these fingers were not about to scroll.
        if case let .deciding(first, second, landed) = state { actions += pressSecond(first, second, landed: landed) }
        switch state {
        case let .pressed(id, start, _, stoppedPage) where lifted.contains(id):
            if !stoppedPage {
                let clicks = clickCount(at: start, time: time)
                lastTap = (start, time, clicks)
                actions += [.down(start, clicks: clicks), .up(start)]
            }
            state = .finished
        case let .armed(id, start) where lifted.contains(id):
            actions.append(.rightClick(start))
            state = .finished
        case let .dragging(id, _, last, _) where lifted.contains(id):
            actions.append(.up(last))
            state = .finished
        case let .scrolling(point, hasBegun):
            guard fingers.isEmpty else {
                // The fingers that are left go on scrolling, without a jump.
                state = .scrolling(center: center, hasBegun: hasBegun)
                break
            }
            state = .finished
            guard hasBegun else { break }
            actions.append(.scroll(at: point, dx: 0, dy: 0, phase: .ended))
            if let momentum = Momentum(velocity: flick.velocity(at: time), at: time) {
                actions.append(.scroll(at: point, dx: 0, dy: 0, phase: .momentumBegan))
                state = .coasting(momentum, at: point)
                return actions
            }
        default:
            break
        }
        if fingers.isEmpty { state = .idle }
        return actions
    }

    /// Ends everything: lets go of the mouse button and stops scrolling.
    public mutating func cancel() -> [Action] {
        defer { state = .idle; fingers = [:]; lastTap = nil }
        switch state {
        case let .dragging(_, _, last, _): return [.up(last)]
        case let .deciding(first, _, _): return [.up(first.last)]
        case let .scrolling(point, true): return [.scroll(at: point, dx: 0, dy: 0, phase: .ended)]
        case let .coasting(_, point): return [.scroll(at: point, dx: 0, dy: 0, phase: .momentumEnded)]
        case .idle, .pressed, .armed, .scrolling, .finished: return []
        }
    }

    /// Notices holding still, and moves the page after a flick.
    public mutating func tick(at time: Double) -> [Action] {
        switch state {
        case let .pressed(id, start, began, false) where time - began >= Self.holdTime:
            state = .armed(id: id, start: start)
            lastTap = nil
            return [.armed(start)]
        case let .deciding(first, second, landed) where time - landed >= Self.decisionTime:
            return pressSecond(first, second, landed: landed)
        case .coasting(var momentum, let point):
            let (dx, dy) = momentum.advance(to: time)
            state = momentum.isOver ? .idle : .coasting(momentum, at: point)
            return [.scroll(at: point, dx: dx, dy: dy, phase: momentum.isOver ? .momentumEnded : .momentumChanged)]
        default:
            return []
        }
    }

    private mutating func pressAtOnce(_ touches: [Int: Point], at time: Double) -> [Action] {
        var actions: [Action] = []
        if case let .coasting(_, point) = state {
            actions.append(.scroll(at: point, dx: 0, dy: 0, phase: .momentumEnded))
            state = .idle
        }
        for (id, point) in touches.sorted(by: { $0.key < $1.key }) {
            if case let .deciding(first, second, landed) = state { actions += pressSecond(first, second, landed: landed) }
            switch state {
            case let .scrolling(_, hasBegun):
                state = .scrolling(center: center, hasBegun: hasBegun)
                continue
            case let .dragging(other, start, last, hasMoved):
                if hasMoved { continue }
                if let lastTap, time - lastTap.time <= Self.pairTime, point.distance(to: start) <= Self.pairDistance {
                    state = .deciding(first: Finger(id: other, start: start, last: last),
                                      second: Finger(id: id, start: point, last: point), time: time)
                    continue
                }
                actions.append(.up(last))
            case .idle, .pressed, .armed, .deciding, .coasting, .finished:
                break
            }
            actions.append(pressNow(id, at: point, time: time))
        }
        return actions
    }

    private mutating func pressNow(_ id: Int, at point: Point, time: Double) -> Action {
        let clicks = clickCount(at: point, time: time)
        lastTap = (point, time, clicks)
        state = .dragging(id: id, start: point, last: point, hasMoved: false)
        return .down(point, clicks: clicks)
    }

    /// Two fingers landed together. Finds out from how they move what they are.
    private mutating func decide(_ first: Finger, _ second: Finger, at time: Double) -> [Action] {
        guard let a = fingers[first.id], let b = fingers[second.id] else { return [] }
        let far = Self.moveTolerance, some = far / 2
        let (movedA, movedB) = (a.distance(to: first.start), b.distance(to: second.start))
        guard max(movedA, movedB) > far else { return tick(at: time) }
        let sameWay = (a.x - first.start.x) * (b.x - second.start.x) + (a.y - first.start.y) * (b.y - second.start.y) > 0
        if min(movedA, movedB) > some, sameWay {
            flick = FlickTracker(at: time)
            state = .scrolling(center: Point(x: (first.start.x + second.start.x) / 2, y: (first.start.y + second.start.y) / 2),
                               hasBegun: false)
            return [.up(first.last)] + scroll(at: time)
        }
        if movedB <= some {
            // The first finger is on a fader, which keeps the button.
            state = .dragging(id: first.id, start: first.start, last: a, hasMoved: true)
            return [.drag(a)]
        }
        return pressSecond(first, second, landed: time)
    }

    /// The second of two fingers is a press of its own, so it takes the button over.
    private mutating func pressSecond(_ first: Finger, _ second: Finger, landed: Double) -> [Action] {
        var actions: [Action] = [.up(first.last), pressNow(second.id, at: second.start, time: landed)]
        if let point = fingers[second.id], point != second.start {
            state = .dragging(id: second.id, start: second.start, last: point,
                              hasMoved: point.distance(to: second.start) > Self.moveTolerance)
            actions.append(.drag(point))
        }
        return actions
    }

    private mutating func press(at time: Double, stoppedPage: Bool) {
        flick = FlickTracker(at: time)
        if fingers.count > 1 {
            state = .scrolling(center: center, hasBegun: false)
        } else if let (id, point) = fingers.first {
            state = .pressed(id: id, start: point, time: time, stoppedPage: stoppedPage)
        } else {
            state = .idle
        }
    }

    private mutating func scroll(at time: Double) -> [Action] {
        guard case let .scrolling(old, hasBegun) = state else { return [] }
        let new = center
        guard new != old else { return [] }
        state = .scrolling(center: new, hasBegun: true)
        lastTap = nil
        let (dx, dy) = (new.x - old.x, new.y - old.y)
        flick.moved(dx: dx, dy: dy, at: time)
        // The page under the place where the fingers landed is the one that moves.
        return [.scroll(at: hasBegun ? new : old, dx: dx, dy: dy, phase: hasBegun ? .changed : .began)]
    }

    private var center: Point {
        let count = Double(max(fingers.count, 1))
        return Point(x: fingers.values.reduce(0) { $0 + $1.x } / count,
                     y: fingers.values.reduce(0) { $0 + $1.y } / count)
    }

    private func clickCount(at point: Point, time: Double) -> Int {
        guard let lastTap, time - lastTap.time <= Self.doubleTapTime,
              point.distance(to: lastTap.point) <= Self.doubleTapDistance else { return 1 }
        return min(lastTap.clicks + 1, 3)
    }
}
