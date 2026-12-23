import Foundation

/// Follows frames from the screen to the device, for the log and the settings window. Used only from the video queue.
struct StreamStats {
    struct Summary {
        /// Pictures that the device showed.
        let shown: Int
        let text: String
    }

    /// Frames that macOS delivered, and how many of them were replaced by a newer one before they were sent.
    var captured = 0, replaced = 0
    /// Frames that the device handed to its display, and how many came so close together that one was never seen.
    var shown = 0, bunched = 0
    private var bytes = 0
    /// From the screen changing to the picture reaching this app, compressing, and from the screen to the device's answer.
    private var capture = DelayStats(), encode = DelayStats(), total = DelayStats()
    private var sent: [UInt32: Double] = [:]
    private var lastAnswer = 0.0

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    mutating func captured(displayedAt time: Double) {
        captured += 1
        capture.add(seconds: Self.now - time)
    }

    mutating func sent(_ sequence: UInt32, displayedAt time: Double, encodeStart: Double, bytes count: Int) {
        encode.add(seconds: Self.now - encodeStart)
        sent[sequence] = time
        bytes += count
    }

    mutating func answered(_ sequence: UInt32) {
        let now = Self.now
        shown += 1
        if now - lastAnswer < 0.006 { bunched += 1 }
        lastAnswer = now
        if let time = sent.removeValue(forKey: sequence) { total.add(seconds: now - time) }
        if sent.count > 100 { sent = [:] }
    }

    /// Sums up and starts again. A frame that waited, or a still screen shown again, has an old time.
    mutating func take() -> Summary {
        func text(_ stats: inout DelayStats) -> String {
            let value = stats.take()
            return String(format: "%.1f/%.1f", value.average, value.high)
        }
        defer { (captured, replaced, shown, bunched, bytes) = (0, 0, 0, 0, 0) }
        let line = "captured \(captured) replaced \(replaced) shown \(shown) bunched \(bunched) "
            + "capture \(text(&capture)) encode \(text(&encode)) total \(text(&total)) ms "
            + String(format: "%.1f Mbit", Double(bytes) * 8 / 1e6)
        return Summary(shown: shown, text: line)
    }
}
