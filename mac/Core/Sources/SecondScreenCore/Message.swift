import Foundation

public enum WireError: Error, Equatable {
    case malformed
    case tooLarge(Int)
}

/// Where a scroll is in its life. After the fingers lift, a flick goes on as momentum.
public enum ScrollPhase: UInt8, Sendable {
    case began = 1, changed, ended, momentumBegan, momentumChanged, momentumEnded
}

/// Everything that travels over the cable.
///
/// Each message is a marker byte, a type byte, a 32-bit big-endian payload
/// length, then the payload. A message of a type that this version does not know is skipped.
public enum Message: Equatable, Sendable {
    /// Device to computer, once, right after connecting.
    case hello(version: UInt16, name: String, pixelWidth: UInt32, pixelHeight: UInt32)
    /// Computer to device, before the first frame and whenever the format changes.
    case videoConfig(width: UInt32, height: UInt32, parameterSets: [Data])
    /// Computer to device. One HEVC frame with 4-byte NAL unit lengths.
    case videoFrame(sequence: UInt32, isKeyframe: Bool, data: Data)
    /// Device to computer, after a frame was handed to the display.
    case ack(sequence: UInt32)
    /// Device to computer, when it cannot decode without a fresh full frame.
    case needKeyframe
    /// Device to computer. What fingers did at the same time, by the device's clock, and the size of
    /// the picture on the device in points. No finger at all means a touch beside the picture.
    case touches([FingerTouch], time: Double, width: Float, height: Float)
    /// Computer to device: a finger was held long enough at this place. For the device to show.
    case armed(x: Float, y: Float)
    /// Computer to device, right after its hello: show the pictures that follow.
    case showScreen

    public static let protocolVersion: UInt16 = 6
    /// The port that the device app listens on, reachable only through the cable.
    public static let port: UInt16 = 47_823

    static let marker: UInt8 = 0x53
    static let headerSize = 6
    static let maximumPayload = 32 * 1024 * 1024

    public func encoded() -> Data {
        var body = ByteWriter()
        let type: UInt8
        switch self {
        case let .hello(version, name, width, height):
            type = 1
            body.write(version)
            body.write(block: Data(name.utf8))
            body.write(width)
            body.write(height)
        case let .videoConfig(width, height, sets):
            type = 2
            body.write(width)
            body.write(height)
            body.write(UInt8(sets.count))
            sets.forEach { body.write(block: $0) }
        case let .videoFrame(sequence, isKeyframe, data):
            type = 3
            body.write(sequence)
            body.write(UInt8(isKeyframe ? 1 : 0))
            body.write(raw: data)
        case let .ack(sequence):
            type = 4
            body.write(sequence)
        case .needKeyframe:
            type = 5
        case let .touches(fingers, time, width, height):
            type = 6
            body.write(time.bitPattern)
            body.write(width)
            body.write(height)
            body.write(UInt8(fingers.count))
            for finger in fingers {
                body.write(finger.id)
                body.write(finger.phase.rawValue)
                body.write(finger.x)
                body.write(finger.y)
            }
        case let .armed(x, y):
            type = 7
            body.write(x)
            body.write(y)
        case .showScreen:
            type = 8
            body.write(UInt8(1))
        }
        var packet = ByteWriter()
        packet.write(Self.marker)
        packet.write(type)
        packet.write(block: body.data)
        return packet.data
    }

    /// Returns nil for something that this version does not know.
    static func decode(type: UInt8, payload: Data) throws -> Message? {
        var body = ByteReader(payload)
        switch type {
        case 1:
            let version = try body.read(UInt16.self)
            let name = String(decoding: try body.readBlock(), as: UTF8.self)
            return .hello(version: version, name: name,
                          pixelWidth: try body.read(), pixelHeight: try body.read())
        case 2:
            let width = try body.read(UInt32.self)
            let height = try body.read(UInt32.self)
            let count = try body.read(UInt8.self)
            let sets = try (0..<count).map { _ in try body.readBlock() }
            return .videoConfig(width: width, height: height, parameterSets: sets)
        case 3:
            let sequence = try body.read(UInt32.self)
            let isKeyframe = try body.read(UInt8.self) == 1
            return .videoFrame(sequence: sequence, isKeyframe: isKeyframe, data: try body.readRest())
        case 4:
            return .ack(sequence: try body.read())
        case 5:
            return .needKeyframe
        case 6:
            let time = Double(bitPattern: try body.read(UInt64.self))
            let width = try body.readFloat()
            let height = try body.readFloat()
            let count = try body.read(UInt8.self)
            guard time.isFinite, count <= FingerTouch.maximumCount else { throw WireError.malformed }
            let fingers = try (0..<count).map { _ in
                let id = try body.read(UInt8.self)
                guard id < FingerTouch.maximumCount, let phase = FingerTouch.Phase(rawValue: try body.read()) else {
                    throw WireError.malformed
                }
                return FingerTouch(id: id, phase: phase, x: try body.readFloat(), y: try body.readFloat())
            }
            return .touches(fingers, time: time, width: width, height: height)
        case 7:
            return .armed(x: try body.readFloat(), y: try body.readFloat())
        case 8:
            return try body.read(UInt8.self) == 1 ? .showScreen : nil
        default:
            return nil
        }
    }
}

/// Rebuilds messages from a byte stream that arrives in arbitrary pieces.
public struct MessageParser {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ bytes: Data) throws -> [Message] {
        buffer.append(bytes)
        var messages: [Message] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= Message.headerSize {
            var header = ByteReader(buffer.subdata(in: offset..<(offset + Message.headerSize)))
            guard try header.read(UInt8.self) == Message.marker else { throw WireError.malformed }
            let type = try header.read(UInt8.self)
            let length = Int(try header.read(UInt32.self))
            guard length <= Message.maximumPayload else { throw WireError.tooLarge(length) }
            let start = offset + Message.headerSize
            guard buffer.endIndex - start >= length else { break }
            if let message = try Message.decode(type: type, payload: buffer.subdata(in: start..<(start + length))) {
                messages.append(message)
            }
            offset = start + length
        }
        if offset > buffer.startIndex { buffer = Data(buffer[offset...]) }
        return messages
    }
}
