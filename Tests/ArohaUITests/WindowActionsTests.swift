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

    /// A window that is never shown.
    private func window() throws -> (NSWindow, WindowConfigurator.WindowObserver) {
        let screen = try #require(NSScreen.main).visibleFrame
        let place = NSRect(x: screen.minX + 40, y: screen.minY + 30, width: 700, height: 500)
        let window = NSWindow(contentRect: place, styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = WindowConfigurator.WindowObserver()
        window.contentView?.addSubview(view)
        return (window, view)
    }

    private func until(_ isTrue: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if isTrue() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return isTrue()
    }

    @Test func closingASecondWindowLeavesTheFirstInCharge() throws {
        let (first, one) = try window(), (second, two) = try window()
        #expect(WindowActions.observer === two)
        two.removeFromSuperview()
        #expect(WindowActions.observer === one && PlayerActions.shared.has("window"))
        one.removeFromSuperview()
        #expect(!PlayerActions.shared.has("window"))
        withExtendedLifetime((first, second)) {}
    }

    @Test func theWindowComesBackAndOnlyItsOwnPlaceIsSaved() async throws {
        let (window, view) = try window()
        defer { view.removeFromSuperview() }
        let own = window.frame
        view.playingVideo = true
        view.scheduleUpdate()
        #expect(await until { view.hasSnapshot })
        window.saveFrame(usingName: "ArohaMain")
        let saved = UserDefaults.standard.string(forKey: "NSWindow Frame ArohaMain")
        view.move(to: NSRect(x: own.minX + 100, y: own.minY + 60, width: own.width + 80, height: own.height + 40))
        view.move(to: NSRect(x: own.minX + 120, y: own.minY + 60, width: own.width + 90, height: own.height + 40))
        #expect(window.frame != own)
        // What a crash would leave behind.
        #expect(UserDefaults.standard.string(forKey: "NSWindow Frame ArohaMain") == saved)
        view.playingVideo = false
        view.scheduleUpdate()
        #expect(await until { !view.hasSnapshot })
        #expect(window.frame == own && window.frameAutosaveName == "ArohaMain")
    }
}
