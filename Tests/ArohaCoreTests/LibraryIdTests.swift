import Foundation
import Testing
@testable import ArohaCore

private let start = Date(timeIntervalSince1970: 1_790_000_000)

/// A library after one scan and another, without a disk.
private struct Shelves {
    var index = LibraryIndex()
    var shelf: LibraryShelf { LibraryShelf(index) }

    /// Path, size and day of every file there is. A size of its own for each path unless one is given.
    mutating func scan(_ files: [(path: String, size: Int64, day: Double)]) {
        let all = files.map { LibraryFile(path: $0.path, size: $0.size, date: start + $0.day * 86400, name: LibraryName.read($0.path)) }
        index.take(Dictionary(grouping: all) { ($0.path as NSString).deletingLastPathComponent }.mapValues { LibraryIndex.Folder(files: $0) })
    }
    mutating func scan(_ paths: String...) {
        scan(paths.map { ($0, Int64($0.unicodeScalars.reduce(0) { $0 * 31 % 1_000_003 + Int($1.value) }), Double($0.count)) })
    }
    /// The show a file is in.
    func show(_ path: String) -> String? { shelf.shows.first { $0.episodes.contains { $0.file.path == path } }?.id }
    func film(_ path: String) -> String? { shelf.films.first { $0.file.path == path }?.id }
    func special(_ path: String) -> String? { shelf.shows.lazy.flatMap(\.episodes).first { $0.file.path == path }?.id }
}

@Suite struct LibraryIdTests {
    // MARK: Shows

    @Test func aYearThatComesLaterJoins() {
        var all = Shelves()
        all.scan("Show/01.mkv")
        let id = all.show("Show/01.mkv")
        all.scan("Show/01.mkv", "Show (2024)/02.mkv")
        #expect(all.show("Show/01.mkv") == id && all.show("Show (2024)/02.mkv") == id && id != nil)
        // A second year is another show, and the first keeps what it has.
        all.scan("Show/01.mkv", "Show (2024)/02.mkv", "Show (2019)/01.mkv")
        #expect(all.show("Show/01.mkv") == id && all.show("Show (2024)/02.mkv") == id)
        #expect(all.show("Show (2019)/01.mkv") != id)
    }

    @Test func aSecondYearTakesNothingApart() {
        var all = Shelves()
        all.scan("Show/01.mkv", "Show (2024)/02.mkv")
        let id = all.show("Show/01.mkv")
        #expect(all.show("Show (2024)/02.mkv") == id)
        all.scan("Show/01.mkv", "Show (2024)/02.mkv", "Show (2019)/03.mkv")
        #expect(all.show("Show/01.mkv") == id && all.show("Show (2019)/03.mkv") != id)
        // The one with the year goes.
        all.scan("Show/01.mkv", "Show (2019)/03.mkv")
        #expect(all.show("Show/01.mkv") == id)
    }

    @Test func theSameEpisodeOnBothSidesMeansTwoShows() {
        var all = Shelves()
        all.scan("Show/01.mkv", "Show/02.mkv")
        let id = all.show("Show/01.mkv")
        all.scan("Show/01.mkv", "Show/02.mkv", "Show (2024)/01.mkv")
        #expect(all.show("Show/01.mkv") == id && all.show("Show (2024)/01.mkv") != id)
        // Also when both are there from the start, and later without the number that told them apart.
        var both = Shelves()
        both.scan("Show/01.mkv", "Show (2024)/01.mkv")
        let ids = [both.show("Show/01.mkv"), both.show("Show (2024)/01.mkv")]
        #expect(ids[0] != ids[1])
        both.scan("Show/02.mkv", "Show (2024)/01.mkv")
        #expect([both.show("Show/02.mkv"), both.show("Show (2024)/01.mkv")] == ids)
    }

    @Test func aFirstScanIsTheSameInAnyOrder() {
        let paths = ["Show/01.mkv", "Show (2024)/02.mkv", "Show (2019)/03.mkv", "Show Part 2/01.mkv", "Other/01.mkv"]
        var first = Shelves(), second = Shelves()
        first.scan(paths.map { ($0, 1, 0) })
        second.scan(paths.reversed().map { ($0, 1, 0) })
        #expect(first.index.kept == second.index.kept)
        #expect(Set(paths.map { first.show($0) }).count == 5)
    }

    @Test func aShowThatWasAwayComesBackAsItself() {
        var all = Shelves()
        all.scan("Show/01.mkv", "Show (2024)/02.mkv")
        let id = all.show("Show/01.mkv")
        all.scan("Other/01.mkv")
        #expect(all.shelf.shows.count == 1)
        all.scan("Other/01.mkv", "Show/01.mkv")
        #expect(all.show("Show/01.mkv") == id)
    }

