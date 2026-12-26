import Foundation
import Observation

/// What is typed to add or change a library.
public enum LibraryEntryForm: Hashable, Sendable {
    case folder(URL)
    /// `address`: "nas.local", "smb://nas.local/media" or "\\nas\media". `share` may be empty when the address has it.
    case smb(address: String, share: String, user: String, password: String)
    case webDAV(address: String, user: String, password: String)
}

/// How a library is doing.
public struct LibraryState: Equatable, Sendable {
    public enum Work: Equatable, Sendable {
        case idle
        /// Files found so far.
        case scanning(files: Int)
        /// Looking up works on Bangumi.
        case matching(done: Int, total: Int)
    }
    public var work = Work.idle
    /// The last scan that got through. nil: never.
    public var scanned: Date?
    /// Why the last scan failed, a sentence to show. The library can still be looked at.
    public var problem: String?
    public var isOffline = false
    public var shows = 0
    public var films = 0
    public var unmatched = 0
    public init() {}
}

/// Files that belong together: one season, or one film.
public struct LibraryGroup: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case matched(subject: Int, title: String)
        /// The user said so.
        case assigned(subject: Int, title: String)
        /// The user said that it is no anime.
        case kept
        case unmatched(Reason)
    }
    public enum Reason: String, Codable, Hashable, Sendable {
        /// Not looked up yet, or Bangumi couldn't be reached.
        case waiting
        /// Bangumi has nothing of that name and season.
        case nothing
        /// Two or more works fit equally well.
        case several
        /// The name is there, but the year or the number of episodes doesn't fit.
        case mismatch
        /// File and folder say different things.
        case contradiction
        /// There is a season or part in the name that can't be read.
        case unreadable
        /// Only files with several episodes each.
        case range
    }
    public let id: String
    public var title: String
    /// nil for a film.
    public var season: Int?
    public var year: Int?
    /// As they were read, in order.
    public var episodes: [Int]
    public var files: Int
    /// Below the source.
    public var folder: String
    public var status: Status
    /// The likeliest works, for one click.
    public var candidates: [LibrarySubject]
}

public struct LibraryGroupPage: Sendable {
    public var groups: [LibraryGroup]
    public var total: Int
}

/// The libraries on this Mac and in its network: adding them, scanning in the background, and what couldn't be matched.
/// They are accounts of `ServerManager` like any server, and are looked at through `MediaServerClient`.
@MainActor @Observable
public final class LibraryCenter {
    public static let shared = LibraryCenter()
    /// Posted on the main actor after a scan or a match changed what a library shows.
    public static let changed = Notification.Name("aroha.libraryChanged")

    public private(set) var states: [String: LibraryState] = [:]

    public init() {}

    public func state(_ id: String) -> LibraryState { states[id] ?? LibraryState() }

    // MARK: Sources

    /// Opens the source once, then adds it and starts scanning. Throws a sentence to show.
    @discardableResult
    public func add(_ form: LibraryEntryForm, name: String? = nil) async throws -> ServerAccount { throw LibraryFailure.offline }

    /// The same check. The library keeps everything the user decided about it. An empty password keeps the saved one.
    public func update(_ id: String, _ form: LibraryEntryForm, name: String? = nil) async throws { throw LibraryFailure.offline }

    /// What to fill into the form. Never with the password.
    public func form(_ id: String) -> LibraryEntryForm? { nil }

    /// Files stay where they are; only what Aroha knows about them goes.
    public func remove(_ id: String) {}

    /// Starts a scan, unless one is running.
    public func scan(_ id: String) {}
    public func stop(_ id: String) {}

    // MARK: Matching by hand

    /// `isOpen`: only what is unmatched, else everything. `words`: part of a title or folder.
    public func groups(_ id: String, isOpen: Bool = true, words: String = "", start: Int = 0, limit: Int = 100) async -> LibraryGroupPage {
        LibraryGroupPage(groups: [], total: 0)
    }

    /// The paths of a group.
    public func files(_ group: String, in id: String) async -> [String] { [] }

    public func search(_ words: String) async throws -> [LibrarySubject] { [] }

    /// `start`: which of the files' numbers is the subject's first episode. nil: found out from Bangumi's own count.
    public func assign(_ group: String, in id: String, to subject: LibrarySubject, start: Int? = nil) async throws {}
    /// 「不是动画」: keeps the name of the files.
    public func keep(_ group: String, in id: String) async {}
    /// Takes back `assign` or `keep`. What was found by itself counts again.
    public func undo(_ group: String, in id: String) async {}
}
