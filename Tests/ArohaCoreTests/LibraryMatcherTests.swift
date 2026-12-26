import Foundation
import Testing
@testable import ArohaCore

/// Bangumi as far as a test needs it.
actor FakeLookup: LibraryLookup {
    let all: [LibrarySubject], next: [Int: [Int]], starts: [Int: Int]
    private(set) var words: [String] = []

    /// `starts`: the running number of a subject's first chapter, 1 when it isn't named.
    init(_ all: [LibrarySubject], sequels: [Int: [Int]] = [:], starts: [Int: Int] = [:]) { self.all = all; next = sequels; self.starts = starts }

    /// Like the real one: anything that shares a beginning, not only the right one.
    func search(_ words: String) -> [LibrarySubject] {
        self.words.append(words)
        let key = LibraryName.key(words).prefix(4)
        return all.filter { ([$0.name, $0.nameCN] + $0.aliases).contains { LibraryName.key($0).contains(key) } }
    }
    func subject(_ id: Int) -> LibrarySubject? { all.first { $0.id == id } }
    func chapters(_ id: Int) -> [BangumiChapter] {
        let start = starts[id] ?? 1
        return (0..<(subject(id)?.eps ?? 0)).map { BangumiChapter(id: id * 1000 + $0, ep: $0 + 1, sort: Double(start + $0), isMain: true) }
    }
    func sequels(_ id: Int) -> [Int] { next[id] ?? [] }
}

extension LibrarySubject {
    static func show(_ id: Int, _ name: String, _ eps: Int, _ date: String, _ aliases: [String] = [], platform: String = "TV") -> LibrarySubject {
        LibrarySubject(id: id, name: "", nameCN: name, aliases: aliases, platform: platform, eps: eps, date: date)
    }
}

private let frieren = [LibrarySubject.show(1, "葬送的芙莉莲", 28, "2023-09-29", ["Sousou no Frieren"]), .show(2, "葬送的芙莉莲 第二季", 10, "2026-01-16")]
private let mushoku = [LibrarySubject.show(11, "无职转生", 11, "2021-01-10"), .show(12, "无职转生 第2部分", 12, "2021-10-03")]

private func query(_ title: String, _ numbers: ClosedRange<Int>, season: Int? = nil, part: Int? = nil, year: Int? = nil, isAnime: Bool = true,
                   inSeason: Bool = false) -> LibraryQuery {
    LibraryQuery(titles: [title], season: season, part: part, year: year, numbers: Array(numbers), isAnime: isAnime, countsInSeason: inSeason)
}

private let demon = [LibrarySubject.show(51, "鬼灭之刃", 26, "2019-04-06"), .show(52, "鬼灭之刃 游郭篇", 11, "2021-12-05")]
private let gundam = [LibrarySubject.show(61, "机动战士高达", 43, "1979-04-07"), .show(62, "机动战士高达 水星的魔女", 12, "2022-10-02")]
private let some = [LibrarySubject.show(71, "某番", 12, "2020-01-05"), .show(72, "某番 第二季", 13, "2022-01-05")]
private let hunter = [LibrarySubject.show(81, "全职猎人", 62, "1999-10-16"), .show(82, "全职猎人", 148, "2011-10-02")]
private let gourmet = [LibrarySubject.show(41, "孤独的美食家", 10, "2017-11-29")]
private let hill = [LibrarySubject.show(101, "孤山", 12, "2020-01-05"), .show(102, "孤山 第二季", 12, "2022-01-05")]
private let ranma = [LibrarySubject.show(111, "乱马1/2", 161, "1989-04-15", ["Ranma 1/2"]), .show(112, "乱马1/2", 12, "2024-10-05", ["Ranma 1/2"])]
private let basket = [LibrarySubject.show(121, "Fruits Basket", 26, "2001-07-05"), .show(122, "Fruits Basket", 25, "2019-04-05")]

