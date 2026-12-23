/// Limits how many frames are on their way to the device.
///
/// Frames are skipped before encoding, never after, because each encoded frame
/// depends on the one before it. The newest skipped frame is kept, so that the
/// device always ends up showing the latest picture.
public struct FrameGate<Frame> {
    private let limit: Int
    private var inFlight = 0
    private var waiting: Frame?
    /// Whether a frame is waiting that a newer one would replace.
    public var isWaiting: Bool { waiting != nil }

    public init(limit: Int) { self.limit = limit }

    /// Returns the frame if it can be encoded now, or keeps it for later.
    public mutating func offer(_ frame: Frame) -> Frame? {
        guard inFlight < limit else {
            waiting = frame
            return nil
        }
        waiting = nil
        inFlight += 1
        return frame
    }

    /// Call when a frame was shown or lost. Returns a kept frame to encode next.
    public mutating func finished() -> Frame? {
        inFlight = max(0, inFlight - 1)
        guard let frame = waiting else { return nil }
        return offer(frame)
    }
}
