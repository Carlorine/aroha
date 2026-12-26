import Foundation

/// An anime on Bangumi, as far as matching needs it.
public struct LibrarySubject: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    var nameCN: String
    var aliases: [String] = []
    /// TV, WEB, OVA, 剧场版 …
    public var platform: String?
    /// Main episodes, 0 when unknown.
    public var eps: Int
    /// "2023-09-29"
    var date: String?

    public var title: String { nameCN.isEmpty ? name : nameCN }
    public var cover: URL? { LocalShows.cover(id) }
    public var year: Int? { date.flatMap { Int($0.prefix(4)) } }
    var isFilm: Bool { platform == "剧场版" || platform == "电影" }
    var isShow: Bool { ["TV", "WEB", "OVA"].contains(platform ?? "") }

    /// What all its names say together: one of them often leaves out the "Part 2" that another has.
    fileprivate var said: (titles: Set<String>, season: Int, part: Int, isClear: Bool) {
        let marks = ([name, nameCN] + aliases).filter { !$0.isEmpty }.map { LibraryName.Mark($0) }
        return (Set(marks.flatMap { [$0.title] + $0.others }.map(LibraryName.key).filter { !$0.isEmpty }),
                marks.compactMap(\.season).max() ?? 1, marks.compactMap(\.part).max() ?? 1, !marks.contains { $0.isSpecial || $0.isUnclear })
    }
}

/// Where matching gets its facts. Bangumi, or a test's own list.
protocol LibraryLookup: Sendable {
    func search(_ words: String) async throws -> [LibrarySubject]
    func subject(_ id: Int) async throws -> LibrarySubject?
    /// Main chapters only.
    func chapters(_ id: Int) async throws -> [BangumiChapter]
    /// The anime named as 续集.
    func sequels(_ id: Int) async throws -> [Int]
}

/// One season, or a film, to be matched.
struct LibraryQuery: Hashable, Sendable {
    var titles: [String]
    var season: Int?
    var part: Int?
    var year: Int?
    var numbers: [Int] = []
    var isFilm = false
    var isAnime = false
    /// Every file says S01E02.
    var countsInSeason = false
}

/// What was found. Without a `subject` nothing is linked, and the user may choose.
struct LibraryMatch: Codable, Hashable, Sendable {
    /// Episodes of the season that belong to another subject: number there = number here - offset.
    struct Part: Codable, Hashable, Sendable {
        var subject: Int
        var first: Int
        var last: Int
        var offset: Int
    }
    var subject: Int?
    var title: String?
    var year: Int?
    var parts: [Part] = []
    var candidates: [LibrarySubject] = []
    var numbers: [Int] = []
    /// The highest number that is certain. A later one is looked up again. nil: any.
    var reach: Int?
    var reason: LibraryGroup.Reason?
    var date = Date()
}

/// Links only what is certain. Two works that share a name, a count that doesn't fit or a year that is off leave the
/// season to the user.
struct LibraryMatcher: Sendable {
    let lookup: any LibraryLookup

    func match(_ query: LibraryQuery) async throws -> LibraryMatch {
        var known: [LibrarySubject] = [], asked: Set<String> = []
        let keys = Set(query.titles.map(LibraryName.key).filter { !$0.isEmpty })
        for title in query.titles where asked.count < 2 && asked.insert(LibraryName.key(title)).inserted {
            for found in try await lookup.search(title) where !known.contains(where: { $0.id == found.id }) { known.append(found) }
            if let match = try await decide(query, keys, known) { return match }
        }
        // Closest names first, for the user to choose from.
        let near = known.filter { !$0.said.titles.isDisjoint(with: keys) }
        let fits = near.filter { (query.isFilm ? $0.isFilm : $0.isShow && $0.said.part == query.part ?? 1) && $0.said.season == query.season ?? 1 }
        return LibraryMatch(candidates: Array((near + known.filter { !near.contains($0) }).prefix(6)), numbers: query.numbers,
                            reason: fits.isEmpty ? .nothing : fits.count > 1 ? .several : .mismatch)
    }

    /// What a subject the user picked means for these episodes.
    func match(_ query: LibraryQuery, chosen: LibrarySubject) async throws -> LibraryMatch {
        try await settle(query, chosen, []) ?? found(query, chosen)
    }

