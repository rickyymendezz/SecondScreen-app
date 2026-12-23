import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// One connected device: sends it the screen and passes its touches on.
final class StreamSession: @unchecked Sendable {
    enum Event: Equatable {
        case deviceReady(name: String)
        case captureRunning
        case failed(AppModel.Problem)
        /// The device cannot have a display of its own.
        case extendFailed
        /// Someone pressed "Stop Sharing" in the macOS menu bar.
        case stoppedByUser
        case closed
    }

    let connection: MessageConnection
    private let onEvent: (Event) -> Void
    private let touches: TouchInjector
    @MainActor private lazy var pointer = PointerHider { [weak self] _ in self?.updatePointer() }
    private var pointerWork: Task<Void, Never>?
    private let extended: ExtendedDisplay

    /// Guards the values used while frames are flowing.
    private let video = DispatchQueue(label: "secondscreen.video", qos: .userInteractive)
    private var gate = FrameGate<ScreenCapture.Frame>(limit: 3)
    private var encoder: VideoEncoder?
    private var lastFrame: ScreenCapture.Frame?
    private var sequence: UInt32 = 0
    private var stats = StreamStats()

    /// Used on the main thread only.
    private var settings: StreamSettings
    private var device: (width: Int, height: Int)?
    private var capture: ScreenCapture?
    private(set) var captureSize: (width: Int, height: Int)?
    private var captured: DisplayState?
    private var captureWork: Task<Void, Never>?
    private var isEnded = false

    /// `onEvent` can run on any thread.
    init(connection: MessageConnection, settings: StreamSettings, extended: ExtendedDisplay, onEvent: @escaping (Event) -> Void) {
        self.connection = connection
        self.settings = settings
        self.extended = extended
        self.onEvent = onEvent
        touches = TouchInjector(onArmed: { [connection] in connection.send(.armed(x: $0, y: $1)) })
        touches.isEnabled = settings.touch
        touches.setStyle(settings.touchStyle)
    }

    func start() {
        connection.start(onMessage: { [weak self] in self?.receive($0) },
                         onClose: { [onEvent] in onEvent(.closed) })
    }

    @MainActor
    func end() {
        guard !isEnded else { return }
        isEnded = true
        connection.close()
        touches.stop()
        pointer.show()
        extended.removeAfterGracePeriod()
        restartCapture()
    }

    @MainActor
    func apply(_ new: StreamSettings) {
        let old = settings
        settings = new
        touches.isEnabled = new.touch
        if old.touch != new.touch, device != nil { connection.send(.penReady(new.touch)) }
        if old.touchStyle != new.touchStyle { touches.setStyle(new.touchStyle) }
        if !new.touch { pointer.show() }
        if old.frameRate != new.frameRate || old.quality != new.quality || old.display != new.display { restartCapture() }
    }

    /// What happened to the frames since the last call.
    func takeStats() -> StreamStats.Summary { video.sync { stats.take() } }

    // MARK: Messages from the device

    private func receive(_ message: Message) {
        switch message {
        case let .hello(version, name, width, height):
            guard version == Message.protocolVersion else {
                onEvent(.failed(.wrongVersion))
                return
            }
            onEvent(.deviceReady(name: name))
            Task { @MainActor in
                self.device = (Int(width), Int(height))
                // The device waits to be told what to show.
                self.connection.send(.showScreen)
                self.connection.send(.penReady(self.settings.touch))
                self.restartCapture()
            }
        case let .ack(sequence):
            video.async { [self] in
                stats.answered(sequence)
                if let frame = gate.finished() { encode(frame) }
            }
        case .needKeyframe:
            video.async { [self] in
                encoder?.forceKeyframe()
                // A still screen produces no new frames, so send the last one again.
                if let lastFrame, let frame = gate.offer(lastFrame) { encode(frame) }
            }
        case let .touches(fingers, time, width, height):
            touches.receive(fingers, time: time, width: width, height: height)
            Task { @MainActor in if self.settings.touch, !self.isEnded { self.pointer.touched() } }
        case let .pen(samples, knows):
            touches.receive(samples, knows: knows)
            Task { @MainActor in if self.settings.touch, !self.isEnded { self.pointer.touched() } }
        case .videoConfig, .videoFrame, .armed, .showScreen, .penReady:
            break
        }
    }

    // MARK: Capture

    /// What the capture was set up for.
    private struct DisplayState: Equatable {
        let id: CGDirectDisplayID
        let width: Int, height: Int
        /// In points, which changes with the text size.
        let scaledWidth: Int, scaledHeight: Int
        let refreshRate: Double

