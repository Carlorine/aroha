import CryptoKit
import Foundation

/// A video in a library.
struct LibraryFile: Codable, Hashable, Sendable {
    var path: String
    var size: Int64
    var date: Date
    var name: LibraryName
    /// Subtitle files next to it that carry its name.
    var subtitles: [String] = []
}

/// What a library is known to hold. Kept on this Mac, so that it can be looked at while its disk is away.
struct LibraryIndex: Codable, Sendable {
    /// How the id of every library's account starts.
    static let accountPrefix = "aroha-library-"
    /// Raised when names are read differently: the next scan reads and matches everything again. Until then the old files
    /// are shown, and they tell which work a new name was before, so fields of older versions have to stay readable.
    static let version = 2

    struct Folder: Codable, Hashable, Sendable {
        var files: [LibraryFile] = []
        /// A poster in this folder, with its date.
        var images: [String: Date] = [:]
    }
    /// What the user decided. Wins over every match and stays through every scan.
    struct Choice: Codable, Hashable, Sendable {
        /// Without a subject: keep the name of the files.
        var match: LibraryMatch
    }

    var version = LibraryIndex.version
    var folders: [String: Folder] = [:]
    var scanned: Date?
    var matches: [String: LibraryMatch] = [:]
    var kept = LibraryKept()
    /// The last scan couldn't read every folder with files in it. Not saved: the next scan says it again.
    var isPartial = false

    private enum CodingKeys: CodingKey { case version, folders, scanned, matches }

    var choices: [String: Choice] {
        get { kept.choices }
        set { kept.choices = newValue }
    }
    var favorites: Set<String> {
        get { kept.favorites }
        set { kept.favorites = newValue }
    }

    func match(_ key: String) -> LibraryMatch? { choices[key]?.match ?? matches[key] }

    /// Short, the same every time, and without the path in it.
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Ids

/// What no scan can find out again: the user's decisions, and which id was given to what. It has a file of its own, so
/// that an index that is thrown away or can't be read never takes it along.
struct LibraryKept: Codable, Equatable, Sendable {
    /// Of a file that is away, to know it again elsewhere.
    struct Trace: Codable, Hashable, Sendable {
        let size: Int64
        let date: Date
        let name: String

        fileprivate init(_ file: LibraryFile) {
            size = file.size
            date = file.date
            name = file.work.text + "|" + (file.name.label ?? "") + "|" + [file.name.episode, file.name.last].compactMap { $0.map(String.init) }.joined(separator: "-")
        }
        /// A source that gives no dates says nothing with them.
        fileprivate func isSame(_ other: Trace) -> Bool {
            size == other.size && (name == other.name || (date == other.date && date.timeIntervalSince1970 > 0))
        }
    }

    /// Which show a name belongs to, by `LibraryName.Work.text`. Once given it never changes: progress, choices and
    /// favorites hang on it.
    var homes: [String: String] = [:]
    /// The path a file had when it got its id, where that isn't its path now.
    var origins: [String: String] = [:]
    var lost: [String: Trace] = [:]
    /// Names that were in a folder before. "3 foo" is an episode because of 1 and 2, and stays one without them.
    var gone: [String: Set<String>] = [:]
    var choices: [String: LibraryIndex.Choice] = [:]
    var favorites: Set<String> = []
}

extension LibraryName {
    /// The show this name alone speaks of. A second part is a work of its own, because its episodes often start at 1 again.
    struct Work: Hashable {
        let title: String, part: String
        let year: Int?

        var text: String { title + (year.map { "#\($0)" } ?? "") + part }
        /// The same for every year.
        var base: String { title + part }

        fileprivate init(title: String, part: String, year: Int?) { self.title = title; self.part = part; self.year = year }
        /// Titles have only letters and digits in them.
        fileprivate init(text: String) {
            let parts = text.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
            title = parts[0]
            year = parts.dropFirst().lazy.compactMap { Int($0) }.first
            part = parts.dropFirst().first { $0.hasPrefix("p") }.map { "#" + $0 } ?? ""
        }
    }

