import AppKit
import ApplicationServices
import Combine
import os

/// Connects the menu, the cable and the running stream.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Problem: Equatable {
        case screenRecording
        case capture(String)
        case wrongVersion
    }

    @Published private(set) var hostState = CableHost.State.noDevice
    @Published private(set) var deviceName: String?
    @Published private(set) var problem: Problem?
    /// Extend was chosen but did not work, so the main display is mirrored.
    @Published private(set) var isExtendUnavailable = false
    @Published private(set) var isTouchAllowed = AXIsProcessTrusted()
    @Published private(set) var isCaptureAllowed = CGPreflightScreenCaptureAccess()
    /// Separate, because every change in this object redraws the menu.
    let live = LiveStatus()

    @Published var isOn = true {
        didSet { host.setOn(isOn) }
    }
    @Published var settings = StreamSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            if settings.display == .extend { isExtendUnavailable = false }
            settings.save()
            session?.apply(settings)
        }
    }

    private let log = Logger(subsystem: "local.secondscreen", category: "stream")
    private var host: CableHost!
    private var session: StreamSession?
    private let extended = ExtendedDisplay()
    private var observers: [AnyCancellable] = []

    init() {
        host = CableHost(
            onState: { [weak self] state in Task { @MainActor in self?.hostState = state } },
            onConnection: { [weak self] connection in Task { @MainActor in self?.begin(connection) } }
        )
        host.setOn(true)

        // macOS gives no notice when Accessibility is allowed, so look regularly.
        Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.everySecond() }
        }.store(in: &observers)

        // The picture has to be set up again when displays change or the Mac or its screens wake.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.session?.displaysChanged() } }
            .store(in: &observers)
        let wakes = NSWorkspace.shared.notificationCenter
        wakes.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: wakes.publisher(for: NSWorkspace.screensDidWakeNotification))
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.session?.restartCapture() } }
            .store(in: &observers)

        // Do not leave the mouse button held down when quitting.
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.session?.end() } }
            .store(in: &observers)
    }

    var isStreaming: Bool { session != nil && deviceName != nil && problem == nil }

    var statusText: String {
        if needsCaptureAccess { return "Screen Recording is not allowed" }
        switch problem {
        case let .capture(reason): return "Cannot show the screen: \(reason)"
        case .wrongVersion: return "Reinstall the device app to match this version"
        case .screenRecording, nil: break
        }
        switch hostState {
        case .off: return "Disconnected"
        case .serviceUnavailable: return "The Mac's USB device service is not responding"
        case .noDevice: return "Waiting for device"
        case .waitingForApp: return "Open SecondScreen on your device"
        case .connected:
            guard let deviceName else { return "Connecting…" }
            return "Connected to \(deviceName)"
        }
    }

    var needsCaptureAccess: Bool { problem == .screenRecording || !isCaptureAllowed }
    var needsTouchAccess: Bool { settings.touch && !isTouchAllowed }

    func requestCaptureAccess() {
        // This also adds the app to the list in System Settings.
        _ = CGRequestScreenCaptureAccess()
        SystemSettings.open(.screenRecording)
    }

    /// Called when the user comes back to the app, perhaps from System Settings.
    func checkCaptureAccess() {
        let allowed = CGPreflightScreenCaptureAccess()
        guard allowed != isCaptureAllowed else { return }
        isCaptureAllowed = allowed
        if allowed { session?.restartCapture() }
    }

    func requestTouchAccess() {
        // This also adds the app to the list in System Settings.
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        SystemSettings.open(.accessibility)
    }

    private func begin(_ connection: MessageConnection) {
        problem = nil
        let session = StreamSession(connection: connection, settings: settings, extended: extended) { [weak self] event in
            Task { @MainActor in self?.handle(event, from: connection) }
        }
        self.session = session
        session.start()
    }

    private func handle(_ event: StreamSession.Event, from connection: MessageConnection) {
        if event == .closed { host.connectionClosed(connection) }
        guard let session, session.connection === connection else { return }
        switch event {
        case let .deviceReady(name):
            deviceName = name
        case .captureRunning:
            problem = nil
        case let .failed(problem):
            self.problem = problem
        case .extendFailed:
            settings.display = .mirror
            isExtendUnavailable = true
        case .stoppedByUser:
            isOn = false
        case .closed:
            session.end()
            self.session = nil
            deviceName = nil
            problem = nil
        }
    }

    private func everySecond() {
        let allowed = AXIsProcessTrusted()
        if allowed != isTouchAllowed { isTouchAllowed = allowed }
        // Whatever changes in this object every second redraws the menu, which closes an open submenu.
        guard isStreaming, let session, let size = session.captureSize else {
            live.update(nil)
            return
        }
        let stats = session.takeStats()
        log.info("\(stats.text, privacy: .public) at \(size.width)x\(size.height), Accessibility \(allowed)")
        live.update(.init(width: size.width, height: size.height, pictures: stats.shown))
    }
}