        init?(_ id: CGDirectDisplayID) {
            guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
            self.id = id
            (width, height) = (mode.pixelWidth, mode.pixelHeight)
            (scaledWidth, scaledHeight) = (mode.width, mode.height)
            refreshRate = mode.refreshRate
        }
    }

    /// macOS also reports it when only the Dock or the menu bar moved. A new start would make the picture skip then.
    @MainActor
    func displaysChanged() {
        let target = targetDisplay(mode: settings.display, main: CGMainDisplayID(), extended: captured?.id)
        if let captured, let target, DisplayState(target) == captured { return }
        restartCapture()
    }

    /// Stops any running capture, then starts a new one if the session is live.
    /// Calls are run one after another.
    @MainActor
    func restartCapture() {
        let previous = captureWork
        captureWork = Task { @MainActor in
            await previous?.value
            await capture?.stop()
            capture = nil
            captureSize = nil
            captured = nil
            guard !isEnded, let device else { return }
            do {
                try await startCapture(device: device)
                onEvent(.captureRunning)
            } catch CaptureError.noExtendedDisplay {
                onEvent(.extendFailed)
            } catch {
                onEvent(.failed(CGPreflightScreenCaptureAccess() ? .capture(error.localizedDescription) : .screenRecording))
            }
        }
    }

    @MainActor
    private func startCapture(device: (width: Int, height: Int)) async throws {
        var extendedID: CGDirectDisplayID?
        if settings.display == .extend {
            extendedID = try await extended.prepare(deviceWidth: device.width, deviceHeight: device.height)
            // The device may have gone while macOS was arranging the display.
            if isEnded { extended.removeAfterGracePeriod() }
        } else {
            extended.remove()
        }
        guard let display = targetDisplay(mode: settings.display, main: CGMainDisplayID(), extended: extendedID) else {
            throw CaptureError.noExtendedDisplay
        }
        guard let state = DisplayState(display) else { throw CaptureError.noDisplay }
        let isSharp = settings.quality == .sharp
        let size = videoSize(displayWidth: state.width, displayHeight: state.height,
                             deviceWidth: device.width, deviceHeight: device.height,
                             scale: isSharp ? 1 : 0.75)
        let frameRate = settings.frameRate
        let encoder = try VideoEncoder(width: size.width, height: size.height, frameRate: frameRate,
                                       bitsPerSecond: isSharp ? 80_000_000 : 30_000_000)
        touches.display = display
        video.sync {
            self.encoder = encoder
            lastFrame = nil
        }
        let capture = ScreenCapture(
            onFrame: { [weak self] new in
                guard let self else { return }
                self.lastFrame = new
                self.stats.captured(displayedAt: new.time)
                if self.gate.isWaiting { self.stats.replaced += 1 }
                if let frame = self.gate.offer(new) { self.encode(frame) }
            },
            onStopped: { [weak self] byUser in
                if byUser {
                    self?.onEvent(.stoppedByUser)
                    return
                }
                // For example after a display was removed. Give macOS a moment first.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    self?.restartCapture()
                }
            }
        )
        try await capture.start(display: display, width: size.width, height: size.height,
                                frameRate: frameRate, showsCursor: !pointer.isHidden, queue: video)
        self.capture = capture
        captureSize = size
        captured = state
    }

    @MainActor
    private func updatePointer() {
        let previous = pointerWork
        pointerWork = Task { @MainActor in
            await previous?.value
            await capture?.setCursor(visible: !pointer.isHidden)
        }
    }

    /// Runs on the video queue.
    private func encode(_ frame: ScreenCapture.Frame) {
        guard let encoder else {
            _ = gate.finished()
            return
        }
        let start = StreamStats.now
        encoder.encode(frame.buffer) { [weak self] result in
            guard let self else { return }
            self.video.async { self.deliver(result, from: encoder, displayedAt: frame.time, encodeStart: start) }
        }
    }

    private func deliver(_ result: VideoEncoder.Output?, from source: VideoEncoder, displayedAt time: Double, encodeStart: Double) {
        guard let result, source === encoder else {
            // Nothing was sent, so no answer will come back for this frame.
            if let frame = gate.finished() { encode(frame) }
            return
        }
        if let parameterSets = result.parameterSets {
            connection.send(.videoConfig(width: UInt32(source.width), height: UInt32(source.height),
                                         parameterSets: parameterSets))
        }
        sequence &+= 1
        stats.sent(sequence, displayedAt: time, encodeStart: encodeStart, bytes: result.data.count)
        connection.send(.videoFrame(sequence: sequence, isKeyframe: result.isKeyframe, data: result.data))
    }
}