    private func decide(_ query: LibraryQuery, _ keys: Set<String>, _ known: [LibrarySubject]) async throws -> LibraryMatch? {
        let season = query.season ?? 1, part = query.part ?? 1
        let same = known.filter { !$0.said.titles.isDisjoint(with: keys) && $0.said.isClear }
        if query.isFilm {
            let films = same.filter { $0.isFilm && $0.said.season == 1 && Self.agrees(query.year, $0.year, isLater: false) }
            guard films.count == 1, let film = films.first, query.year != nil || query.isAnime else { return nil }
            return found(query, film)
        }
        let shows = same.filter { $0.isShow && ($0.eps != 1 || query.numbers == [1]) }
        var fits = shows.filter { $0.said.season == season && $0.said.part == part }
        if fits.isEmpty, season > 1 {
            // Its own name may have a subtitle that the files leave out. The show's first season leads to it.
            let first = shows.filter { $0.said.season == 1 && $0.said.part == 1 }
            if first.count == 1 { fits = try await later(than: first[0], season: season, part: part) }
        }
        fits = fits.filter { Self.agrees(query.year, $0.year, isLater: season > 1 || part > 1) }
        if fits.count > 1 {
            // A remake has the same name. All of its episodes, and no other's, is proof enough.
            fits = fits.filter { Self.isWhole(query.numbers, $0.eps) }
        }
        guard fits.count == 1, let subject = fits.first else { return nil }
        // A live-action show may share the name too, so the name alone is not enough.
        let isProven = query.isAnime || Self.isWhole(query.numbers, subject.eps) || (query.year != nil && query.year == subject.year)
            || (query.year != nil && season == 1 && part == 1)
        guard let match = try await settle(query, subject, shows.filter { $0.said.season == season }),
              isProven || !match.parts.isEmpty else { return nil }
        return match
    }

    private func found(_ query: LibraryQuery, _ subject: LibrarySubject) -> LibraryMatch {
        LibraryMatch(subject: subject.id, title: subject.title, year: subject.year, numbers: query.numbers,
                     reach: query.isFilm || subject.eps == 0 ? nil : subject.eps)
    }

    /// Which chapter every number is. nil when one of them could be two, or none. `halves`: the subjects of this season.
    private func settle(_ query: LibraryQuery, _ subject: LibrarySubject, _ halves: [LibrarySubject]) async throws -> LibraryMatch? {
        var match = found(query, subject)
        guard !query.isFilm, let low = query.numbers.min(), let high = query.numbers.max() else { return match }
        let part = query.part ?? 1

        // "Part 2 - 01" and "Part 2 - 13" are both common. The counts of both halves tell which it is.
        if part == 2 {
            guard let first = Self.only(halves.filter { $0.said.part == 1 }), first.eps > 0, subject.eps > 0,
                  (first.date ?? "9") < (subject.date ?? "") else {
                return low == 1 && (subject.eps == 0 || high <= subject.eps) ? match : nil
            }
            if low <= first.eps { return high <= subject.eps ? match : nil }
            guard high > subject.eps, high <= first.eps + subject.eps else { return nil }
            match.parts = [.init(subject: subject.id, first: first.eps + 1, last: first.eps + subject.eps, offset: first.eps)]
            match.reach = first.eps + subject.eps
            return match
        }
        if part > 2 { return low == 1 && high <= subject.eps ? match : nil }

        if (query.season ?? 1) > 1, !query.countsInSeason {
            // The second season may go on counting from the first: 29 is its first episode.
            let chapters = try await lookup.chapters(subject.id)
            if let run = BangumiChapters.continuation(number: high, in: chapters), low >= run.episodes.lowerBound {
                guard high > subject.eps else { return nil }
                match.parts = [.init(subject: subject.id, first: run.episodes.lowerBound, last: run.episodes.upperBound, offset: run.offset)]
                match.reach = run.episodes.upperBound
                return match
            }
        }
        if subject.eps == 0 || high <= subject.eps { return match }

        // One season here, two halves there.
        if let second = Self.only(halves.filter { $0.said.part == 2 }), second.eps > 0, (subject.date ?? "9") < (second.date ?? ""),
           high <= subject.eps + second.eps {
            match.parts = [.init(subject: second.id, first: subject.eps + 1, last: subject.eps + second.eps, offset: subject.eps)]
            match.reach = subject.eps + second.eps
            return match
        }
        guard (query.season ?? 1) == 1 else { return nil }
        // Counted through the whole show: only chapters that carry that very number count.
        var last = subject.id, reach = subject.eps, seen: Set<Int> = [subject.id]
        for _ in 0..<6 where high > reach {
            var next: (id: Int, run: (episodes: ClosedRange<Int>, offset: Int))?
            for id in try await lookup.sequels(last) where seen.insert(id).inserted {
                guard try await lookup.subject(id)?.isShow == true,
                      let run = BangumiChapters.continuation(number: reach + 1, in: try await lookup.chapters(id)),
                      run.episodes.lowerBound == reach + 1 else { continue }
                guard next == nil else { return nil }
                next = (id, run)
            }
            guard let next else { return nil }
            match.parts.append(.init(subject: next.id, first: next.run.episodes.lowerBound, last: next.run.episodes.upperBound,
                                     offset: next.run.offset))
            (last, reach) = (next.id, next.run.episodes.upperBound)
            match.reach = reach
        }
        return high <= reach ? match : nil
    }

