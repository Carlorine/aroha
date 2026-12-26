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

@Suite struct LibraryMatcherTests {
    private func match(_ query: LibraryQuery, _ lookup: FakeLookup) async throws -> LibraryMatch { try await LibraryMatcher(lookup: lookup).match(query) }

    @Test func theSeasonDecides() async throws {
        let lookup = FakeLookup(frieren, sequels: [1: [2]], starts: [2: 29])
        #expect(try await match(query("Sousou no Frieren", 1...28), lookup).subject == 1)
        let second = try await match(query("葬送的芙莉莲", 1...3, season: 2), lookup)
        #expect(second.subject == 2 && second.parts.isEmpty)
        #expect(try await match(query("葬送的芙莉莲", 1...3, season: 3), lookup).subject == nil)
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
        #expect(try await match(query("孤独的美食家", 1...6, isAnime: false), lookup).subject == nil)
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
}
