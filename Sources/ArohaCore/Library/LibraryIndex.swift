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
    /// Raised when names are read differently, so that everything is read again.
    static let version = 1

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
    var choices: [String: Choice] = [:]
    var favorites: Set<String> = []

    func match(_ key: String) -> LibraryMatch? { choices[key]?.match ?? matches[key] }

    /// Short, the same every time, and without the path in it.
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// The files of an index as shows, seasons and films.
struct LibraryShelf: Sendable {
    struct Episode: Sendable {
        let id: String
        let file: LibraryFile
        /// nil for a special without a number, and for a file with several episodes: marking it must not mark just one.
        let number: Int?
        let title: String
        fileprivate let order: Double
    }
    struct Season: Sendable {
        let key: String
        let number: Int
        var episodes: [Episode] = []
    }
    struct Show: Sendable {
        let id: String
        let title: String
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

    func show(_ id: String) -> Show? { showPlaces[id].map { shows[$0] } }
    func film(_ id: String) -> Film? { filmPlaces[id].map { films[$0] } }

    init() {}

    init(_ index: LibraryIndex) {
        let files = index.folders.values.flatMap(\.files)
        var years: [String: Set<Int>] = [:]
        for file in files where file.name.isEpisode {
            if let year = file.name.year { years[LibraryName.key(file.name.title), default: []].insert(year) }
        }
        var groups: [String: [LibraryFile]] = [:]
        for file in files {
            if file.name.isEpisode { groups[Self.showKey(file.name, years), default: []].append(file) } else { films.append(Self.film(file, index)) }
        }
        shows = groups.map { key, files in Self.show(key, files, index) }.sorted { $0.id < $1.id }
        films.sort { $0.id < $1.id }
        for (place, show) in shows.enumerated() {
            showPlaces[show.id] = place
            for (number, season) in show.seasons.enumerated() {
                for episode in season.episodes where episode.number == nil { loose[episode.id] = (place, number) }
            }
        }
        for (place, film) in films.enumerated() { filmPlaces[film.id] = place }
    }

    /// A second part is a work of its own, because its episodes often start at 1 again.
    private static func showKey(_ name: LibraryName, _ years: [String: Set<Int>]) -> String {
        let title = LibraryName.key(name.title), known = years[title] ?? []
        let year = name.year ?? (known.count == 1 ? known.first : nil)
        let part = name.part.flatMap { $0 > 1 ? "#p\($0)s\(name.season ?? 1)" : nil } ?? ""
        return title + (year.map { "#\($0)" } ?? "") + part
    }

    private static func show(_ key: String, _ files: [LibraryFile], _ index: LibraryIndex) -> Show {
        let id = "s" + LibraryIndex.hash(key)
        var seasons: [Int: [String: Episode]] = [:]
        for file in files.sorted(by: { ($0.date, $0.path) < ($1.date, $1.path) }) {
            let name = file.name, number = name.isSpecial ? 0 : name.season ?? 1
            let own = name.last == nil ? name.episode : nil
            let episode: Episode
            if number > 0, let own {
                episode = Episode(id: "\(id)-\(number)-\(own)", file: file, number: own, title: "第 \(own) 集", order: Double(own))
            } else {
                let title = if let last = name.last, let first = name.episode { "第 \(first)–\(last) 集" } else {
                    name.label ?? name.episode.map { "第 \($0) 集" } ?? (file.path as NSString).lastPathComponent
                }
                episode = Episode(id: "f" + LibraryIndex.hash(file.path), file: file, number: nil, title: title,
                                  order: name.episode.map(Double.init) ?? name.label.flatMap(Double.init) ?? .infinity)
            }
            // Of two files for one episode the newest counts.
            seasons[number, default: [:]][number > 0 && own != nil ? "\(own!)" : episode.id] = episode
        }
        let list = seasons.map { number, episodes in
            Season(key: "\(key)#\(number)", number: number, episodes: episodes.values.sorted { ($0.order, $0.file.path) < ($1.order, $1.file.path) })
        }.sorted { ($0.number == 0 ? Int.max : $0.number) < ($1.number == 0 ? Int.max : $1.number) }
        let first = files.min { $0.path < $1.path }!.name
        var seen: Set<String> = [LibraryName.key(first.title)]
        let others = files.flatMap { [$0.name.title] + $0.name.others }.filter { seen.insert(LibraryName.key($0)).inserted }
        // Bangumi's name of the first season it knows, without the season.
        let match = list.lazy.filter { $0.number > 0 }.compactMap { index.match($0.key) }.first { $0.subject != nil }
        let known = match?.title.map { LibraryName.Mark($0).title }.flatMap { $0.isEmpty ? nil : $0 }
        let part = first.part.flatMap { $0 > 1 ? $0 : nil }
        let title = (known ?? first.title) + (part.map { " Part \($0)" } ?? "")
        let folders = Set(files.flatMap { file in
            let folder = (file.path as NSString).deletingLastPathComponent
            return [(folder as NSString).deletingLastPathComponent, folder]
        }).filter { !$0.isEmpty }.sorted { ($0.count, $0) < ($1.count, $1) }
        return Show(id: id, title: title, others: others, part: part, year: files.compactMap(\.name.year).first ?? match?.year,
                    isAnime: files.contains(where: \.name.isAnime), seasons: list,
                    image: folders.lazy.compactMap { folder in poster(in: index.folders[folder], folder) }.first,
                    added: files.map(\.date).max() ?? .distantPast,
                    words: ([title, first.title] + others).map(LibraryName.key).joined(separator: "\n"))
    }

    private static func film(_ file: LibraryFile, _ index: LibraryIndex) -> Film {
        let key = "film#" + LibraryName.key(file.name.title) + (file.name.year.map { "#\($0)" } ?? "")
        let folder = (file.path as NSString).deletingLastPathComponent, holder = index.folders[folder]
        let stem = ((file.path as NSString).lastPathComponent as NSString).deletingPathExtension
        let own = holder?.images.first { image, _ in
            let name = (image as NSString).deletingPathExtension
            return name == stem || name == stem + "-poster"
        }.map { image, date in imageName(folder, image, date) }
        return Film(id: "f" + LibraryIndex.hash(file.path), key: key, file: file,
                    image: own ?? (holder?.files.count == 1 && !folder.isEmpty ? poster(in: holder, folder) : nil),
                    words: ([file.name.title] + file.name.others + [index.match(key)?.title ?? ""]).map(LibraryName.key).joined(separator: "\n"))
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
        let names = season.episodes.map(\.file.name)
        guard season.number > 0, !names.contains(where: { $0.doubt != nil }) else { return nil }
        let numbers = season.episodes.compactMap(\.number)
        guard !numbers.isEmpty else { return nil }
        let said = names.compactMap(\.season).first
        return LibraryQuery(titles: ([names[0].title] + show.others), season: said, part: show.part, year: names.compactMap(\.year).first,
                            numbers: numbers, isAnime: show.isAnime, countsInSeason: names.allSatisfy(\.countsInSeason))
    }

    /// Only films that are kept or named like anime are looked up: a big film library would ask thousands of times.
    func query(_ film: Film, always: Bool = false) -> LibraryQuery? {
        let name = film.file.name
        guard always || name.isAnime || name.title.contains(/[\u{3040}-\u{30FF}]|剧场版|劇場版/) else { return nil }
        return LibraryQuery(titles: [name.title] + name.others, year: name.year, isFilm: true, isAnime: true)
    }
}
