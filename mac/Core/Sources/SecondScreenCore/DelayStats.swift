/// Collects delays and sums them up.
public struct DelayStats {
    private var values: [Double] = []

    public init() {}

    public mutating func add(seconds: Double) { values.append(seconds * 1000) }

    /// The average and the 95th percentile in milliseconds since the last call.
    public mutating func take() -> (average: Double, high: Double) {
        guard !values.isEmpty else { return (0, 0) }
        defer { values = [] }
        let sorted = values.sorted()
        return (sorted.reduce(0, +) / Double(sorted.count), sorted[(sorted.count - 1) * 95 / 100])
    }
}