    /// `place`: tells works apart whose names say nothing.
    fileprivate func work(in place: String) -> Work {
        Work(title: Self.key(title) + (isNameless ? LibraryIndex.hash(place) : ""), part: part.flatMap { $0 > 1 ? "#p\($0)s\(season ?? 1)" : nil } ?? "", year: year)
    }
}

extension LibraryFile {
    /// Only from its own name, and only when that is clearly one of an episode or a release. Folders can be called anything.
    var recognisedTitle: String? {
        FileTitle.recognised(((path as NSString).lastPathComponent as NSString).deletingPathExtension)?.title
    }

    /// nil for a special, for a file with several episodes, and where name and folder contradict each other.
    var number: Int? { name.doubt == nil ? said : nil }
    /// The same as it is written, right or wrong.
    var said: Int? { name.isEpisode && !name.isSpecial && name.season != 0 && name.last == nil ? name.episode : nil }

    var work: LibraryName.Work { name.work(in: name.isNameless ? place : "") }
    /// The folder of the work, without those of its seasons.
    var place: String {
        var parts = path.split(separator: "/").dropLast()
        while let last = parts.last, case let mark = LibraryName.Mark(String(last)), mark.title.isEmpty, mark.season != nil || mark.part != nil { parts.removeLast() }
        return parts.joined(separator: "/")
    }

    /// Every episode in it, with its season.
    fileprivate var slots: [[Int]] {
        guard name.doubt == nil, let first = name.episode else { return [] }
        let season = name.isSpecial ? 0 : name.season ?? 1
        return (first...max(first, min(name.last ?? first, first + 200))).map { [season, $0] }
    }
}

extension LibraryIndex {
    /// Takes over a scan that got through. Only here are ids given, so nothing changes one while files are half read.
    mutating func take(_ new: [String: Folder], at date: Date = Date()) {
        let before = Dictionary(folders.values.lazy.flatMap(\.files).map { ($0.path, $0) }) { first, _ in first }
        let files = new.values.flatMap(\.files)
        giveHomes(files, before)
        giveOrigins(files, before)
        for (path, folder) in folders {
            let left = Self.teachers(folder.files, without: new[path]?.files.map(\.path) ?? [])
            if !left.isEmpty { kept.gone[path, default: []].formUnion(left) }
        }
        if version != Self.version { (version, matches) = (Self.version, [:]) }
        (folders, scanned) = (new, date)
    }

    /// The names of files that are gone and were episodes only because of the others there. They still tell what those are.
    static func teachers(_ files: [LibraryFile], without here: [String]) -> Set<String> {
        let here = Set(here)
        return Set(files.filter { !here.contains($0.path) && $0.name.isEpisode && !LibraryName.read($0.path).isEpisode }.map { ($0.path as NSString).lastPathComponent })
    }

    private mutating func giveHomes(_ files: [LibraryFile], _ before: [String: LibraryFile]) {
        var works: [LibraryName.Work: [LibraryFile]] = [:]
        for file in files where file.name.isEpisode { works[file.work, default: []].append(file) }
        let open = works.keys.filter { kept.homes[$0.text] == nil }.sorted { ($0.year == nil ? 1 : 0, $0.text) < ($1.year == nil ? 1 : 0, $1.text) }
        guard !open.isEmpty else { return }

        var relatives: [String: [(hasYear: Bool, home: String)]] = [:]
        for (text, home) in kept.homes {
            let work = LibraryName.Work(text: text)
            relatives[work.base, default: []].append((work.year != nil, home))
        }
        var slots: [String: Set<[Int]>] = [:]
        for (work, files) in works { if let home = kept.homes[work.text] { slots[home, default: []].formUnion(files.flatMap(\.slots)) } }

        for work in open {
            let files = works[work]!, own = Set(files.flatMap(\.slots)), near = relatives[work.base] ?? []
            var home = work.text
            // The same files under a name that is read differently now.
            let past = Set(files.map { file in before[file.path].flatMap { $0.name.isEpisode ? kept.homes[$0.work.text] : nil } })
            // Only when that one has no other files now: two works that were taken for one must not stay one.
            if past.count == 1, let one = past.first, let one, slots[one] == nil {
                home = one
            } else {
                let other = if work.year == nil {
                    Set(near.map(\.home)).count == 1 ? near[0].home : nil
                } else {
                    near.first { !$0.hasYear }.flatMap { found in near.contains { $0.hasYear && $0.home == found.home } ? nil : found.home }
                }
                // Both with an episode 1 in files of their own: two shows of one name.
                if let other, own.isDisjoint(with: slots[other] ?? []) { home = other }
            }
            kept.homes[work.text] = home
            relatives[work.base, default: []].append((work.year != nil, home))
            slots[home, default: []].formUnion(own)
        }
    }

