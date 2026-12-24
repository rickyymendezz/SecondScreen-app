import Foundation

/// What the pen did at one moment.
public struct PenSample: Equatable, Sendable {
    /// One message holds at least one, and no more than this.
    public static let maximumCount = 255

    /// By the device's clock.
    public let time: Double
    public let phase: FingerTouch.Phase
    /// Fractions of the shared picture, from 0 to 1.
    public let x, y: Float
    /// From 0 to 1.
    public let pressure: Float
    /// In radians: 0 is flat, a quarter turn is upright.
    public let altitude: Float
    /// In radians: 0 when the pen's end points right, a quarter turn when it points to the bottom of the picture.
    public let azimuth: Float

    public init(time: Double, phase: FingerTouch.Phase, x: Float, y: Float, pressure: Float, altitude: Float, azimuth: Float) {
        (self.time, self.phase, self.x, self.y) = (time, phase, x, y)
        (self.pressure, self.altitude, self.azimuth) = (pressure, altitude, azimuth)
    }
}

/// What the device knows about its pen.
public struct PenAbilities: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let pressure = PenAbilities(rawValue: 1)
    public static let tilt = PenAbilities(rawValue: 2)
}

/// Follows the pen from landing to lifting, on the computer.
public struct PenTracker {
    public struct Contact: Equatable {
        public var x, y: Float
        /// From 0 to 1.
        public var pressure: Double
        /// From -1 to 1, a quarter turn each: to the right, and away from the person.
        public var tiltX = 0.0, tiltY = 0.0
        public var clicks = 1
    }

    public enum Action: Equatable {
        case down(Contact), drag(Contact), up(Contact)
    }

    /// For a pen that knows no pressure.
    static let plainPressure = 0.5
    static let doubleTapTime = 0.35
    static let doubleTapDistance: Float = 0.015

    private var contact: Contact?
    private var last: (x: Float, y: Float, time: Double, clicks: Int)?

    public init() {}

    public var isDown: Bool { contact != nil }

    public mutating func receive(_ samples: [PenSample], knows: PenAbilities) -> [Action] {
        samples.flatMap { sample -> [Action] in
            switch sample.phase {
            case .down:
                let lifted = cancel()
                var new = Self.contact(sample, knows: knows)
                if let last, sample.time - last.time < Self.doubleTapTime,
                   abs(last.x - sample.x) < Self.doubleTapDistance, abs(last.y - sample.y) < Self.doubleTapDistance {
                    new.clicks = last.clicks + 1
                }
                last = (sample.x, sample.y, sample.time, new.clicks)
                contact = new
                return lifted + [.down(new)]
            case .move, .up:
                guard let old = contact else { return [] }
                var new = Self.contact(sample, knows: knows)
                new.clicks = old.clicks
                contact = new
                return sample.phase == .move ? [.drag(new)] : cancel()
            case .cancel:
                return cancel()
            }
        }
    }

    /// Lifts the pen where it was last.
    public mutating func cancel() -> [Action] {
        guard var last = contact else { return [] }
        contact = nil
        last.pressure = 0
        return [.up(last)]
    }

    private static func contact(_ sample: PenSample, knows: PenAbilities) -> Contact {
        var new = Contact(x: sample.x, y: sample.y, pressure: plainPressure)
        if knows.contains(.pressure) { new.pressure = min(max(Double(sample.pressure), 0), 1) }
        if knows.contains(.tilt) {
            let altitude = min(max(Double(sample.altitude), 0), .pi / 2), azimuth = Double(sample.azimuth)
            // Not quite flat, or a rounding error would count as a full turn.
            func turn(_ part: Double) -> Double { atan2(cos(altitude) * part, max(sin(altitude), 0.001)) / (.pi / 2) }
            new.tiltX = turn(cos(azimuth))
            new.tiltY = -turn(sin(azimuth))
        }
        return new
    }
}