/// A folder as it is on a disk, "#" for the number, and the subject its files must get.
private let folders: [(path: String, numbers: ClosedRange<Int>, all: [LibrarySubject], subject: Int?)] = [
    ("鬼灭之刃 (2019)/[G] 鬼灭之刃 游郭篇 - #.mkv", 1...11, demon, 52),
    ("鬼灭之刃 (2019)/[G] 鬼灭之刃 游郭篇 - #.mkv", 1...11, [demon[0]], nil),
    ("鬼灭之刃 (2019)/鬼灭之刃 - #.mkv", 1...26, demon, 51),
    ("鬼灭之刃 游郭篇/[G] 鬼灭之刃 - #.mkv", 1...11, demon, 52),
    ("[G] 鬼灭之刃 Hashira Training Arc - #.mkv", 1...8, demon, nil),
    ("[G] 葬送的芙莉莲 Sousou no Frieren - #.mkv", 1...28, frieren, 1),
    ("某番/[G] 某番 2 - #.mkv", 1...12, some, nil),
    ("某番/[G] 某番 - #.mkv", 1...12, some, 71),
    ("机动战士高达/[G] 水星的魔女 - #.mkv", 1...12, gundam, nil),
    ("机动战士高达/Season 1/[G] 水星的魔女 - #.mkv", 1...12, gundam, nil),
    ("机动战士高达/[G] 机动战士高达 水星的魔女 - #.mkv", 1...12, gundam, 62),
    ("机动战士高达/[G] 机动战士高达 - #.mkv", 1...43, gundam, 61),
    ("葬送的芙莉莲/[G] Sousou no Frieren - #.mkv", 1...28, frieren, 1),
    ("葬送的芙莉莲/Season 1/[G] Sousou no Frieren - #.mkv", 1...28, frieren, 1),
    ("葬送的芙莉莲/Season 2/[G] Sousou no Frieren - #.mkv", 1...3, frieren, 2),
    ("名侦探柯南/剧场版/[G] 名侦探柯南 - #.mkv", 1...3, [.show(91, "名侦探柯南", 1100, "1996-01-08")], nil),
    ("名侦探柯南/TV/[G] 名侦探柯南 - #.mkv", 1...3, [.show(91, "名侦探柯南", 1100, "1996-01-08")], 91),
    ("7 Seeds/Season 1/[G] 7 Seeds - #.mkv", 1...12, [.show(92, "7 Seeds", 12, "2019-06-28")], 92),
    ("[G] 全职猎人 - #.mkv", 1...92, hunter, nil),
    ("[G] 全职猎人 - #.mkv", 1...148, hunter, 82),
    ("全职猎人 (1999)/[G] 全职猎人 - #.mkv", 1...62, hunter, 81),
    ("【高清剧集网】孤独的美食家 第#集.mkv", 1...10, gourmet, nil),
    ("动漫/孤独的美食家/孤独的美食家 第#集.mkv", 1...10, gourmet, 41),
    ("[ANi] 某番 第二季 - #.mp4", 13...13, some, nil),
    ("[ANi] 某番 第二季 - #.mp4", 5...8, some, 72),
    ("动漫/某番/某番 S02E#.mp4", 13...13, some, 72),
    ("[ANi] 某番 第二季 - #.mp4", 5...8, [some[1]], nil),
    ("动漫/鬼灭之刃/游郭篇/[G] 鬼灭之刃 - #.mkv", 1...11, demon, 52),
    ("动漫/鬼灭之刃 (2019)/02 游郭篇/鬼灭之刃 #.mkv", 1...11, demon, 52),
    ("鬼灭之刃/游郭篇/[G] 鬼灭之刃 - #.mkv", 1...11, [demon[0]], nil),
    ("鬼灭之刃/第一季 立志篇/[G] 鬼灭之刃 - #.mkv", 1...26, demon, 51),
    ("名侦探柯南/0001-0100/[G] 名侦探柯南 - #.mkv", 1...3, [.show(91, "名侦探柯南", 1100, "1996-01-08")], 91),
    ("[G] 孤山 BD/[G] 孤山 - #.mkv", 1...12, hill, 101),
    ("孤山 第二季 BD/[G] 孤山 - #.mkv", 1...12, hill, 102),
    ("孤山系列/[G] 孤山 - #.mkv", 1...12, hill, 101),
    ("孤山/[G] 孤山 TV - #.mkv", 1...12, hill, 101),
    ("孤山/Season 1/[G] 孤山 S01E#.mkv", 1...12, hill, nil),
    ("番剧/孤山/Season 1/[G] 孤山 S01E#.mkv", 1...12, hill, 101),
    ("Fruits Basket (2019)/[G] Fruits Basket 2019 - #.mkv", 1...25, basket, 122),
    ("[SubsPlease] Ranma 1-2 (2024) - # (1080p).mkv", 1...12, ranma, 112),
    ("Ranma 1-2 (2024)/[SubsPlease] Ranma 1-2 (2024) - # (1080p).mkv", 1...12, ranma, 112),
]

