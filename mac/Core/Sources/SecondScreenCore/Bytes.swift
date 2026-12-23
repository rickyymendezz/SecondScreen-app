import Foundation

/// Writes big-endian values into a byte buffer.
struct ByteWriter {
    private(set) var data = Data()

    mutating func write<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    mutating func write(_ value: Float) { write(value.bitPattern) }

    /// Writes a 32-bit length followed by the bytes.
    mutating func write(block: Data) {
        write(UInt32(block.count))
        data.append(block)
    }

    mutating func write(raw: Data) { data.append(raw) }
}

/// Reads big-endian values and throws instead of reading past the end.
struct ByteReader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var remaining: Int { data.endIndex - offset }

    mutating func read<T: FixedWidthInteger>(_ type: T.Type = T.self) throws -> T {
        let bytes = try readBytes(MemoryLayout<T>.size)
        return bytes.reduce(T.zero) { ($0 << 8) | T(truncatingIfNeeded: $1) }
    }

    mutating func readFloat() throws -> Float {
        let value = Float(bitPattern: try read(UInt32.self))
        guard value.isFinite else { throw WireError.malformed }
        return value
    }

    mutating func readBlock() throws -> Data {
        try readBytes(Int(try read(UInt32.self)))
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw WireError.malformed }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func readRest() throws -> Data { try readBytes(remaining) }
}
