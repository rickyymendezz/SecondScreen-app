import CoreMedia
import CoreVideo
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay
    case noExtendedDisplay
    case encoder(OSStatus)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "the display was not found"
        case .noExtendedDisplay: return "macOS did not allow another display"
        case let .encoder(status): return "the video encoder did not start (\(status))"
        }
    }
}

/// Delivers a new picture each time the display changes.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// A picture and the system uptime at which the display showed it.
    struct Frame {
        let buffer: CVPixelBuffer
        let time: Double
    }

    private let onFrame: (Frame) -> Void
    private let onStopped: (_ byUser: Bool) -> Void
    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?

    /// - Parameters:
    ///   - onFrame: Runs on the queue given to `start`.
    ///   - onStopped: Runs when macOS ends the capture, not after `stop`.
    init(onFrame: @escaping (Frame) -> Void, onStopped: @escaping (_ byUser: Bool) -> Void) {
        self.onFrame = onFrame
        self.onStopped = onStopped
    }

    func start(display id: CGDirectDisplayID, width: Int, height: Int, frameRate: Int, showsCursor: Bool, queue: DispatchQueue) async throws {
        let display = try await Self.find(id)

        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = Self.interval(frameRate: frameRate, display: id)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        configuration.showsCursor = showsCursor
        // Room for frames being encoded, one waiting and the last one shown.
        configuration.queueDepth = 8

        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                              configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        self.configuration = configuration
    }

    func setCursor(visible: Bool) async {
        guard let stream, let configuration, configuration.showsCursor != visible else { return }
        configuration.showsCursor = visible
        // If macOS refuses, the pointer just stays as it was.
        try? await stream.updateConfiguration(configuration)
    }

    /// The shortest time between two frames, or zero for every one that the display shows.
    ///
    /// Frames are never exactly evenly spaced, and macOS skips one that comes a little early. So set no
    /// limit where the display itself is the limit, and otherwise leave some room.
    private static func interval(frameRate: Int, display: CGDirectDisplayID) -> CMTime {
        // Some displays report 0. Those run at 60.
        let refreshRate = CGDisplayCopyDisplayMode(display)?.refreshRate ?? 0
        if refreshRate < Double(frameRate) + 1 { return .zero }
        return CMTime(value: 9, timescale: CMTimeScale(frameRate * 10))
    }

    /// A new display can take a moment to be listed.
    private static func find(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<10 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let display = content.displays.first(where: { $0.displayID == id }) { return display }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw CaptureError.noDisplay
    }

    func stop() async {
        // Fails harmlessly if macOS has already stopped it.
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let ticks = attachments.first?[.displayTime] as? UInt64
        onFrame(Frame(buffer: buffer, time: ticks.map { CMClockMakeHostTimeFromSystemUnits($0).seconds } ?? StreamStats.now))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // macOS has its own "Stop Sharing" button, and that choice must stick.
        onStopped((error as? SCStreamError)?.code == .userStopped)
    }
}
