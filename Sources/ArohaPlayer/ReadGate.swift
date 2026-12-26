import Foundation
import Libavformat

public extension PlayerModel {
    /// The film comes first: while the player is short of data over the network, whatever else reads the film is held.
    /// Cancel it when the reading is over. nil for a film on this Mac, where there is enough for both.
    func giveWay(_ hold: @escaping @Sendable (Bool) -> Void) -> Task<Void, Never>? {
        guard request?.url.isFileURL == false else { return nil }
        return Task { @MainActor in
            while !Task.isCancelled {
                let isNearEnd = position + buffered > duration - 2
                hold(isBuffering || (buffered < 5 && !isNearEnd))
                try? await Task.sleep(for: .milliseconds(300))
            }
            hold(false)
        }
    }
}

/// Holds and stops a second reader of the film. FFmpeg asks it before each piece of data and while it waits for the network.
final class ReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var running: UUID?
    private var cancelled: Set<UUID> = []
    private var allowance = 30.0
    private var deadline = DispatchTime.distantFuture
    private var held = false
    private var bytes: Int64 = 0
    /// When set, a call may take as long as it likes while data comes in: the next line of a subtitle can be a gigabyte
    /// away. Only used on the thread that reads. Set it once the film is open and clear it before closing: when opening
    /// fails, FFmpeg frees the film by itself and may still ask the gate while it does.
    var film: UnsafeMutablePointer<AVFormatContext>?

    var isHeld: Bool {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    func begin(_ ticket: UUID) { lock.withLock { running = ticket } }
    func end(_ ticket: UUID) { lock.withLock { running = nil; cancelled.remove(ticket) } }
    /// Also one that is still waiting for its turn.
    func cancel(_ ticket: UUID) { lock.withLock { _ = cancelled.insert(ticket) } }
    func isCancelled(_ ticket: UUID) -> Bool { lock.withLock { cancelled.contains(ticket) } }

    /// The next call into FFmpeg may take this long.
    func allow(_ seconds: Double) { lock.withLock { allowance = seconds; deadline = .now() + seconds } }

    var isCancelled: Bool { lock.withLock { running.map(cancelled.contains) ?? false } }
    var mustStop: Bool { lock.withLock { running.map(cancelled.contains) ?? false || DispatchTime.now() > deadline } }
    private var mustWait: Bool { lock.withLock { held && running.map { !cancelled.contains($0) } ?? false } }

    /// Returns when the player has enough for itself. The time until then doesn't count.
    func waitWhileHeld() {
        guard mustWait else { return }
        while mustWait { Thread.sleep(forTimeInterval: 0.1) }
        lock.withLock { deadline = .now() + allowance }
    }

    /// For `interrupt_callback`. The gate has to outlive the film.
    var interruption: AVIOInterruptCB {
        AVIOInterruptCB(callback: { gate in
            gate.map { Unmanaged<ReadGate>.fromOpaque($0).takeUnretainedValue().interrupts() } == true ? 1 : 0
        }, opaque: Unmanaged.passUnretained(self).toOpaque())
    }

    func interrupts() -> Bool {
        waitWhileHeld()
        if let now = film?.pointee.pb?.pointee.bytes_read {
            lock.withLock { if now != bytes { bytes = now; deadline = .now() + allowance } }
        }
        return mustStop
    }
}
