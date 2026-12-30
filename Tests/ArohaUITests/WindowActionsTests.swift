import AppKit
import Testing
import ArohaPlayer
@testable import ArohaUI

@MainActor @Suite struct WindowActionsTests {
    /// A second screen to the left of the main one, with a menu bar.
    private let visible = NSRect(x: -1920, y: 40, width: 1920, height: 1000)
    private let current = NSRect(x: -1500, y: 200, width: 1000, height: 700)
    private let minimum = NSSize(width: 960, height: 600)

    private func frame(_ wish: WindowActions.Wish, aspect: Double = 16.0 / 9) -> NSRect {
        WindowActions.frame(wish, current: current, visible: visible, minimum: minimum, aspect: aspect)
    }

    @Test func oneSideFollowsThePicture() {
        #expect(frame(.init(width: 1600)).size == NSSize(width: 1600, height: 900))
        // Too small for the window: larger, but still in the shape of the picture.
        #expect(frame(.init(width: 400)).size == NSSize(width: 1067, height: 600))
        #expect(frame(.init(width: 5000)).size == NSSize(width: 1778, height: 1000))
        #expect(frame(.init(width: 1200, height: 800)).size == NSSize(width: 1200, height: 800))
    }

    @Test func itStaysOnItsScreen() {
        let wishes: [WindowActions.Wish] = [
            .init(x: -500, y: -500), .init(x: 9000, y: 9000), .init(width: 9000, height: 9000), .init(width: 1, height: 1),
            .init(place: .topLeft), .init(width: 1900, height: 990, place: .bottomRight),
        ]
        for wish in wishes { #expect(visible.contains(frame(wish)), "\(wish)") }
    }

    @Test func distancesCountFromTheTopLeft() {
        let moved = frame(.init(x: 100, y: 50))
        #expect(moved.minX == visible.minX + 100 && moved.maxY == visible.maxY - 50 && moved.size == current.size)
        let corner = frame(.init(width: 1200, height: 700, place: .topRight))
        #expect(corner.maxX == visible.maxX && corner.maxY == visible.maxY)
    }

    /// Commands wait for this action to know that the app has a window.
    @Test func thereAsLongAsAnyWindowIs() {
        let windows = (0..<2).map { _ in NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true) }
        let views = windows.map { window in
            let view = WindowConfigurator.WindowObserver()
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(view)
            return view
        }
        views[1].removeFromSuperview()
        #expect(PlayerActions.shared.has("window"))
        views[0].removeFromSuperview()
        #expect(!PlayerActions.shared.has("window"))
    }
}