private func shelf(_ paths: [String]) -> LibraryShelf {
    var index = LibraryIndex()
    index.take(Dictionary(grouping: paths) { ($0 as NSString).deletingLastPathComponent }.mapValues { paths in
        let beside = LibraryName.Neighbours(paths.map { ($0 as NSString).lastPathComponent })
        return LibraryIndex.Folder(files: paths.map { LibraryFile(path: $0, size: 1, date: Date(timeIntervalSince1970: 1_790_000_000), name: .read($0, beside: beside)) })
    })
    return LibraryShelf(index)
}

@Suite struct LibraryMatcherTests {
    private func match(_ query: LibraryQuery, _ lookup: FakeLookup) async throws -> LibraryMatch { try await LibraryMatcher(lookup: lookup).match(query) }

    @Test func theSeasonDecides() async throws {
        let lookup = FakeLookup(frieren, sequels: [1: [2]], starts: [2: 29])
        #expect(try await match(query("Sousou no Frieren", 1...28), lookup).subject == 1)
        let second = try await match(query("葬送的芙莉莲", 1...3, season: 2), lookup)
        #expect(second.subject == 2 && second.parts.isEmpty)
        #expect(try await match(query("葬送的芙莉莲", 1...3, season: 3), lookup).subject == nil)
    }

