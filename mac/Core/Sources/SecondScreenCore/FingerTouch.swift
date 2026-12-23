/// What one finger did. Positions are fractions of the shared picture, from 0 to 1.
public struct FingerTouch: Equatable, Sendable {
    public enum Phase: UInt8, Sendable { case down = 1, move, up, cancel }

    /// As many as an iPad can tell apart, and more than it reports without its own gestures.
    public static let maximumCount = 10

    /// The same from landing to lifting, from 0 to 9.
    public let id: UInt8
    public let phase: Phase
    public let x, y: Float

    public init(id: UInt8, phase: Phase, x: Float, y: Float) {
        (self.id, self.phase, self.x, self.y) = (id, phase, x, y)
    }
}

/// Gives each finger on the device a small number of its own.
public struct FingerIDs<Key: Hashable> {
    public private(set) var used: [Key: UInt8] = [:]

    public init() {}

    /// Returns nil when all numbers are taken.
    public mutating func add(_ key: Key) -> UInt8? {
        if let id = used[key] { return id }
        guard let id = (0..<UInt8(FingerTouch.maximumCount)).first(where: { !used.values.contains($0) }) else { return nil }
        used[key] = id
        return id
    }

    public mutating func remove(_ key: Key) -> UInt8? { used.removeValue(forKey: key) }
    public mutating func removeAll() { used = [:] }
}

/// Turns the fingers that the device reports into mouse actions, on the computer.
///
/// Positions become points on the device, so that distances mean the same on every screen.
public struct TouchTranslator {
    public private(set) var width = 1.0, height = 1.0
    private var gestures = GestureMachine()
    /// From the device's clock to this one.
    private var clockOffset = 0.0

    public init() {}

    public var needsTicks: Bool { gestures.needsTicks }

    /// `width` and `height` are the size of the picture on the device, in points.
    public mutating func receive(_ fingers: [FingerTouch], at time: Double, width: Float, height: Float,
                                 now: Double) -> [GestureMachine.Action] {
        guard width > 0, height > 0 else { return [] }
        (self.width, self.height) = (Double(width), Double(height))
        clockOffset = now - time
        func positions(_ phase: FingerTouch.Phase) -> [Int: Point] {
            Dictionary(fingers.filter { $0.phase == phase }.map {
                (Int($0.id), Point(x: Double($0.x) * self.width, y: Double($0.y) * self.height))
            }, uniquingKeysWith: { $1 })
        }
        // iPadOS took the fingers away, for example for a gesture of its own.
        if fingers.contains(where: { $0.phase == .cancel }) { return gestures.cancel() }
        let down = positions(.down), moved = positions(.move), up = positions(.up)
        var actions: [GestureMachine.Action] = []
        if !moved.isEmpty { actions += gestures.moved(moved, at: time) }
        if !up.isEmpty { actions += gestures.ended(up, at: time) }
        // Without any finger, someone touched beside the picture.
        if !down.isEmpty || fingers.isEmpty { actions += gestures.began(down, at: time) }
        return actions
    }

    public mutating func tick(now: Double) -> [GestureMachine.Action] { gestures.tick(at: now - clockOffset) }
    public mutating func change(to style: TouchStyle) -> [GestureMachine.Action] {
        style == gestures.style ? [] : gestures.change(to: style)
    }
    public mutating func cancel() -> [GestureMachine.Action] { gestures.cancel() }

    public func fraction(of point: Point) -> (x: Float, y: Float) { (Float(point.x / width), Float(point.y / height)) }
}