    /// Films, specials and files with several episodes have an id by their path. It goes along when one is moved.
    private mutating func giveOrigins(_ files: [LibraryFile], _ before: [String: LibraryFile]) {
        let paths = Set(files.map(\.path)), now = files.filter { $0.number == nil }
        let fresh = now.filter { before[$0.path] == nil && kept.lost[$0.path] == nil && kept.origins[$0.path] == nil }.map { ($0.path, LibraryKept.Trace($0)) }
        for file in before.values where file.number == nil && !paths.contains(file.path) { kept.lost[file.path] = LibraryKept.Trace(file) }
        for path in paths { kept.lost[path] = nil }

        // A move is only certain when nothing else could be meant, on either side.
        let away = Dictionary(grouping: kept.lost, by: \.value.size)
        let pairs = fresh.flatMap { path, trace in (away[trace.size] ?? []).filter { $0.value.isSame(trace) }.map { (new: path, old: $0.key) } }
        let news = Dictionary(grouping: pairs, by: \.new), olds = Dictionary(grouping: pairs, by: \.old)
        for pair in pairs where news[pair.new]!.count == 1 && olds[pair.old]!.count == 1 {
            kept.origins[pair.new] = kept.origins.removeValue(forKey: pair.old) ?? pair.old
            kept.lost[pair.old] = nil
        }
        // Another file where one was that has taken its id along. No path has "//" in it.
        var used = Set(kept.origins.values)
        for path in now.map(\.path).sorted() where kept.origins[path] == nil && used.contains(path) {
            let origin = (2...).lazy.map { "\(path)//\($0)" }.first { !used.contains($0) }!
            kept.origins[path] = origin
            used.insert(origin)
        }
    }

    func home(_ file: LibraryFile) -> String {
        let work = file.work.text
        return kept.homes[work] ?? work
    }
    func id(ofPath path: String) -> String { "f" + Self.hash(kept.origins[path] ?? path) }
}

/// The files of an index as shows, seasons and films.
struct LibraryShelf: Sendable {
    struct Episode: Sendable {
        let id: String
        let file: LibraryFile
        /// nil for a special without a number, for a file with several episodes, as marking it must not mark just one, and
        /// where nobody knows whether the number is right.
        fileprivate(set) var number: Int?
        let title: String
        fileprivate let order: Double
    }
    struct Season: Sendable {
        let key: String
        let number: Int
        var episodes: [Episode] = []

        /// Those that count, or what the names say when none does.
        var numbers: [Int] {
            let sure = episodes.compactMap(\.number)
            return sure.isEmpty ? episodes.compactMap(\.file.said) : sure
        }
    }
    struct Show: Sendable {
        let id: String
        let title: String
        /// `title` when it is a matched work's. nil: it is the name of a file or folder.
        let work: String?
        let others: [String]
        let part: Int?
        let year: Int?
        let isAnime: Bool
        /// By number, specials (0) last.
        fileprivate(set) var seasons: [Season]
        let image: String?
        let added: Date
        /// All of its names, for searching.
        let words: String

        var episodes: [Episode] { seasons.flatMap(\.episodes) }
    }
    struct Film: Sendable {
        let id: String
        let key: String
        let file: LibraryFile
        let image: String?
        let words: String
    }

    private(set) var shows: [Show] = []
    private(set) var films: [Film] = []
    private(set) var showPlaces: [String: Int] = [:], filmPlaces: [String: Int] = [:]
    /// Unnumbered episodes by id.
    private(set) var loose: [String: (show: Int, season: Int)] = [:]
    /// The source itself is a folder for anime, and so is everything in it.
    private var isAnime = false