    private func later(than first: LibrarySubject, season: Int, part: Int) async throws -> [LibrarySubject] {
        var line = [first.id], seen: Set<Int> = [first.id], found: [LibrarySubject] = []
        for _ in 0..<8 {
            var next: [Int] = []
            for id in line {
                for sequel in try await lookup.sequels(id) where seen.insert(sequel).inserted {
                    guard let subject = try await lookup.subject(sequel) else { continue }
                    next.append(sequel)
                    if subject.isShow, subject.said.isClear, subject.said.season == season, subject.said.part == part { found.append(subject) }
                }
            }
            if !found.isEmpty || next.isEmpty { break }
            line = next
        }
        return found
    }

    /// A show that starts in December has the next year in many folders. Later seasons are often in a folder with the
    /// year of the first.
    private static func agrees(_ year: Int?, _ other: Int?, isLater: Bool) -> Bool {
        guard let year else { return true }
        guard let other else { return false }
        return isLater ? other >= year : abs(other - year) <= 1
    }

    private static func isWhole(_ numbers: [Int], _ count: Int) -> Bool { count > 1 && Set(numbers) == Set(1...count) }
    private static func only(_ list: [LibrarySubject]) -> LibrarySubject? { list.count == 1 ? list[0] : nil }
}

/// Bangumi's public API. One request a second at most, and nothing about the user in them.
actor LibraryBangumi: LibraryLookup {
    static let shared = LibraryBangumi()

    private let base = "https://api.bgm.tv"
    private var free = ContinuousClock.now
    private var subjects: [Int: LibrarySubject] = [:], lists: [Int: [BangumiChapter]] = [:], next: [Int: [Int]] = [:]

    func search(_ words: String) async throws -> [LibrarySubject] {
        var request = URLRequest(url: URL(string: base + "/v0/search/subjects?limit=20")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["keyword": words, "filter": ["type": [2]]])
        let list = (try await ask(request) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        let found = list.compactMap(Self.read)
        for subject in found { subjects[subject.id] = subject }
        return found
    }

    func subject(_ id: Int) async throws -> LibrarySubject? {
        if let known = subjects[id] { return known }
        guard let found = (try await get("/v0/subjects/\(id)") as? [String: Any]).flatMap(Self.read) else { return nil }
        subjects[id] = found
        return found
    }

    func chapters(_ id: Int) async throws -> [BangumiChapter] {
        if let known = lists[id] { return known }
        var rows: [[String: Any]] = []
        while true {
            guard let page = try await get("/v0/episodes?subject_id=\(id)&type=0&limit=200&offset=\(rows.count)") as? [String: Any],
                  let data = page["data"] as? [[String: Any]] else { throw LibraryFailure.offline }
            rows += data
            if data.isEmpty || rows.count >= page["total"] as? Int ?? 0 { break }
        }
        let list = rows.compactMap { row in
            (row["id"] as? Int).map { BangumiChapter(id: $0, ep: (row["ep"] as? NSNumber)?.intValue, sort: (row["sort"] as? NSNumber)?.doubleValue, isMain: true) }
        }
        lists[id] = list
        return list
    }

    func sequels(_ id: Int) async throws -> [Int] {
        if let known = next[id] { return known }
        let rows = try await get("/v0/subjects/\(id)/subjects") as? [[String: Any]] ?? []
        let list = rows.filter { $0["relation"] as? String == "续集" && $0["type"] as? Int == 2 }.compactMap { $0["id"] as? Int }
        next[id] = list
        return list
    }

    private func get(_ path: String) async throws -> Any { try await ask(URLRequest(url: URL(string: base + path)!)) }

    private func ask(_ request: URLRequest) async throws -> Any {
        let turn = max(free, .now)
        free = turn + .seconds(1)
        try await Task.sleep(until: turn)
        var request = request
        request.timeoutInterval = 30
        request.setValue("aroha/0.2 (https://aroha.win)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, answer) = try await URLSession.shared.data(for: request)
            let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return NSNull() }
            // Tried again with the next scan.
            guard code == 200 else { throw LibraryFailure.answer(code) }
            return try JSONSerialization.jsonObject(with: data)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw LibraryFailure.offline
        }
    }

    static func read(_ row: [String: Any]) -> LibrarySubject? {
        guard let id = row["id"] as? Int, row["type"] as? Int ?? 2 == 2 else { return nil }
        let aliases = (row["infobox"] as? [[String: Any]] ?? []).filter { $0["key"] as? String == "别名" }.flatMap { entry -> [String] in
            if let one = entry["value"] as? String { return [one] }
            return (entry["value"] as? [[String: Any]] ?? []).compactMap { $0["v"] as? String }
        }
        return LibrarySubject(id: id, name: row["name"] as? String ?? "", nameCN: row["name_cn"] as? String ?? "", aliases: aliases,
                              platform: row["platform"] as? String, eps: row["eps"] as? Int ?? row["total_episodes"] as? Int ?? 0,
                              date: row["date"] as? String)
    }
}
