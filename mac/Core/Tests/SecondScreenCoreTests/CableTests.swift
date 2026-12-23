import XCTest
@testable import SecondScreenCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Stands in for the system's USB service: a Unix socket that lists one or
/// more devices and joins "Connect" requests to a real local listener.
private final class FakeCableService: @unchecked Sendable {
    let path = "/tmp/ss-\(UUID().uuidString.prefix(8)).sock"
    private let fd: Int32
    private let lock = NSLock()
    private var listeners: [Int32] = []
    private var joinedSockets: [Int32] = []
    private var attached: Set<Int> = []
    private var joined = 0
    private(set) var requestedDevices: [Int] = []

    init() throws {
        fd = try Socket.make(AF_UNIX)
        try Socket.withUnixAddress(path) { XCTAssertEqual(bind(fd, $0, $1), 0) }
        XCTAssertEqual(listen(fd, 8), 0)
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread { try? self.serve(client) }
            }
        }
    }

    func send(_ message: [String: Any]) throws {
        let data = try Usbmux.packet(message)
        try locked { listeners }.forEach { try Socket.writeAll($0, data) }
    }

    func attach(_ id: Int, type: String = "USB") throws {
        locked { _ = attached.insert(id) }
        try send(["MessageType": "Attached", "DeviceID": id,
                  "Properties": ["ConnectionType": type, "SerialNumber": "fake-\(id)"]])
    }

    func detach(_ id: Int, pullingCable: Bool = true) throws {
        locked { _ = attached.remove(id) }
        try send(["MessageType": "Detached", "DeviceID": id])
        if pullingCable { pullCable() }
    }

    func pullCable() {
        locked { () -> [Int32] in defer { joinedSockets = [] }; return joinedSockets }.forEach { shutdown($0, Int32(SHUT_RDWR)) }
    }

    var listenerCount: Int { locked { listeners.count } }
    var joinedCount: Int { locked { joined } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func serve(_ client: Int32) throws {
        let request = try Usbmux.readPacket(client)
        func reply(_ number: Int) throws {
            try Socket.writeAll(client, Usbmux.packet(["MessageType": "Result", "Number": number]))
        }
        if request["MessageType"] as? String == "Listen" {
            try reply(0)
            locked { listeners.append(client) }
            return
        }
        let id = request["DeviceID"] as! Int
        locked { requestedDevices.append(id) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(request["PortNumber"] as! Int)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let device = try Socket.make(AF_INET)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(device, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard status == 0 else { try reply(3); systemClose(client); systemClose(device); return }
        // Like the real service, refuse a device that has just been unplugged.
        let isAttached = locked { () -> Bool in
            if attached.contains(id) { joinedSockets += [client, device]; joined += 1 }
            return attached.contains(id)
        }
        guard isAttached else { try reply(2); systemClose(client); systemClose(device); return }
        try reply(0)
        func pump(_ from: Int32, _ to: Int32) {
            Thread.detachNewThread {
                while let bytes = try? Socket.readSome(from, max: 65_536) { try? Socket.writeAll(to, bytes) }
                shutdown(to, Int32(SHUT_RDWR))
            }
        }
        pump(client, device)
        pump(device, client)
    }
}

final class CableTests: XCTestCase {
    private func wait(_ what: String, timeout: TimeInterval = 5, until done: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > end { return XCTFail("timed out waiting for \(what)") }
            usleep(5_000)
        }
    }

    private final class Log<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []
        func add(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
        var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
    }

    func testUsbmuxEvents() {
        XCTAssertEqual(Usbmux.event(from: ["MessageType": "Attached", "DeviceID": 4,
                                           "Properties": ["ConnectionType": "USB", "SerialNumber": "a"]]),
                       .attached(CableDevice(id: 4, serial: "a")))
        XCTAssertNil(Usbmux.event(from: ["MessageType": "Attached", "DeviceID": 4,
                                         "Properties": ["ConnectionType": "Network"]]))
        XCTAssertEqual(Usbmux.event(from: ["MessageType": "Detached", "DeviceID": 4]), .detached(id: 4))
        XCTAssertNil(Usbmux.event(from: ["MessageType": "Paired", "DeviceID": 4]))
    }

    func testUnknownMessagesDoNotEndTheConnection() throws {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Socket.stream, 0, &ends), 0)
        let received = Log<Message>(), closed = Log<Bool>()
        let connection = MessageConnection(fd: ends[0])
        connection.start(onMessage: { received.add($0) }, onClose: { closed.add(true) })
        try Socket.writeAll(ends[1], Data([0x53, 99, 0, 0, 0, 2, 1, 2, 0x53, 8, 0, 0, 0, 1, 2]))
        try Socket.writeAll(ends[1], Message.showScreen.encoded())
        wait("the known message") { !received.all.isEmpty }
        XCTAssertEqual(received.all, [.showScreen])
        connection.send(.needKeyframe)
        XCTAssertEqual(try Socket.readExactly(ends[1], 6), Message.needKeyframe.encoded())
        XCTAssertTrue(closed.all.isEmpty)
        systemClose(ends[1])
        wait("close") { closed.all.count == 1 }
    }

    /// The whole cable path: wait for the app, connect, exchange messages,
    /// lose the cable, reconnect ten times, ignore a second device, turn off.
    func testConnectExchangeAndReconnect() throws {
        let service = try FakeCableService()
        let states = Log<CableHost.State>()
        let hostReceived = Log<Message>()
        let deviceReceived = Log<Message>()
        let hostConnections = Log<MessageConnection>()

        // Reserve a free port, then leave it closed: "app not open".
        let reserved = try CableListener(port: 0)
        let port = reserved.port
        let reservedEnded = expectation(description: "stopped")
        reserved.start(onConnection: { _ in }, onEnd: { reservedEnded.fulfill() })
        reserved.stop()
        wait(for: [reservedEnded], timeout: 5)

        nonisolated(unsafe) var host: CableHost!
        host = CableHost(port: port, path: service.path, retryDelay: 0.05, onState: { states.add($0) }) { connection in
            hostConnections.add(connection)
            connection.start(onMessage: { hostReceived.add($0) }, onClose: { host.connectionClosed(connection) })
        }
        host.setOn(true)
        wait("no device") { states.all.last == .noDevice }
        wait("listener") { service.listenerCount == 1 }
        try service.attach(9, type: "Network")
        usleep(50_000)
        XCTAssertEqual(states.all.last, .noDevice, "Wi-Fi devices are ignored")
        try service.attach(1)
        wait("waiting for app") { states.all.last == .waitingForApp }

        let listener = try CableListener(port: port)
        let hello = Message.hello(version: 1, name: "Fake", pixelWidth: 10, pixelHeight: 20)
        listener.start(onConnection: { connection in
            connection.start(onMessage: { deviceReceived.add($0) }, onClose: {})
            connection.send(hello)
        }, onEnd: {})
        wait("hello") { hostReceived.all.count == 1 }
        XCTAssertEqual(hostReceived.all, [hello])
        XCTAssertEqual(states.all.last, .connected)

        let frame = Message.videoFrame(sequence: 1, isKeyframe: true, data: Data(repeating: 3, count: 3_000_000))
        hostConnections.all[0].send(frame)
        wait("frame") { deviceReceived.all.count == 1 }
        XCTAssertEqual(deviceReceived.all, [frame])

        try service.attach(2)
        usleep(100_000)
        XCTAssertFalse(service.requestedDevices.contains(2), "a second device is ignored while one is connected")
        try service.detach(2, pullingCable: false)

        // The connection must also end if only the "unplugged" notice arrives.
        try service.detach(1, pullingCable: false)
        wait("disconnect by notice") { states.all.last == .noDevice }
        try service.attach(1)
        wait("reconnect after notice") { states.all.last == .connected && hostReceived.all.count == 2 }

        for round in 2...11 {
            try service.detach(1)
            wait("disconnect \(round)") { states.all.last == .noDevice }
            try service.attach(1)
            wait("reconnect \(round)") { states.all.last == .connected && hostReceived.all.count == round + 1 }
        }

        host.setOn(false)
        wait("off") { states.all.last == .off }
        usleep(200_000)
        XCTAssertEqual(hostReceived.all.count, 12, "stays off")
        host.setOn(true)
        wait("on again") { hostReceived.all.count == 13 }
        XCTAssertEqual(service.joinedCount, hostConnections.all.count, "every connection that was opened is used")
        listener.stop()
    }
}
