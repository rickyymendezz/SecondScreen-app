import Foundation

/// Measures how fast the content was moving when the fingers were lifted.
struct FlickTracker {
    /// Only the last moments count, so that slowing down before lifting is respected.
    static let window = 0.1

    private var offset = Point(x: 0, y: 0)
    private var samples: [(time: Double, offset: Point)]

    init(at time: Double) { samples = [(time, offset)] }

    mutating func moved(dx: Double, dy: Double, at time: Double) {
        offset = Point(x: offset.x + dx, y: offset.y + dy)
        samples.append((time, offset))
        samples.removeAll { time - $0.time > Self.window }
    }

    /// Points per second.
    func velocity(at time: Double) -> Point {
        guard let first = samples.first(where: { time - $0.time <= Self.window }) else { return Point(x: 0, y: 0) }
        // Events can arrive almost together, which must not look like great speed.
        let duration = max(time - first.time, 0.01)
        return Point(x: (offset.x - first.offset.x) / duration, y: (offset.y - first.offset.y) / duration)
    }
}

/// Movement that goes on after a flick and slows down like a scroll view on iPadOS.
struct Momentum: Equatable {
    /// The normal rate of UIScrollView: speed falls to 0.998 of itself every millisecond.
    private static let decay = -1000 * log(0.998)
    private static let slowestStart = 50.0
    private static let slowest = 10.0

    private var velocity: Point
    private var time: Double

    /// Returns nil if the movement is too slow to go on.
    init?(velocity: Point, at time: Double) {
        guard Self.speed(velocity) >= Self.slowestStart else { return nil }
        self.velocity = velocity
        self.time = time
    }

    var isOver: Bool { Self.speed(velocity) < Self.slowest }

    /// The distance covered since the last call.
    mutating func advance(to now: Double) -> (dx: Double, dy: Double) {
        let left = exp(-Self.decay * max(now - time, 0))
        let distance = (1 - left) / Self.decay
        defer {
            velocity = Point(x: velocity.x * left, y: velocity.y * left)
            time = max(now, time)
        }
        return (velocity.x * distance, velocity.y * distance)
    }

    private static func speed(_ velocity: Point) -> Double { velocity.distance(to: Point(x: 0, y: 0)) }
}
