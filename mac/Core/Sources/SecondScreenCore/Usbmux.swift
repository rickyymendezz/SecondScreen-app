import Foundation

/// An iPad or iPhone known to the system's USB device service.
public struct CableDevice: Equatable, Sendable {
    public let id: Int
    public let serial: String
}

public enum CableServiceError: Error, Equatable {
    /// The device is there, but the app is not open on it.
    case appNotOpen
    case refused(Int)
    case badReply
}

/// Talks to usbmuxd, the service built into macOS (and installed with Apple's
/// device support on Windows) that opens connections to a device over USB.
///
/// Each packet is a 16-byte little-endian header (total length, version,
/// kind, tag) followed by a property list.
enum Usbmux {
    static let defaultPath = "/var/run/usbmuxd"
    private static let headerSize = 16
    private static let maximumLength = 4 * 1024 * 1024

    static func packet(_ message: [String: Any]) throws -> Data {
        let body = try PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0)
        var data = Data()
        for value in [UInt32(headerSize + body.count), 1, 8, 1] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data + body
    }

    static func readPacket(_ fd: Int32) throws -> [String: Any] {
        let header = try Socket.readExactly(fd, headerSize)
        let length = header.prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard length > headerSize, length <= maximumLength else { throw CableServiceError.badReply }
        let body = try Socket.readExactly(fd, length - headerSize)
        guard let message = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else {
            throw CableServiceError.badReply
        }
        return message
    }

    static func request(_ type: String, _ values: [String: Any] = [:]) -> [String: Any] {
        values.merging(["MessageType": type,
                        "ProgName": "SecondScreen",
                        "ClientVersionString": "SecondScreen 1"]) { $1 }
    }

    static func checkResult(_ reply: [String: Any]) throws {
        guard reply["MessageType"] as? String == "Result", let number = reply["Number"] as? Int else {
            throw CableServiceError.badReply
        }
        switch number {
        case 0: return
        case 3: throw CableServiceError.appNotOpen
        default: throw CableServiceError.refused(number)
        }
    }

    /// Opens a connection to a port on the device and returns its socket.
    static func connect(deviceID: Int, port: UInt16, path: String) throws -> Int32 {
        let fd = try Socket.connectUnix(path: path)
        do {
            Socket.setReadTimeout(fd, seconds: 5)
            // The service expects the port in network byte order.
            let request = request("Connect", ["DeviceID": deviceID, "PortNumber": Int(port.bigEndian)])
            try Socket.writeAll(fd, packet(request))
            try checkResult(readPacket(fd))
            Socket.setReadTimeout(fd, seconds: 0)
            return fd
        } catch {
            systemClose(fd)
            throw error
        }
    }

    enum Event: Equatable {
        case attached(CableDevice)
        case detached(id: Int)
    }

    static func event(from message: [String: Any]) -> Event? {
        guard let id = message["DeviceID"] as? Int else { return nil }
        switch message["MessageType"] as? String {
        case "Attached":
            // The service also lists devices that are only on Wi-Fi. Skip those.
            guard let properties = message["Properties"] as? [String: Any],
                  properties["ConnectionType"] as? String == "USB" else { return nil }
            return .attached(CableDevice(id: id, serial: properties["SerialNumber"] as? String ?? ""))
        case "Detached":
            return .detached(id: id)
        default:
            return nil
        }
    }

    /// Reports devices coming and going until the service closes the connection.
    static func listen(path: String, onReady: () -> Void, onEvent: (Event) -> Void) throws {
        let fd = try Socket.connectUnix(path: path)
        defer { systemClose(fd) }
        try Socket.writeAll(fd, packet(request("Listen")))
        try checkResult(readPacket(fd))
        onReady()
        while true {
            if let event = event(from: try readPacket(fd)) { onEvent(event) }
        }
    }
}
