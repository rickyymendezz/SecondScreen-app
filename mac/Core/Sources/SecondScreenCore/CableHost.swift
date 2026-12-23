import Foundation

/// Finds a device on the cable, connects to the app on it, and reconnects
/// whenever the connection is lost. Runs on the computer.
public final class CableHost: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case serviceUnavailable
        case noDevice
        case waitingForApp
        case connected
        case off
    }

    private let port: UInt16
    private let path: String
    private let retryDelay: TimeInterval
    private let onState: (State) -> Void
    private let onConnection: (MessageConnection) -> Void

    /// Guards everything below. Connecting can wait for the device, so it has its own queue.
    private let queue = DispatchQueue(label: "secondscreen.host")
    private let connecting = DispatchQueue(label: "secondscreen.host.connect")
    private var devices: [CableDevice] = []
    private var isServiceAvailable = false
    private var isOn = false
    private var isAttempting = false
    private var connection: MessageConnection?
    private var connectedDeviceID: Int?
    private var state: State?

    /// - Parameters:
    ///   - onState: Runs on a private queue.
    ///   - onConnection: Runs on a private queue. The receiver must call `start`
    ///     on the connection and `connectionClosed` when it ends.
    public init(port: UInt16 = Message.port, path: String? = nil, retryDelay: TimeInterval = 1,
                onState: @escaping (State) -> Void, onConnection: @escaping (MessageConnection) -> Void) {
        self.port = port
        self.path = path ?? Usbmux.defaultPath
        self.retryDelay = retryDelay
        self.onState = onState
        self.onConnection = onConnection
        let thread = Thread { [weak self, retryDelay, path = self.path] in
            while self != nil {
                try? Usbmux.listen(path: path, onReady: { self?.serviceChanged(available: true) },
                                   onEvent: { self?.handle($0) })
                self?.serviceChanged(available: false)
                Thread.sleep(forTimeInterval: retryDelay)
            }
        }
        thread.name = "secondscreen.host.listen"
        thread.start()
    }

    public func setOn(_ on: Bool) {
        queue.async { [self] in
            isOn = on
            if !on { connection?.close() }
            update()
        }
    }

    public func connectionClosed(_ closed: MessageConnection) {
        queue.async { [self] in
            guard connection === closed else { return }
            connection = nil
            connectedDeviceID = nil
            update()
        }
    }

    private func serviceChanged(available: Bool) {
        queue.async { [self] in
            isServiceAvailable = available
            devices = []
            update()
        }
    }

    private func handle(_ event: Usbmux.Event) {
        queue.async { [self] in
            switch event {
            case let .attached(device):
                devices.removeAll { $0.id == device.id }
                devices.append(device)
            case let .detached(id):
                devices.removeAll { $0.id == id }
                if id == connectedDeviceID { connection?.close() }
            }
            update()
        }
    }

    private func update() {
        let new: State
        if !isOn { new = .off }
        else if connection != nil { new = .connected }
        else if !isServiceAvailable { new = .serviceUnavailable }
        else if devices.isEmpty { new = .noDevice }
        else { new = .waitingForApp }
        if new != state {
            state = new
            onState(new)
        }
        if new == .waitingForApp { attempt() }
    }

    /// Tries each device in the order it was plugged in, then waits and tries again.
    private func attempt() {
        guard !isAttempting else { return }
        isAttempting = true
        let candidates = devices
        connecting.async { [self] in
            // Not a lazy map: that can connect twice for one result, and leave a socket open.
            var opened: (id: Int, socket: Int32)?
            for device in candidates {
                guard let socket = try? Usbmux.connect(deviceID: device.id, port: port, path: path) else { continue }
                opened = (device.id, socket)
                break
            }
            let found = opened
            queue.asyncAfter(deadline: .now() + (found == nil ? retryDelay : 0)) { [self] in
                isAttempting = false
                if let found {
                    let new = MessageConnection(fd: found.socket)
                    if isOn, devices.contains(where: { $0.id == found.id }) {
                        connection = new
                        connectedDeviceID = found.id
                        onConnection(new)
                    } else {
                        new.start(onMessage: { _ in }, onClose: {})
                        new.close()
                    }
                }
                update()
            }
        }
    }
}
