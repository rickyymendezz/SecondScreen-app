import AppKit
import SwiftUI

/// The one window of the app. Closing it leaves the app in the menu bar.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    static let size = NSSize(width: 420, height: 530)

    private lazy var window = makeWindow()

    func show() {
        AppModel.shared.checkCaptureAccess()
        if !window.isVisible { window.center() }
        // Without a Dock icon, macOS does not bring the app forward by itself.
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        updateWatching()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateWatching() }

    func windowWillClose(_ notification: Notification) { AppModel.shared.live.isWatched = false }

    private func updateWatching() {
        let isSeen = window.isVisible && window.occlusionState.contains(.visible)
        if AppModel.shared.live.isWatched != isSeen { AppModel.shared.live.isWatched = isSeen }
    }

    private func makeWindow() -> NSWindow {
        let window = ClosableWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "SecondScreen"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Palette.background)
        window.collectionBehavior = .moveToActiveSpace
        let content = NSHostingView(rootView: SettingsView(model: .shared, live: AppModel.shared.live))
        content.sizingOptions = []
        window.contentView = content
        window.setContentSize(Self.size)
        window.delegate = self
        return window
    }
}

/// An app without a Dock icon has no menu bar of its own that could offer Command-W.
private final class ClosableWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
