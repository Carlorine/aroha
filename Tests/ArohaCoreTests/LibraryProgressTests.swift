import Foundation
import Testing
@testable import ArohaCore

private let now = Date(timeIntervalSince1970: 1_790_000_000)
private let library = LibraryIndex.accountPrefix + "1"

/// An episode on an Emby server or in a library.
private func episode(_ number: Int, on server: String) -> MediaItem {
    var item = MediaItem(ref: ItemRef(serverId: server, itemId: "\(server)-1-\(number)"), kind: .episode, title: "第 \(number) 集")
    (item.seriesId, item.seriesTitle, item.parentIndex, item.index, item.runtime) = ("show", "葬送的芙莉莲", 1, number, 1440)
    return item
}
private func link(_ store: WorkStore, _ servers: String...) {
    for server in servers { store.link(WorkPlace(server: server, series: "show", season: 1), subject: 1, origin: .server, seriesTitle: "葬送的芙莉莲") }
}
private func isWatched(_ store: WorkStore, _ item: MediaItem) -> Bool { store.state(of: item, server: UserState()).played }

/// One user with a server and a library that hold the same episodes.
@Suite struct LibraryProgressTests {
    @Test func finishedOnTheServer() {
        let store = WorkStore(fileURL: nil), theirs = episode(1, on: "emby"), ours = episode(1, on: library)
        link(store, "emby", library)
        store.recordProgress(theirs, position: 600, duration: 1440, at: now)
        #expect(store.state(of: ours, server: UserState()).position == 600)
        store.recordFinished(theirs, at: now + 60)
        #expect(isWatched(store, theirs) && isWatched(store, ours))
        #expect(store.pending().map(\.ref) == [theirs.ref] && store.pending().first?.watched == true)
        #expect(!isWatched(store, episode(2, on: library)))
    }

    /// As with a download: the server's copy counts as watched here, and the server isn't told.
    @Test func finishedInTheLibrary() {
        let store = WorkStore(fileURL: nil), theirs = episode(1, on: "emby"), ours = episode(1, on: library)
        link(store, "emby", library)
        store.recordFinished(ours, at: now)
        #expect(isWatched(store, theirs) && isWatched(store, ours))
        #expect(store.watchedEpisodes(subject: 1) == [1])
        #expect(store.pending().isEmpty)
        // Nor for a whole season.
        var season = MediaItem(ref: ItemRef(serverId: library, itemId: "show-1"), kind: .season, title: "第 1 季")
        (season.seriesId, season.index) = ("show", 1)
        store.setWatched([ours, episode(2, on: library)], container: season, true, at: now + 60)
        #expect(isWatched(store, episode(2, on: "emby")) && store.pending().isEmpty)
    }

    @Test func aSeasonThatIsNotLinkedStaysApart() {
        let store = WorkStore(fileURL: nil), theirs = episode(1, on: "emby"), ours = episode(1, on: library)
        link(store, "emby")
        store.recordStarted(ours, at: now)
        store.recordFinished(theirs, at: now)
        #expect(isWatched(store, theirs) && !isWatched(store, ours))
        store.recordFinished(episode(2, on: library), at: now)
        #expect(!isWatched(store, episode(2, on: "emby")) && store.watchedEpisodes(subject: 1) == [1])
        store.setWatched([theirs], false, at: now + 60)
        #expect(isWatched(store, episode(2, on: library)))
        #expect(store.pending().map(\.ref) == [theirs.ref])
    }

    @Test(arguments: [true, false]) func takenBackByHand(inTheLibrary: Bool) {
        let store = WorkStore(fileURL: nil), theirs = episode(1, on: "emby"), ours = episode(1, on: library)
        link(store, "emby", library)
        store.recordFinished(inTheLibrary ? theirs : ours, at: now)
        store.setWatched([inTheLibrary ? ours : theirs], false, at: now + 60)
        #expect(!isWatched(store, theirs) && !isWatched(store, ours) && store.watchedEpisodes(subject: 1).isEmpty)
        // Only the copy that was marked is told, if it has a server: the first mark still waits, or the second does.
        #expect(store.pending().map(\.ref) == [theirs.ref] && store.pending().first?.watched == inTheLibrary)
    }

    /// The same everywhere, with a download in place of the library.
    @Test func aDownloadFollowsTheSameRule() {
        let store = WorkStore(fileURL: nil), theirs = episode(1, on: "emby"), ours = episode(1, on: LocalShows.serverId)
        link(store, "emby", LocalShows.serverId)
        store.recordFinished(ours, at: now)
        #expect(isWatched(store, theirs) && store.pending().isEmpty)
        store.recordFinished(theirs, at: now + 30)
        store.setWatched([ours], false, at: now + 60)
        #expect(!isWatched(store, theirs))
        #expect(store.pending().allSatisfy { $0.ref == theirs.ref })
    }
}