    func show(_ id: String) -> Show? { showPlaces[id].map { shows[$0] } }
    func film(_ id: String) -> Film? { filmPlaces[id].map { films[$0] } }

    init() {}

    init(_ index: LibraryIndex, isAnime: Bool = false) {
        self.isAnime = isAnime
        var groups: [String: [LibraryFile]] = [:]
        for file in index.folders.values.lazy.flatMap(\.files) {
            if file.name.isEpisode { groups[index.home(file), default: []].append(file) } else { films.append(Self.film(file, index)) }
        }
        shows = groups.map { key, files in Self.show(key, files, index, isAnime: isAnime) }.sorted { $0.id < $1.id }
        films.sort { $0.id < $1.id }
        for (place, show) in shows.enumerated() {
            showPlaces[show.id] = place
            for (number, season) in show.seasons.enumerated() {
                for episode in season.episodes where episode.id.hasPrefix("f") { loose[episode.id] = (place, number) }
            }
        }
        for (place, film) in films.enumerated() { filmPlaces[film.id] = place }
    }

    private static func show(_ key: String, _ files: [LibraryFile], _ index: LibraryIndex, isAnime: Bool) -> Show {
        let id = "s" + LibraryIndex.hash(key), files = files.sorted { $0.path < $1.path }
        var seasons: [Int: [String: Episode]] = [:]
        for file in files.sorted(by: { ($0.date, $0.path) < ($1.date, $1.path) }) {
            let name = file.name, number = name.isSpecial ? 0 : name.season ?? 1
            let episode: Episode
            if let own = file.number {
                episode = Episode(id: "\(id)-\(number)-\(own)", file: file, number: own, title: "第 \(own) 集", order: Double(own))
            } else {
                let title = if let last = name.last, let first = name.episode { "第 \(first)–\(last) 集" } else {
                    name.label ?? name.episode.map { "第 \($0) 集" } ?? (file.path as NSString).lastPathComponent
                }
                episode = Episode(id: index.id(ofPath: file.path), file: file, number: nil, title: title,
                                  order: name.episode.map(Double.init) ?? name.label.flatMap(Double.init) ?? .infinity)
            }
            // Of two files for one episode the newest counts.
            seasons[number, default: [:]][episode.id] = episode
        }
        // All of a season contradict their folder: the user has said what it is, and so that the numbers are right.
        for (number, episodes) in seasons where number > 0 && episodes.values.allSatisfy({ $0.file.name.doubt != nil })
            && index.choices["\(key)#\(number)"]?.match.subject != nil {
            for (id, episode) in episodes { seasons[number]?[id]?.number = episode.file.said }
        }
        let list = seasons.map { number, episodes in
            Season(key: "\(key)#\(number)", number: number, episodes: episodes.values.sorted { ($0.order, $0.file.path) < ($1.order, $1.file.path) })
        }.sorted { ($0.number == 0 ? Int.max : $0.number) < ($1.number == 0 ? Int.max : $1.number) }
        let first = files[0].name
        var seen: Set<String> = [LibraryName.key(first.title)]
        let others = files.flatMap { [$0.name.title] + $0.name.others }.filter { seen.insert(LibraryName.key($0)).inserted }
        // Bangumi's name of the first season it knows, without the season.
        let match = list.lazy.filter { $0.number > 0 }.compactMap { index.match($0.key) }.first { $0.subject != nil }
        let known = match?.title.map { LibraryName.Mark($0).title }.flatMap { $0.isEmpty ? nil : $0 }
        let part = first.part.flatMap { $0 > 1 ? $0 : nil }
        let own = first.title.isEmpty ? files[0].place.split(separator: "/").last.map(String.init) ?? ((files[0].path as NSString).lastPathComponent as NSString).deletingPathExtension : first.title
        let suffix = part.map { " Part \($0)" } ?? ""
        let title = (known ?? own) + suffix
        let folders = Set(files.flatMap { file in
            let folder = (file.path as NSString).deletingLastPathComponent
            return [(folder as NSString).deletingLastPathComponent, folder]
        }).filter { !$0.isEmpty }.sorted { ($0.count, $0) < ($1.count, $1) }
        return Show(id: id, title: title, work: known.map { $0 + suffix }, others: others, part: part,
                    year: files.compactMap(\.name.year).first ?? match?.year,
                    isAnime: isAnime || files.contains(where: \.name.isAnime), seasons: list,
                    image: folders.lazy.compactMap { folder in poster(in: index.folders[folder], folder) }.first,
                    added: files.map(\.date).max() ?? .distantPast,
                    words: ([title, first.title] + others + files.flatMap { [$0.name.folder, $0.name.alias].compactMap { $0 } })
                        .map(LibraryName.key).joined(separator: "\n"))
    }

