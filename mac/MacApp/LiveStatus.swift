import Combine

/// What is being sent right now. Only the settings window watches this, and only while it can be seen.
@MainActor
final class LiveStatus: ObservableObject {
    struct Reading: Equatable {
        let width: Int, height: Int
        /// Pictures that the device showed in the last second.
        let pictures: Int
    }

    @Published private(set) var reading: Reading?

    var isWatched = false {
        didSet { if !isWatched { reading = nil } }
    }

    func update(_ new: Reading?) {
        guard isWatched, new != reading else { return }
        reading = new
    }
}
