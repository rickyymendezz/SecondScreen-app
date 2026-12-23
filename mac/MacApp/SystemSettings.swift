import AppKit

enum SystemSettings {
    enum Page: String {
        case screenRecording = "Privacy_ScreenCapture"
        case accessibility = "Privacy_Accessibility"
    }

    static func open(_ page: Page) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page.rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }
}