    private static func film(_ file: LibraryFile, _ index: LibraryIndex) -> Film {
        let origin = index.kept.origins[file.path] ?? file.path
        let key = "film#" + LibraryName.key(file.name.title) + (file.name.year.map { "#\($0)" } ?? "")
            + (file.name.isNameless ? "@" + LibraryIndex.hash((origin as NSString).deletingLastPathComponent) : "")
        let folder = (file.path as NSString).deletingLastPathComponent, holder = index.folders[folder]
        let stem = ((file.path as NSString).lastPathComponent as NSString).deletingPathExtension
        let own = holder?.images.first { image, _ in
            let name = (image as NSString).deletingPathExtension
            return name == stem || name == stem + "-poster"
        }.map { image, date in imageName(folder, image, date) }
        return Film(id: index.id(ofPath: file.path), key: key, file: file,
                    image: own ?? (holder?.files.count == 1 && !folder.isEmpty ? poster(in: holder, folder) : nil),
                    words: ([file.name.title] + file.name.others + LibraryName.Mark(file.name.title).halves + [index.match(key)?.title ?? ""])
                        .map(LibraryName.key).joined(separator: "\n"))
    }

    // MARK: Pictures

    private static let posters = ["poster", "folder", "cover"]

    static func isPoster(_ name: String) -> Bool {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return posters.contains(stem) || stem.hasSuffix("-poster")
    }

    private static func poster(in folder: LibraryIndex.Folder?, _ path: String) -> String? {
        guard let folder else { return nil }
        for wanted in posters {
            if let (name, date) = folder.images.first(where: { ($0.key as NSString).deletingPathExtension.lowercased() == wanted }) {
                return imageName(path, name, date)
            }
        }
        return nil
    }

    /// The copy of a picture on this Mac. A changed one gets another name, so no cache shows the old.
    static func imageName(_ folder: String, _ name: String, _ date: Date) -> String {
        LibraryIndex.hash("\(folder)/\(name)@\(date.timeIntervalSince1970)") + "." + (name as NSString).pathExtension.lowercased()
    }

    // MARK: Matching

    func query(_ show: Show, _ season: Season) -> LibraryQuery? {
        let sure = season.episodes.filter { $0.number != nil }, names = sure.map(\.file.name), numbers = sure.compactMap(\.number)
        guard season.number > 0, !numbers.isEmpty, !names[0].title.isEmpty else { return nil }
        let said = names.compactMap(\.season).first
        return LibraryQuery(titles: ([names[0].title] + show.others), aliases: Array(Set(names.compactMap(\.alias))).sorted(),
                            hints: Array(Set(names.compactMap(\.folder))).sorted(), season: said, part: show.part, year: names.compactMap(\.year).first,
                            numbers: numbers, isAnime: show.isAnime, countsInSeason: names.allSatisfy(\.countsInSeason))
    }

    /// Only films that are kept or named like anime are looked up: a big film library would ask thousands of times.
    func query(_ film: Film, always: Bool = false) -> LibraryQuery? {
        let name = film.file.name
        guard always || isAnime || name.isAnime || name.title.contains(/[\u{3040}-\u{30FF}]|剧场版|劇場版/) else { return nil }
        return LibraryQuery(titles: [name.title] + name.others, year: name.year, isFilm: true, isAnime: true)
    }
}
