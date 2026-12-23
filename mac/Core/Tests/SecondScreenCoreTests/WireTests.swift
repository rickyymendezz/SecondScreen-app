import XCTest
@testable import SecondScreenCore

final class WireTests: XCTestCase {
    static let samples: [Message] = [
        .hello(version: 1, name: "Test iPad é", pixelWidth: 2360, pixelHeight: 1640),
        .videoConfig(width: 2360, height: 1476, parameterSets: [Data([1, 2, 3]), Data(), Data([9])]),
        .videoFrame(sequence: .max, isKeyframe: true, data: Data(repeating: 7, count: 70_000)),
        .videoFrame(sequence: 0, isKeyframe: false, data: Data()),
        .ack(sequence: 123_456),
        .needKeyframe,
        .touches([FingerTouch(id: 0, phase: .down, x: 0, y: 1), FingerTouch(id: 9, phase: .move, x: 0.25, y: 0.5),
                  FingerTouch(id: 3, phase: .up, x: 0.1, y: 0.9), FingerTouch(id: 4, phase: .cancel, x: 0, y: 0)],
                 time: 12_345.678, width: 1180, height: 738),
        .touches([], time: 0, width: 1, height: 1),
        .armed(x: 0.3, y: 0.4),
        .showScreen,
    ]

    func testMessagesSurviveARoundTripInAnyPieceSize() throws {
        let stream = Self.samples.reduce(Data()) { $0 + $1.encoded() }
        for size in [1, 5, 6, 7, 1000, stream.count] {
            // One byte at a time over the large frame is slow and proves nothing more.
            let samples = size == 1 ? Self.samples.filter { $0.encoded().count < 1000 } : Self.samples
            let bytes = samples.reduce(Data()) { $0 + $1.encoded() }
            var parser = MessageParser()
            var received: [Message] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                received += try parser.append(bytes.subdata(in: start..<min(start + size, bytes.count)))
            }
            XCTAssertEqual(received, samples, "piece size \(size)")
        }
    }

    func testShowScreenOnTheWire() {
        XCTAssertEqual(Array(Message.showScreen.encoded()), [0x53, 8, 0, 0, 0, 1, 1])
        XCTAssertEqual(Message.protocolVersion, 6)
    }

    /// The other side may be a version that knows more.
    func testUnknownMessagesAreSkippedInAnyPieceSize() throws {
        var stream = Message.ack(sequence: 1).encoded()
        for type: UInt8 in [0, 9, 10, 11, 12, 99, 255] { stream += [0x53, type, 0, 0, 0, 3, 0x53, 4, 0] }
        stream += [0x53, 200, 0, 0, 0, 0]
        for kind: UInt8 in [0, 2, 255] { stream += [0x53, 8, 0, 0, 0, 6, kind, 0, 0, 0, 1, 65] }
        stream += Message.showScreen.encoded() + Message.ack(sequence: 2).encoded()
        for size in [1, 5, 6, 7, stream.count] {
            var parser = MessageParser()
            var received: [Message] = []
            for start in stride(from: 0, to: stream.count, by: size) {
                received += try parser.append(stream.subdata(in: start..<min(start + size, stream.count)))
            }
            XCTAssertEqual(received, [.ack(sequence: 1), .showScreen, .ack(sequence: 2)], "piece size \(size)")
        }
    }

    func testBrokenInputIsRejected() {
        func parse(_ bytes: [UInt8]) throws { var p = MessageParser(); _ = try p.append(Data(bytes)) }
        XCTAssertThrowsError(try parse([0, 1, 0, 0, 0, 0]))
        XCTAssertThrowsError(try parse([0x53, 3, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertThrowsError(try parse([0x53, 99, 0xFF, 0xFF, 0xFF, 0xFF]), "too long, also for an unknown type")
        XCTAssertThrowsError(try parse([0x53, 8, 0, 0, 0, 0]), "nothing to show")
        XCTAssertThrowsError(try parse([0x53, 4, 0, 0, 0, 1, 0]), "short payload")
        XCTAssertThrowsError(try parse([0x53, 2, 0, 0, 0, 13, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0xFF, 0xFF, 0xFF, 0xFF]))
        let good = FingerTouch(id: 0, phase: .move, x: 0, y: 0)
        func touches(_ fingers: [FingerTouch], time: Double = 0) -> [UInt8] {
            Array(Message.touches(fingers, time: time, width: 1, height: 1).encoded())
        }
        XCTAssertNoThrow(try parse(touches([good])))
        XCTAssertThrowsError(try parse(touches([FingerTouch(id: 0, phase: .move, x: .nan, y: 0)])))
        XCTAssertThrowsError(try parse(touches([good], time: .infinity)))
        XCTAssertThrowsError(try parse(touches([FingerTouch(id: 10, phase: .move, x: 0, y: 0)])), "no such finger")
        XCTAssertThrowsError(try parse(touches(Array(repeating: good, count: 11))), "too many fingers")
        var phase = touches([good])
        phase[6 + 17 + 1] = 5
        XCTAssertThrowsError(try parse(phase), "no such phase")
    }
}
