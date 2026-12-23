import SwiftUI

@main
struct SecondScreenMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.isStreaming ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle")
                .accessibilityLabel("SecondScreen")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stay out of the way when macOS starts the app at login.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !isLogin { SettingsWindow.shared.show() }
    }

    /// The app was opened again while it was running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        SettingsWindow.shared.show()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) { AppModel.shared.checkCaptureAccess() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct MenuContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Text(model.statusText)

        if model.needsCaptureAccess {
            Divider()
            Text("Allow Screen Recording, then reopen SecondScreen")
            Button("Open Screen Recording Settings…") { model.requestCaptureAccess() }
        }
        if model.needsTouchAccess {
            Divider()
            Text("Touch is off until you allow Accessibility")
            Button("Open Accessibility Settings…") { model.requestTouchAccess() }
        }

        if model.isExtendUnavailable {
            Divider()
            Text("Extend is not available on this Mac, so the screen is mirrored")
        }

        Divider()
        Picker("Display", selection: $model.settings.display) {
            Text("Mirror").tag(DisplayMode.mirror)
            Text("Extend").tag(DisplayMode.extend)
        }
        Picker("Frame Rate", selection: $model.settings.frameRate) {
            Text("60").tag(60)
            Text("30").tag(30)
        }
        Picker("Picture", selection: $model.settings.quality) {
            Text("Sharpest").tag(StreamSettings.Quality.sharp)
            Text("Smoothest").tag(StreamSettings.Quality.fast)
        }
        Picker("Touch", selection: $model.settings.touchChoice) {
            Text("Live").tag(StreamSettings.Touch.live)
            Text("Scroll").tag(StreamSettings.Touch.scroll)
            Text("Off").tag(StreamSettings.Touch.off)
        }

        Divider()
        Button("Settings…") { SettingsWindow.shared.show() }
            .keyboardShortcut(",")
        Button(model.isOn ? "Disconnect" : "Connect") { model.isOn.toggle() }
        Button("Quit SecondScreen") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
