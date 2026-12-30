import SwiftUI
import AppKit
import Observation
import ArohaCore
import ArohaDesign
import ArohaPlayer
import ArohaPluginSDK

/// The film's own window: the pages stay free while it plays. One window for every film, there as long as one plays.
/// Closing it stops the film. Music has no window, it plays in the bar at the foot of the pages.
@MainActor
public final class PlayerWindow: NSObject, NSWindowDelegate {
    static let shared = PlayerWindow()
    /// Once per app.
    public static func start() { shared.follow() }

    /// The narrowest that the control bar fits into.
    private static let minimum = NSSize(width: 960, height: 600)
    private static let autosaveName = "ArohaPlayer"

    private(set) var window: NSWindow?
    /// A film is on. Its window can outlast it for a moment.
    private(set) var isShown = false
    /// On its way into or out of full screen.
    private(set) var isTransitioning = false
    private var closing: Task<Void, Never>?
    /// Where the window was before a command moved it.
    private var ownFrame: NSRect?

    private func follow() {
        let shows = withObservationTracking { PlayerScreen.shouldPresentFullScreen } onChange: {
            Task { @MainActor in PlayerWindow.shared.follow() }
        }
        if shows { show() } else { hide() }
    }

    private func show() {
        guard !isShown else { return }
        isShown = true
        closing?.cancel()
        closing = nil
        let window = window ?? make()
        self.window = window
        PlayerModel.shared.window = window
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        // A command opens a film without bringing the app to the front.
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
        WindowActions.update()
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        WindowActions.update()
        leave()
    }

    /// Out of full screen first. Goes on when that is done.
    private func leave() {
        guard !isShown, !isTransitioning, let window else { return }
        if window.styleMask.contains(.fullScreen) { return window.toggleFullScreen(nil) }
        let wasKey = window.isKeyWindow
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        if wasKey, let pages = ShellEventMonitor.mainWindow, pages.isVisible { pages.makeKeyAndOrderFront(nil) }
        closing = Task { [weak self] in
            // The picture's layers must not leave the screen before mpv has let go of them, see `VideoSurface`.
            await ParkedPictures.gone()
            guard !Task.isCancelled, let self else { return }
            closing = nil
            returnToOwnPlace(window)
            window.close()
        }
    }

    // MARK: Place

    /// For this film only. Nothing of it is saved, so that the window opens at its own place again even after a crash.
    func move(to frame: NSRect) {
        guard let window else { return }
        if ownFrame == nil {
            ownFrame = window.frame
            window.setFrameAutosaveName("")
        }
        window.setFrame(frame, display: true)
    }

    private func returnToOwnPlace(_ window: NSWindow) {
        guard let own = ownFrame else { return }
        ownFrame = nil
        // Taking the name again can bring back what is saved under it.
        window.setFrameAutosaveName(Self.autosaveName)
        // Not onto a screen that was unplugged meanwhile.
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: own.midX, y: own.midY)) }) else { return }
        window.setFrame(window.constrainFrameRect(own, to: screen), display: false)
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(PlayerModel.windowIdentifier)
        window.title = "播放"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        let content = NSHostingView(rootView: PlayerWindowContent())
        content.sizingOptions = []
        window.contentView = content
        window.contentMinSize = Self.minimum
        window.delegate = self
        if !window.setFrameUsingName(Self.autosaveName) {
            let visible = (ShellEventMonitor.mainWindow?.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
            let size = NSSize(width: min(window.frame.width, visible.width), height: min(window.frame.height, visible.height))
            window.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height),
                            display: false)
        }
        window.setFrameAutosaveName(Self.autosaveName)
        return window
    }

    // MARK: NSWindowDelegate

    /// The window goes when the film has ended.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        PlayerScreen.stopPlayback()
        return false
    }

    public func windowWillEnterFullScreen(_ notification: Notification) { isTransitioning = true }
    public func windowWillExitFullScreen(_ notification: Notification) { isTransitioning = true }
    public func windowDidEnterFullScreen(_ notification: Notification) { settled() }
    public func windowDidExitFullScreen(_ notification: Notification) { settled() }
    public func windowDidFailToEnterFullScreen(_ window: NSWindow) { settled() }
    public func windowDidFailToExitFullScreen(_ window: NSWindow) { isTransitioning = false }

    private func settled() {
        isTransitioning = false
        leave()
    }
}

private struct PlayerWindowContent: View {
    var body: some View {
        ZStack {
            Theme.Panel.backdrop.ignoresSafeArea()
            if PlayerScreen.shouldPresentFullScreen {
                PlayerScreen()
                ForEach(PluginHost.shared.windowOverlays) { $0.content() }
            }
            ToastHost()
        }
        .tint(Theme.accent)
        .background { if PlayerScreen.shouldPresentFullScreen { SystemTranslationHost() } }
    }
}