    /// What a later version of the reader may do.
    @Test func namesReadDifferentlyKeepTheirShow() throws {
        var all = Shelves()
        all.scan("Show/01.mkv", "Show/02.mkv")
        let id = all.show("Show/01.mkv")
        all.index.matches["show#1"] = LibraryMatch(subject: 5)
        all.index.choices["show#1"] = .init(match: LibraryMatch(subject: 6))
        all.index.favorites = [try #require(id)]
        all.index.version = LibraryIndex.version - 1
        var folder = try #require(all.index.folders["Show"])
        for place in folder.files.indices { folder.files[place].name.title = "Show New" }
        all.index.take(["Show": folder])
        #expect(all.index.version == LibraryIndex.version && all.index.matches.isEmpty)
        #expect(all.show("Show/01.mkv") == id && all.index.favorites == [id])
        #expect(all.shelf.shows.first?.seasons.first.flatMap { all.index.match($0.key)?.subject } == 6)
    }

    /// What was one show by mistake comes apart: the name that stays keeps the id, the other one gets its own.
    @Test func aWorkTakenForAnotherGetsItsOwnShow() throws {
        var all = Shelves()
        all.scan("Show/01.mkv", "Show/02.mkv", "Show/Arc 27.mkv", "Show/Arc 28.mkv")
        var folder = try #require(all.index.folders["Show"])
        for place in folder.files.indices { folder.files[place].name = LibraryName(title: "Show", episode: place + 1, isEpisode: true) }
        all.index = LibraryIndex()
        all.index.take(["Show": folder])
        let id = all.show("Show/01.mkv")
        #expect(all.shelf.shows.count == 1 && id != nil)
        all.index.version -= 1
        for place in folder.files.indices where folder.files[place].path.contains("Arc") { folder.files[place].name.title = "Show Arc" }
        all.index.take(["Show": folder])
        #expect(all.show("Show/01.mkv") == id)
        let arc = all.show("Show/Arc 27.mkv")
        #expect(arc != nil && arc != id && all.show("Show/Arc 28.mkv") == arc)
    }

    /// The decisions aren't in the file that a new version or a broken disk may throw away.
    @Test func decisionsAreApartFromTheIndex() throws {
        var all = Shelves()
        all.scan("Show/01.mkv")
        all.index.choices["show#1"] = .init(match: LibraryMatch(subject: 6))
        let again = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(all.index))
        #expect(again.kept == LibraryKept() && again.folders == all.index.folders)
        #expect(try JSONDecoder().decode(LibraryKept.self, from: JSONEncoder().encode(all.index.kept)) == all.index.kept)
    }

    // MARK: Files

    @Test func aMovedFilmStaysItself() {
        var all = Shelves()
        all.scan([("Dune (2021).mkv", 700, 1), ("Show/Specials/Show OVA 1.mkv", 300, 1), ("Heat (1995).mkv", 900, 1)])
        let film = all.film("Dune (2021).mkv"), special = all.special("Show/Specials/Show OVA 1.mkv")
        // By its name, though a copy got a new date; by its date, though it got a new name.
        all.scan([("Films/Dune (2021)/Dune (2021).mkv", 700, 5), ("Show/OVA/Show OVA 1.mkv", 300, 1), ("Heat (1995).mkv", 900, 1)])
        #expect(all.film("Films/Dune (2021)/Dune (2021).mkv") == film && film != nil)
        #expect(all.special("Show/OVA/Show OVA 1.mkv") == special && special != nil)
        all.scan([("Films/Wüste (2021).mkv", 700, 5), ("Heat (1995).mkv", 900, 1)])
        #expect(all.film("Films/Wüste (2021).mkv") == film)
    }

    @Test func twoThatCouldBeMeantStayNew() {
        var all = Shelves()
        all.scan([("a/Dune (2021).mkv", 700, 1), ("b/Dune (2021).mkv", 700, 2)])
        let old = [all.film("a/Dune (2021).mkv"), all.film("b/Dune (2021).mkv")]
        all.scan([("c/Dune (2021).mkv", 700, 3)])
        #expect(!old.contains(all.film("c/Dune (2021).mkv")))
        // Two of one size are not the same film for that alone.
        var other = Shelves()
        other.scan([("Dune (2021).mkv", 700, 1)])
        let id = other.film("Dune (2021).mkv")
        other.scan([("Heat (1995).mkv", 700, 2)])
        #expect(other.film("Heat (1995).mkv") != id)
        // No date is no proof either.
        var undated = Shelves()
        undated.scan([("Dune (2021).mkv", 700, -1e6)])
        let first = undated.film("Dune (2021).mkv")
        undated.scan([("Heat (1995).mkv", 700, -1e6)])
        #expect(undated.film("Heat (1995).mkv") != first)
    }

    @Test func aMoveMayTakeTwoScans() {
        var all = Shelves()
        all.scan([("Dune (2021).mkv", 700, 1), ("Heat (1995).mkv", 900, 1)])
        let id = all.film("Dune (2021).mkv")
        all.scan([("Heat (1995).mkv", 900, 1)])
        all.scan([("Heat (1995).mkv", 900, 1), ("Films/Dune (2021).mkv", 700, 1)])
        #expect(all.film("Films/Dune (2021).mkv") == id)
        // Moved again, and back to where it began.
        all.scan([("Heat (1995).mkv", 900, 1), ("New/Dune (2021).mkv", 700, 1)])
        #expect(all.film("New/Dune (2021).mkv") == id)
        all.scan([("Heat (1995).mkv", 900, 1), ("Dune (2021).mkv", 700, 1)])
        #expect(all.film("Dune (2021).mkv") == id)
    }

    @Test func anotherFileInTheOldPlaceIsAnother() {
        var all = Shelves()
        all.scan([("Film.mkv", 700, 1)])
        let id = all.film("Film.mkv")
        all.scan([("Films/Film.mkv", 700, 1)])
        all.scan([("Films/Film.mkv", 700, 1), ("Film.mkv", 800, 9)])
        let new = all.film("Film.mkv")
        #expect(all.film("Films/Film.mkv") == id && new != id && new != nil)
        all.scan([("Films/Film.mkv", 700, 1), ("Film.mkv", 800, 9)])
        #expect(all.film("Film.mkv") == new)
    }

    @Test func aFileThatWasAwayComesBackAsItself() {
        var all = Shelves()
        all.scan("Dune (2021).mkv", "Heat (1995).mkv")
        let id = all.film("Dune (2021).mkv")
        all.scan("Heat (1995).mkv")
        all.scan("Heat (1995).mkv", "Dune (2021).mkv")
        #expect(all.film("Dune (2021).mkv") == id && all.index.kept.lost.isEmpty)
    }
}
