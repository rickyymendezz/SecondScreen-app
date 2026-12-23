import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct SocketError: Error, Equatable {
    public let operation: String
    public let code: Int32
}

enum Socket {
    #if canImport(Darwin)
    static let stream = SOCK_STREAM
    static let sendFlags: Int32 = 0
    #else
    static let stream = Int32(SOCK_STREAM.rawValue)
    static let sendFlags = Int32(MSG_NOSIGNAL)
    #endif

    static func make(_ family: Int32) throws -> Int32 {
        let fd = socket(family, stream, 0)
        guard fd >= 0 else { throw SocketError(operation: "socket", code: errno) }
        #if canImport(Darwin)
        // A lost cable must be an error, not a signal that ends the app.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func connectUnix(path: String) throws -> Int32 {
        let fd = try make(AF_UNIX)
        do {
            try withUnixAddress(path) { address, length in
                guard connect(fd, address, length) == 0 else { throw SocketError(operation: "connect", code: errno) }
            }
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// Small messages must not wait to be joined with later ones.
    static func sendAtOnce(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func withUnixAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SocketError(operation: "path", code: ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = send(fd, bytes.baseAddress! + offset, bytes.count - offset, sendFlags)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw SocketError(operation: "send", code: errno) }
                offset += count
            }
        }
    }

    /// Returns nil when the other side has closed the connection.
    static func readSome(_ fd: Int32, max: Int) throws -> Data? {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let count = recv(fd, &buffer, max, 0)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw SocketError(operation: "recv", code: errno) }
            return count == 0 ? nil : Data(buffer[0..<count])
        }
    }

    static func readExactly(_ fd: Int32, _ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try readSome(fd, max: count - data.count) else {
                throw SocketError(operation: "closed", code: 0)
            }
            data.append(part)
        }
        return data
    }

    static func setReadTimeout(_ fd: Int32, seconds: Int) {
        var time = timeval()
        time.tv_sec = .init(seconds)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }
}

/// Sends and receives messages over an open socket.
public final class MessageConnection: @unchecked Sendable {
    private let fd: Int32
    private let writes = DispatchQueue(label: "secondscreen.connection.write", qos: .userInteractive)
    private let lock = NSLock()
    private var isClosed = false

    public init(fd: Int32) { self.fd = fd }

    /// Starts reading. Both handlers run on the connection's own thread, and
    /// `onClose` runs exactly once.
    public func start(onMessage: @escaping (Message) -> Void, onClose: @escaping () -> Void) {
        let thread = Thread { [self] in
            var parser = MessageParser()
            do {
                while let bytes = try Socket.readSome(fd, max: 256 * 1024) {
                    try parser.append(bytes).forEach(onMessage)
                }
            } catch {
                // A broken stream and a pulled cable end the same way.
            }
            close()
            // Closing on the write queue means no write can touch a reused descriptor.
            writes.async { [fd] in systemClose(fd) }
            onClose()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "secondscreen.connection.read"
        thread.start()
    }

    public func send(_ message: Message) {
        writes.async { [self] in
            guard !closed else { return }
            do { try Socket.writeAll(fd, message.encoded()) } catch { close() }
        }
    }

    /// Ends the connection. The reading thread then finishes and cleans up.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        _ = shutdown(fd, Int32(SHUT_RDWR))
    }

    private var closed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }
}

func systemClose(_ fd: Int32) { _ = close(fd) }

/// Accepts connections that come from the device itself, which is how the
/// cable service delivers them. Nothing on Wi-Fi can reach this address.
public final class CableListener: @unchecked Sendable {
    private let fd: Int32
    /// Writing to this pipe wakes the listening thread so that it can stop.
    private let wake: (read: Int32, write: Int32)
    private let lock = NSLock()
    private var isStopped = false
    public let port: UInt16

    public init(port: UInt16) throws {
        let fd = try Socket.make(AF_INET)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
                guard bind(fd, pointer, length) == 0, listen(fd, 32) == 0 else { return -1 }
                return getsockname(fd, pointer, &length)
            }
        }
        guard status == 0 else {
            let code = errno
            systemClose(fd)
            throw SocketError(operation: "listen", code: code)
        }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else {
            let code = errno
            systemClose(fd)
            throw SocketError(operation: "pipe", code: code)
        }
        self.fd = fd
        wake = (ends[0], ends[1])
        self.port = UInt16(bigEndian: address.sin_port)
    }

    /// `onEnd` runs once, when listening stops for any reason.
    public func start(onConnection: @escaping (MessageConnection) -> Void, onEnd: @escaping () -> Void) {
        let thread = Thread { [self] in
            while true {
                var watched = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                               pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0)]
                if poll(&watched, 2, -1) < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if watched[1].revents != 0 || watched[0].revents & Int16(POLLIN) == 0 { break }
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    break
                }
                #if canImport(Darwin)
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                Socket.sendAtOnce(client)
                onConnection(MessageConnection(fd: client))
            }
            lock.lock()
            isStopped = true
            [fd, wake.read, wake.write].forEach(systemClose)
            lock.unlock()
            onEnd()
        }
        thread.name = "secondscreen.listener"
        thread.start()
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return }
        isStopped = true
        var byte: UInt8 = 0
        _ = write(wake.write, &byte, 1)
    }
}