    @Test(arguments: folders.indices) func aFolderGetsItsSubjectOrNone(_ index: Int) async throws {
        let folder = folders[index], paths = folder.numbers.map { folder.path.replacingOccurrences(of: "#", with: String(format: "%02d", $0)) }
        let shelf = shelf(paths), show = try #require(shelf.shows.first), season = show.seasons[0]
        #expect(shelf.shows.count == 1 && show.episodes.count == paths.count, "\(folder.path)")
        guard let query = shelf.query(show, season) else { return #expect(folder.subject == nil, "\(folder.path)") }
        #expect(query.numbers.sorted() == Array(folder.numbers), "\(folder.path)")
        let found = try await match(query, FakeLookup(folder.all))
        #expect(found.subject == folder.subject && found.parts.isEmpty, "\(folder.path) \(folder.numbers): \(found)")
    }

    /// The franchise in the folder's name isn't the work, but it helps to choose.
    @Test func aFolderOnlySuggests() async throws {
        let shelf = shelf(["机动战士高达/[G] G no Reconguista - 01.mkv"]), show = try #require(shelf.shows.first)
        let found = try await match(try #require(shelf.query(show, show.seasons[0])), FakeLookup(gundam))
        #expect(found.subject == nil && Set(found.candidates.map(\.id)) == [61, 62])
    }

    @Test func worksDoNotShareAnId() {
        let paths = ["鬼灭之刃/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃/[G] 鬼灭之刃 游郭篇 - 01.mkv", "Fate (2006)/[G] Fate Zero - 01.mkv", "Fate (2006)/[G] Fate stay night - 01.mkv",
                     "A/TV/01.mkv", "B/TV/01.mkv", "C/正片/01.mkv", "D/正片/01.mkv", "E/剧场版/01.mkv", "F/剧场版/01.mkv", "G/1080p/01.mkv", "H/1080p/01.mkv",
                     "TV/01.mkv", "动漫/TV/01.mkv", "I/Disc 1/01.mkv", "I/Disc 2/01.mkv", "J/TV/[G] J - 01.mkv", "J/剧场版/[G] J - 01.mkv",
                     "孤山/立志篇/[G] 孤山 - 01.mkv", "孤山/游郭篇/[G] 孤山 - 01.mkv", "孤山/[G] 孤山 - 01.mkv"]
        let episodes = shelf(paths).shows.flatMap(\.episodes)
        #expect(Set(episodes.map(\.id)).count == paths.count && Set(episodes.map(\.file.path)) == Set(paths))
    }

    @Test func aRunningCountEndsInTheRightEpisode() async throws {
        let lookup = FakeLookup(frieren, sequels: [1: [2]], starts: [2: 29])
        let part = LibraryMatch.Part(subject: 2, first: 29, last: 38, offset: 28)
        // In the folder of the second season, and all in one.
        let second = try await match(query("葬送的芙莉莲", 29...31, season: 2), lookup)
        #expect(second.subject == 2 && second.parts == [part])
        let all = try await match(query("葬送的芙莉莲", 1...31), lookup)
        #expect(all.subject == 1 && all.parts == [part])
        // Further than anything there, or a sequel that starts its count again.
        #expect(try await match(query("葬送的芙莉莲", 1...40), lookup).subject == nil)
        #expect(try await match(query("葬送的芙莉莲", 1...31), FakeLookup(frieren, sequels: [1: [2]])).subject == nil)
    }

    @Test func halvesOfASeasonAreCounted() async throws {
        let lookup = FakeLookup(mushoku)
        #expect(try await match(query("无职转生", 1...11), lookup).subject == 11)
        let whole = try await match(query("无职转生", 1...23, season: 1), lookup)
        #expect(whole.subject == 11 && whole.parts == [.init(subject: 12, first: 12, last: 23, offset: 11)])
        let fresh = try await match(query("无职转生", 1...12, part: 2), lookup)
        #expect(fresh.subject == 12 && fresh.parts.isEmpty)
        let running = try await match(query("无职转生", 12...23, part: 2), lookup)
        #expect(running.subject == 12 && running.parts == [.init(subject: 12, first: 12, last: 23, offset: 11)])
        // 12 alone is the last of one count and the first of the other.
        #expect(try await match(query("无职转生", 12...12, part: 2), lookup).subject == nil)
        #expect(try await match(query("无职转生", 5...14, part: 2), lookup).subject == nil)
    }

    @Test func twoOfOneNameAreTheUsersChoice() async throws {
        let lookup = FakeLookup([.show(21, "钢之炼金术师", 51, "2003-10-04"), .show(22, "钢之炼金术师", 64, "2009-04-05")])
        let open = try await match(query("钢之炼金术师", 1...5), lookup)
        #expect(open.subject == nil && open.reason == .several && Set(open.candidates.map(\.id)) == [21, 22])
        #expect(try await match(query("钢之炼金术师", 1...5, year: 2009), lookup).subject == 22)
        #expect(try await match(query("钢之炼金术师", 1...64), lookup).subject == 22)
        // All of the first, or the second while it is still downloading.
        let whole = try await match(query("钢之炼金术师", 1...51), lookup)
        #expect(whole.subject == nil && whole.reason == .several)
        // A count nobody knows could be any.
        let vague = FakeLookup([.show(21, "钢之炼金术师", 0, "2003-10-04"), .show(22, "钢之炼金术师", 64, "2009-04-05")])
        #expect(try await match(query("钢之炼金术师", 1...64), vague).subject == nil)
    }

    @Test func aSimilarNameIsNoMatch() async throws {
        let lookup = FakeLookup([.show(31, "药屋少女的呢喃 小剧场", 24, "2023-10-21"), .show(32, "药屋少女的呢喃", 24, "2023-10-21", platform: "其他")])
        let found = try await match(query("药屋少女的呢喃", 1...24), lookup)
        #expect(found.subject == nil && found.reason == .nothing)
        let late = try await match(query("葬送的芙莉莲", 1...5, year: 2019), FakeLookup(frieren))
        #expect(late.subject == nil && late.reason == .mismatch)
    }

    /// A live-action show has the name of its anime.
    @Test func withoutASignOfAnimeTheNameIsNotEnough() async throws {
        let lookup = FakeLookup([.show(41, "孤独的美食家", 10, "2017-11-29")])
        let open = try await match(query("孤独的美食家", 1...6, isAnime: false), lookup)
        #expect(open.subject == nil && open.reason == .several)
        #expect(try await match(query("孤独的美食家", 1...12, isAnime: false), lookup).reason == .mismatch)
        // Its length is that of half of all shows, and a year next to it is another one.
        #expect(try await match(query("孤独的美食家", 1...10, isAnime: false), lookup).subject == nil)
        #expect(try await match(query("孤独的美食家", 1...10, year: 2018, isAnime: false), lookup).subject == nil)
        #expect(try await match(query("孤独的美食家", 1...6, year: 2017, isAnime: false), lookup).subject == 41)
        #expect(try await match(query("孤独的美食家", 1...12, year: 2017, isAnime: false), lookup).subject == nil)
    }

    @Test func aChoiceIsCountedTheSameWay() async throws {
        let matcher = LibraryMatcher(lookup: FakeLookup(frieren, starts: [2: 29]))
        let found = try await matcher.match(query("随便", 29...31, season: 2), chosen: frieren[1])
        #expect(found.subject == 2 && found.parts.first?.offset == 28)
    }

    @Test func aChoiceKeepsTheRunningCount() async throws {
        let half = LibraryMatcher(lookup: FakeLookup(mushoku, starts: [12: 12]))
        #expect(try await half.match(query("MT", 12...23, part: 2), chosen: mushoku[1]).parts == [.init(subject: 12, first: 12, last: 23, offset: 11)])
        #expect(try await half.match(query("MT", 1...12, part: 2), chosen: mushoku[1]).parts.isEmpty)
        #expect(try await half.match(query("MT", 5...8, part: 2), chosen: mushoku[1]).parts.isEmpty)
        // The files don't say that it is the second season.
        let second = LibrarySubject.show(95, "某番 第二季", 24, "2022-01-05"), matcher = LibraryMatcher(lookup: FakeLookup([second], starts: [95: 13]))
        #expect(try await matcher.match(query("Bouban", 13...20), chosen: second).parts == [.init(subject: 95, first: 13, last: 36, offset: 12)])
        #expect(try await matcher.match(query("Bouban", 1...24), chosen: second).parts.isEmpty)
    }

    /// Rather a question than a wrong episode.
    @Test func anUnclearChoiceAsksForTheStart() async throws {
        let half = LibraryMatcher(lookup: FakeLookup(mushoku, starts: [12: 12])), again = LibraryMatcher(lookup: FakeLookup(some))
        let long = LibrarySubject.show(95, "某番 第二季", 24, "2022-01-05"), running = LibraryMatcher(lookup: FakeLookup([long], starts: [95: 13]))
        await #expect(throws: LibraryMatcher.UnclearStart()) { try await half.match(query("MT", 12...12, part: 2), chosen: mushoku[1]) }
        await #expect(throws: LibraryMatcher.UnclearStart()) { try await half.match(query("MT", 5...14, part: 2), chosen: mushoku[1]) }
        await #expect(throws: LibraryMatcher.UnclearStart()) { try await again.match(query("某番", 13...13, season: 2), chosen: some[1]) }
        await #expect(throws: LibraryMatcher.UnclearStart()) { try await running.match(query("某番", 15...20), chosen: long) }
        await #expect(throws: LibraryMatcher.UnclearStart()) { try await again.match(query("某番", 1...13), chosen: some[0]) }
        // Written as S02E13 it is clear, and so is a first season that lacks its beginning.
        #expect(try await again.match(query("某番", 13...13, season: 2, inSeason: true), chosen: some[1]).parts.isEmpty)
        #expect(try await again.match(query("某番", 5...8), chosen: some[0]).subject == 71)
    }
}
