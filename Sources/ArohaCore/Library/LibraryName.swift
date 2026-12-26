import Foundation

/// What the path of a video says: which work, which season, which episode. Only what is written there; nothing is looked
/// up. A name that isn't clearly an episode is a film or a single video.
struct LibraryName: Codable, Hashable, Sendable {
    /// Of the work, without season, year and tags.
    var title: String
    /// Other names of the same work in the same path, such as the one behind a slash.
    var others: [String] = []
    /// A folder with another name than the file, maybe that of a whole series of works. To search by, never to link by.
    var folder: String?
    /// What the file calls itself in a season's folder, where the show's has another name. Both must be one work.
    var alias: String?
    /// nil: the path doesn't say.
    var season: Int?
    /// "Part 2" or 第2クール of a season. nil: not said.
    var part: Int?
    /// nil for a film, and for a special without a number.
    var episode: Int?
    /// The last episode of a file that holds several, as in S01E01-E02.
    var last: Int?
    var isEpisode = false
    /// An OVA, SP or 12.5: belongs to the show but isn't one of its numbered episodes.
    var isSpecial = false
    /// What a special is called, like "OVA 2" or "12.5".
    var label: String?
    var year: Int?
    /// Written as S01E02: the number surely counts within the season.
    var countsInSeason = false
    /// Named the way anime releases are, or kept in a folder for anime.
    var isAnime = false
    /// Why this is good enough to show, but not to link.
    enum Doubt: String, Codable, Sendable {
        /// The file and its folder say different things.
        case contradiction
        /// There is a season, part or range that can't be read.
        case unreadable
    }
    var doubt: Doubt?

    /// The title says nothing about which work it is: empty, a bare number, 剧场版, Movie, 正片 and the like.
    var isNameless: Bool {
        let key = Self.key(title)
        // "86" is a show and "42 (2013)" a film.
        return key.isEmpty || Self.nameless.matches(title) || (!isEpisode && year == nil && key.count < 3 && Int(key) != nil)
    }

    // MARK: Reading

    /// `path`: below the source, with "/". `beside`: what the names in the same folder have in common.
    static func read(_ path: String, beside: Neighbours = Neighbours([])) -> LibraryName {
        let parts = path.split(separator: "/").map(String.init), folders = parts.dropLast().map { (text: $0, mark: Mark(cleaned($0).text, isFolder: true)) }
        let nearest = folders.last { !$0.mark.isLayout }
        let isInSeasonFolder = nearest.map { specialFolder.matches($0.text) || $0.mark.season != nil } ?? false
        var name = file(parts.last ?? path, beside, isInSeasonFolder: isInSeasonFolder)
        name.isAnime = name.isAnime || folders.contains { Self.animeFolder.matches($0.text) }
        // 剧场版 01 and 正片 01 are no titles.
        if name.isEpisode, name.isNameless {
            if filmWord.matches(name.title) { name.becomeSpecial("剧场版") }
            name.title = ""
        }

        var show: Mark?, above = folders[..<0], isInSeason = false
        for (depth, folder) in folders.enumerated().reversed() {
            let mark = folder.mark
            if Self.specialFolder.matches(folder.text) {
                isInSeason = true
                name.isEpisode = true
                name.becomeSpecial("SP")
            } else if Self.filmWord.matches(mark.title), !Self.category.matches(mark.title)
                        || folders[..<depth].contains(where: { !Self.category.matches($0.mark.title) }) {
                // The films of a show aren't its episodes, whatever their number. A folder Movies above everything only sorts.
                if name.isEpisode { name.becomeSpecial("剧场版") }
            } else if Self.disc.matches(mark.whole) {
                // Every disc starts at 01 again.
                if name.isEpisode, name.title.isEmpty { name.doubt = name.doubt ?? .unreadable }
            } else if mark.title.isEmpty, mark.season != nil || mark.part != nil {
                isInSeason = true
                name.take(mark)
            } else if !mark.isLayout {
                if !Self.category.matches(mark.title) { (show, above) = (mark, folders[..<depth]) }
                break
            }
        }
        guard name.isEpisode else {
            // A year only from the film's own folder.
            if let own = folders.last?.mark, own == show, name.relation(to: own) != .none { name.year = name.year ?? own.year }
            return name
        }
        guard let show else { return name }

        if name.isArc(show, of: above.map(\.mark)) {
            // 鬼灭之刃/游郭篇/鬼灭之刃 - 01: only both together say which work it is, and the year above is that of the first.
            name.folder = name.title
            name.title += " " + show.title.replacing(ordinal, with: "")
            name.others = []
            name.year = show.year ?? name.year
            name.take(show)
            return name
        }
        switch name.title.isEmpty ? .same : name.relation(to: show) {
        case .same:
            if key(name.title) != key(show.title) { name.others.append(name.title) }
            name.use(show)
        case .edition:
            name.use(show)
            name.title = Self.plain(show.title)
        case .less:
            // 「鬼灭之刃 - 01」 in a folder for one arc: alone it would be the first season.
            name.others = []
            name.use(show)
        case .more where !name.isSpecial:
            // A sequel or an arc is a work of its own, and neither the folder's name nor its year is about it.
            name.take(show)
        case .none where !isInSeason:
            name.folder = show.title
            name.year = name.year ?? show.year
            name.take(show)
        case .more, .none:
            if !name.isSpecial { name.alias = name.title }
            name.others = []
            name.use(show)
        }
        return name
    }

    /// `edition`: the same but for words like BD or TV.
    private enum Relation { case same, edition, less, more, none }

    /// What the file's name says, compared with that of its folder.
    private func relation(to folder: Mark) -> Relation {
        func keys(_ names: [String]) -> Set<String> { Set(names.map(Self.key).filter { !$0.isEmpty }) }
        let own = keys([title] + others), theirs = keys([folder.title] + folder.others)
        if !own.isDisjoint(with: theirs) { return .same }
        // A year behind the name is the folder's own once more.
        let isRepeated = folder.year != nil && Self.lastYear.groups(title)?["year"].flatMap { Int($0) } == folder.year
        let mine = [isRepeated ? title.replacing(Self.lastYear, with: "") : title] + others
        if !keys(mine.map(Self.plain)).isDisjoint(with: keys(([folder.title] + folder.others).map(Self.plain))) { return .edition }
        if !own.isDisjoint(with: keys(folder.halves)) || own.contains(where: { name in theirs.contains { $0.hasPrefix(name) } }) { return .less }
        if !theirs.isDisjoint(with: keys(Mark(title).halves)) || theirs.contains(where: { name in own.contains { $0.hasPrefix(name) } }) { return .more }
        return .none
    }

    /// The folder names something else than the file does, and one above it is the file's show.
    private func isArc(_ folder: Mark, of above: [Mark]) -> Bool {
        !isSpecial && !title.isEmpty && folder.season == nil && folder.part == nil && !Self.numbersOnly.matches(folder.title)
            && relation(to: folder) == .none && above.contains { [.same, .edition, .less].contains(relation(to: $0)) }
    }

    /// Without the words behind a name that only say which edition it is. Only for comparing: a work may be called so.
    private static func plain(_ title: String) -> String { title.replacing(edition, with: "") }

    private mutating func use(_ folder: Mark) {
        title = folder.title
        others.removeAll { $0.isEmpty }
        others += folder.others
        year = folder.year ?? year
        take(folder)
    }

    private mutating func becomeSpecial(_ kind: String) {
        guard !isSpecial else { return }
        isSpecial = true
        label = label ?? episode.map { "\(kind) \($0)" }
    }

    /// Season and part of a folder the file is in.
    private mutating func take(_ folder: Mark) {
        if folder.isUnclear { doubt = doubt ?? .unreadable }
        guard !isSpecial else { return }
        if let season, let theirs = folder.season, season != theirs {
            doubt = .contradiction
            return
        }
        if let part, let theirs = folder.part, part != theirs { doubt = .contradiction }
        // The part of a season that only the folder names is not the part of the one the file names.
        if folder.season != nil || season == nil { part = part ?? folder.part }
        season = season ?? folder.season
    }

    /// What the names in one folder say together about a number that could also be part of a film's name.
    struct Neighbours: Sendable {
        /// "Show 01", "Show 02" … "Show 12". "Ocean's 11" is a film.
        fileprivate var titles: Set<String> = []
        /// Files that are only a number, and those with a name after it, that count on without a gap. "12 Angry Men" next
        /// to "13 Assassins" doesn't.
        fileprivate var bare: Set<Int> = [], named: Set<Int> = []

        init(_ names: [String]) {
            var bare: Set<Int> = [], named: Set<Int> = [], zeros: Set<Int> = []
            for name in names {
                let text = cleaned(stem(name)).text
                if let found = bareNumber.groups(text), found["number"]?.hasPrefix("0") == true, let show = found["show"] {
                    titles.insert(key(show))
                }
                guard let start = Leading(text), !start.hasYear, let number = Int(start.number) else { continue }
                if start.isAlone { bare.insert(number) } else { named.insert(number) }
                if start.number.hasPrefix("0") { zeros.insert(number) }
            }
            self.bare = Self.runs(bare) { _ in true }
            self.named = Self.runs(named) { $0.contains(1) || !zeros.isDisjoint(with: $0) }
        }

        private static func runs(_ numbers: Set<Int>, _ counts: (ClosedRange<Int>) -> Bool) -> Set<Int> {
            var found: Set<Int> = []
            for first in numbers where !numbers.contains(first - 1) {
                var last = first
                while numbers.contains(last + 1) { last += 1 }
                if last - first >= 2, counts(first...last) { found.formUnion(first...last) }
            }
            return found
        }
    }

    /// A name that starts with a number: "01", "05 [1080p]", "03 - Title", "01 Title", but also "12 Angry Men".
    private struct Leading {
        let number: String, last: String?
        /// Written like an episode: 05, 12.5, 5v2, E5.
        let isMarked: Bool
        /// Nothing or only a title behind a dash follows.
        let isAlone: Bool
        let hasYear: Bool

        init?(_ text: String) {
            guard let found = leading.groups(text), let number = found["number"] else { return nil }
            let rest = (found["rest"] ?? "").replacing(brackets, with: " ").trimmingCharacters(in: .whitespaces)
            // "86 - 03" is episode 3 of "86".
            guard !dashNumber.matches(rest) else { return nil }
            self.number = number
            last = found["last"]
            isMarked = number.hasPrefix("0") || number.contains(".") || found["mark"] != nil || found["version"] != nil
            isAlone = rest.isEmpty || rest.hasPrefix("- ")
            hasYear = year.matches(text)
        }
    }

    /// Samples, trailers, menus and openings without credits.
    static func isExtra(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        return extraFile.matches(stem(name)) || parts.dropLast().contains { isExtraFolder($0) }
    }

    static func isExtraFolder(_ name: String) -> Bool { extraFolder.matches(name) }

    /// Letters and digits only, one width, one case, one script: names that are equal like this are the same name.
    static func key(_ text: String) -> String {
        var text = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        return String(String.UnicodeScalarView(text.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }))
    }

    // MARK: One name

    private static func file(_ name: String, _ beside: Neighbours, isInSeasonFolder: Bool) -> LibraryName {
        let stem = stem(name)
        let (text, isAnime) = cleaned(stem)
        var result: LibraryName?
        if let found = seasonal.groups(text), let season = found["season"].flatMap({ Int($0) }), let number = found["number"] {
            var name = episode(number, found["last"], title: bracketed(found["show"] ?? ""))
            name.season = season
            name.countsInSeason = true
            if season == 0 {
                name.isSpecial = true
                name.season = nil
                name.label = "SP \(name.episode.map(String.init) ?? number)"
            }
            result = name
        }
        if result == nil {
            let explicit = explicit(text)
            if let start = Leading(text) {
                let counts = Int(start.number).map { (start.isAlone ? beside.bare : beside.named).contains($0) } ?? false
                // "7 Seeds - 01": the number behind the title counts. "03 Side Story #2" is a third episode all the same.
                let isOther = explicit.map { $0.episode != Int(start.number) } ?? (bareNumber.groups(text)?["show"].map { beside.titles.contains(key($0)) } ?? false)
                if isInSeasonFolder || (start.isMarked && start.isAlone) || (counts && !start.hasYear),
                   !isOther || counts || (start.isMarked && start.number.count != 3) {
                    result = episode(start.number, start.last, title: "")
                }
            }
            result = result ?? explicit
        }
        if result == nil, let found = special.groups(text) {
            var name = LibraryName(title: found["show"] ?? "", isEpisode: true, isSpecial: true)
            name.episode = found["number"].flatMap { Int($0) }
            name.label = [found["mark"], found["number"]].compactMap { $0 }.joined(separator: " ")
            result = name
        }
        if result == nil, let found = bareNumber.groups(text), let show = found["show"], let number = found["number"],
           beside.titles.contains(key(show)) {
            result = episode(number, nil, title: show)
        }
        var name = result ?? LibraryName(title: text)
        name.isAnime = isAnime
        let mark = Mark(name.title)
        name.title = mark.title
        name.others = mark.others
        name.year = mark.year
        if name.isEpisode {
            if !name.isSpecial, mark.isSpecial {
                name.isSpecial = true
                name.label = "SP" + (name.episode.map { " \($0)" } ?? "")
            }
            if !name.isSpecial { name.season = name.season ?? mark.season }
            name.part = mark.part
            if let said = mark.season, let season = name.season, said != season { name.doubt = .contradiction }
            if mark.isUnclear { name.doubt = name.doubt ?? .unreadable }
        } else {
            // "Part 2" and "II" are part of a film's name.
            name.title = mark.whole.isEmpty ? stem : mark.whole
        }
        return name
    }

    /// An episode written as one: " - 03", "[03]", 第03话.
    private static func explicit(_ text: String) -> LibraryName? {
        for pattern in counted {
            guard let found = pattern.groups(text), let number = found["number"] else { continue }
            var name = episode(number, found["last"], title: found["show"] ?? "")
            name.season = found["season"].flatMap { Int($0) }
            name.countsInSeason = name.season != nil
            return name
        }
        return nil
    }

    private static func episode(_ number: String, _ last: String?, title: String) -> LibraryName {
        var name = LibraryName(title: title, isEpisode: true)
        if let last = last.flatMap({ Int($0) }) {
            if let first = Int(number), last > first { name.last = last } else { name.doubt = .unreadable }
        }
        if let whole = Int(number) { name.episode = whole } else {
            name.isSpecial = true
            name.label = number
        }
        return name
    }

    private static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// Without the release group and the tags. `[Group][Title][03][1080p]` keeps its title and its number.
    private static func cleaned(_ name: String) -> (text: String, isAnime: Bool) {
        var text = name.contains(" ") || fraction.matches(name) ? name : name.replacing(underscores, with: " ")
        text = text.replacing(stars, with: " ")
        var isAnime = false
        if group.matches(text) {
            text = text.replacing(group, with: "")
            // Sites for films and series put their name in front too, and groups for live action number with 第01集.
            isAnime = !site.matches(name) && (animeCount.matches(text) || (brackets.matches(text) && !seriesCount.matches(text)))
        }
        let outside = text.replacing(brackets, with: " ").trimmingCharacters(in: edges)
        if key(outside).isEmpty || Int(outside) != nil {
            // Everything is in brackets: the first is the title.
            let tags = text.split { "[]【】".contains($0) }.map { $0.trimmingCharacters(in: edges) }.filter { !$0.isEmpty }
            text = tags.enumerated().map { $0.offset == 0 ? $0.element : "[\($0.element)]" }.joined(separator: " ")
        }
        // What follows the first tag about picture or sound is never part of the name, except the number in brackets.
        if let cut = text.range(of: release) {
            let rest = String(text[cut.lowerBound...])
            text = String(text[..<cut.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ([【"))
            text = bracketed(text)
            if let found = tagged.groups(rest), let number = found["number"], tagged.groups(text) == nil {
                text += " [\(number)\(found["last"].map { "-" + $0 } ?? "")]"
            }
        }
        return (text.split(separator: " ").joined(separator: " ").trimmingCharacters(in: edges), isAnime)
    }

    /// "Dune 2021" → "Dune (2021)"
    private static func bracketed(_ text: String) -> String {
        guard let year = lastYear.groups(text)?["year"] else { return text }
        return text.replacing(lastYear, with: " (\(year))")
    }

    private static let edges = CharacterSet(charactersIn: " -_.")

    // MARK: Season, part and year in a title

    /// A title taken apart: 「无职转生 第二季 Part 2 (2024)」.
    struct Mark: Hashable, Sendable {
        var title: String
        var others: [String] = []
        /// 「葬送的芙莉莲 Sousou no Frieren」 is one name twice, 「鬼灭之刃 Hashira Training Arc」 is not. Only together do they
        /// say anything.
        var halves: [String] = []
        var season: Int?
        var part: Int?
        var year: Int?
        var isSpecial = false
        /// There is a season or part, but not one that can be read.
        var isUnclear = false
        /// Only without the year.
        var whole: String

        init(_ text: String, isFolder: Bool = false) {
            var text = text.replacing(LibraryName.brackets, with: " ")
            if let found = LibraryName.year.groups(text), let value = found["year"].flatMap({ Int($0) }) {
                year = value
                text = text.replacing(LibraryName.year, with: " ")
            }
            whole = Self.tidy(text)
            // S1-S3, 第1-3季: a folder with several seasons is none of them.
            text = text.replacing(LibraryName.severalSeasons, with: " ")
            for pattern in LibraryName.parts {
                guard let found = pattern.groups(text) else { continue }
                // 后半 has no number.
                let value = found["number"].map(LibraryName.number) ?? 2
                if value == nil { isUnclear = true }
                part = part ?? value
                text = text.replacing(pattern, with: " ")
            }
            for pattern in LibraryName.seasons {
                guard let found = pattern.groups(text) else { continue }
                let value = found["number"].flatMap(LibraryName.number)
                if value == nil { isUnclear = true }
                season = season ?? value
                text = text.replacing(pattern, with: " ")
            }
            if let found = LibraryName.specialTail.groups(text), let show = found["show"] {
                isSpecial = true
                text = show
            }
            text = text.replacing(LibraryName.wholeSet, with: " ")
            // 「某番 01-12」 is a folder with twelve files, "Ranma 1-2" a name.
            if isFolder, let found = LibraryName.range.groups(text), let first = found["first"], let last = found["last"].flatMap({ Int($0) }),
               first == "01" || last - (Int(first) ?? 0) > 1 {
                text = text.replacing(LibraryName.range, with: "").replacing(LibraryName.wholeSet, with: " ")
            }
            let names = Self.tidy(text).split(separator: LibraryName.slash).map { Self.tidy(String($0)) }.filter { !$0.isEmpty }
            title = names.first ?? ""
            others = Array(names.dropFirst())
            if let found = LibraryName.twoScripts.groups(title), let first = found["first"], let second = found["second"] {
                halves = [Self.tidy(first), Self.tidy(second)]
            }
        }

        /// Of a folder: TV, 正片, BD, 1080p. Says how the files are kept, and the show is above it.
        fileprivate var isLayout: Bool {
            season == nil && part == nil && year == nil && (title.isEmpty || LibraryName.nameless.matches(title) || LibraryName.format.matches(whole))
        }

        private static func tidy(_ text: String) -> String {
            text.replacing(LibraryName.emptyBrackets, with: " ").split(separator: " ").joined(separator: " ")
                .trimmingCharacters(in: LibraryName.edges)
        }
    }

    /// 2, 十二, Ⅱ, iii. nil for anything else: a season that can't be read is not the first.
    fileprivate static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let roman = ["Ⅱ": 2, "Ⅲ": 3, "Ⅳ": 4, "Ⅴ": 5, "Ⅵ": 6, "I": 1, "II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6]
        if let value = roman[text.uppercased()] { return value }
        let digits = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let parts = text.split(separator: "十", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return digits[text] }
        guard let tens = parts[0].isEmpty ? 1 : digits[parts[0]], let ones = parts[1].isEmpty ? 0 : digits[parts[1]] else { return nil }
        return tens * 10 + ones
    }

    // MARK: Patterns

    private static let digits = #"(?<number>(?:1[0-8]\d\d|\d{1,3})(?:\.\d)?)(?:\s?v\d)?(?:[-~](?<last>\d{1,4})(?:v\d)?)?(?:\s*(?:END|FIN|完))?"#
    private static let count = #"(?<number>[一二三四五六七八九十]{1,3}|\d{1,2})"#

    private static let seasonal = Pattern(#"^(?<show>.*?)[\s\[(-]*\bS(?<season>\d{1,2})\s?E(?<number>\d{1,4}(?:\.\d)?)(?!\d)(?:(?:\s?[-~]?\s?E|[-~])(?<last>\d{1,4})(?!\d|[ip]\b))?"#)
    private static let counted = [
        #"^(?<show>.+?)[\s-]+(?<season>\d{1,2})x(?<number>\d{2,3})\b"#,
        #"^(?<show>.*?)[\s\[-]*第\s*"# + digits + #"\s*[话話集回]"#,
        #"^(?<show>.*?\S)\s+-\s+(?:EP?\s?|#)?"# + digits + #"(?=\s*(?:[\[【(]|-\s|$))"#,
        #"^(?<show>.*?)\s*[\[【](?:EP?\s?|#)?"# + digits + #"[\]】]"#,
        #"^(?<show>.*?)[\s-]*\b(?:EP\.?\s?|E)"# + digits + #"(?=[\s\]\[]|$)"#,
        #"^(?<show>.+?)\s+#"# + digits + #"(?=\s|$)"#,
    ].map { Pattern($0) }
    private static let bareNumber = Pattern(#"^(?<show>.+?)\s+(?<number>\d{2,3})(?:v\d)?$"#)
    private static let leading = Pattern(
        #"^(?<mark>EP?\s?|#)?(?<number>\d{1,3}(?:\.\d)?)(?<version>\s?v\d)?(?:[-~](?<last>\d{1,3}))?(?:\s*(?:END|FIN|完))?(?<rest>[\s\[【(、].*)?$"#)
    private static let dashNumber = Pattern(#"^-\s*(?:EP?\s?|#)?\d{1,4}(?:\.\d)?(?:v\d)?(?:[-~]\d+)?(?=\s|$)"#)
    private static let fraction = Pattern(#"^\d{1,3}\.\d(?:v\d)?$"#)
    private static let special = Pattern(#"^(?<show>.*?)[\s\[-]+(?<mark>OVA|OAD|SP|特别篇|特別篇|番外篇?)\s?-?\s?(?<number>\d{1,2})?(?=$|[\s\]])"#,
                                         ignoringCase: false)
    fileprivate static let specialTail = Pattern(#"^(?<show>.+?)[\s-]+(?:OVA|OAD|SP|Specials?|特别篇|特別篇|番外篇?)$"#)
    private static let tagged = Pattern(#"[\[【]"# + digits + #"[\]】]"#)

    fileprivate static let seasons = [
        #"第\s*"# + count + #"\s*(?:季|期|部(?!分))"#,
        #"\bSeason\s*(?<number>\d{1,2})\b"#,
        #"\b(?<number>\d{1,2})(?:st|nd|rd|th)\s+Season\b"#,
        #"(?:^|(?<=\s))S(?<number>\d{1,2})(?=\s|$)"#,
        #"(?<number>[ⅡⅢⅣⅤⅥ])"#,
    ].map { Pattern($0) } + [Pattern(#"(?<=\s)(?<number>II|III|IV|VI)(?=\s|:|$)"#, ignoringCase: false)]
    fileprivate static let parts = [
        #"第\s*"# + count + #"\s*(?:部分|クール)"#,
        #"\b(?:Part|Cour)\s*(?<number>\d|II|III|IV)\b"#,
        #"\b(?<number>\d)(?:st|nd|rd|th)\s+(?:Part|Cour)\b"#,
        #"(?<=\s)(?:后半|後半)(?=\s|$)"#,
    ].map { Pattern($0) }
    fileprivate static let severalSeasons = Pattern(
        #"\bS(?:eason\s*)?\d{1,2}\s*[-+~&]\s*S?\d{1,2}\b|第\s*[\d一二三四五六七八九十]+\s*[-+~至]\s*第?[\d一二三四五六七八九十]+\s*季|\bSeasons\s*\d.*$|全\s*[\d一二三四五六七八九十]+\s*季"#)
    /// Only in brackets: "Wonder Woman 1984" keeps its number.
    fileprivate static let year = Pattern(#"(?<=\S)\s*[(（](?<year>19\d\d|20[0-3]\d)[)）]"#)
    /// Right before the tags or the S01E02 it is a year without them too.
    private static let lastYear = Pattern(#"(?<=\S)\s+(?<year>19\d\d|20[0-3]\d)$"#)
    fileprivate static let slash = Pattern(#"\s+[/|]\s+|[／｜]|\s_\s"#)
    fileprivate static let twoScripts = Pattern(#"^(?<first>[^\p{Latin}]*\p{Han}[^\p{Latin}]*)\s+(?<second>\p{Latin}[\p{Latin}\p{P}\p{N}\s]{3,})$"#)
    fileprivate static let brackets = Pattern(#"[\[【][^\]】]*[\]】]"#)
    fileprivate static let emptyBrackets = Pattern(#"[(（]\s*[)）]"#)
    private static let underscores = Pattern(#"[._]"#)
    private static let stars = Pattern(#"★[^★]*★"#)
    private static let group = Pattern(#"^\s*[\[【](?!\d{1,3}(?:v\d)?[\]】])[^\]】]+[\]】]\s*(?=\S)"#)
    private static let site = Pattern(#"^\s*[\[【][^\]】]*(?:www\.|https?:|\.(?:com|net|org|cc|tv|me|co|cn|xyz|top|vip|info)\b|电影|電影|剧集|劇集|影视|影視|美剧|韩剧|日剧|高清|网\s*[\]】])"#)
    private static let animeCount = Pattern(
        #"\s-\s+(?:S\d{1,2}\s?E|EP?\s?|#)?\d{1,4}(?:\.\d)?(?:v\d)?(?:\s?[-~]\s?\d{1,4})?(?=[\s\[【(]|$)|[\[【](?:EP?\s?|#)?(?:1[0-8]\d\d|\d{1,3})(?:\.\d)?(?:v\d)?(?:\s?[-~]\s?\d{1,4})?(?:\s*(?:END|FIN|完))?[\]】]|\d\s*[话話]|\b(?:OVA|OAD)\b"#)
    private static let seriesCount = Pattern(#"第\s*\d+\s*集|\bS\d{1,2}\s?E\d|\bEP?\s?\d"#)
    /// How much of a show there is: 「某番 全12集 合集」, 「某番 TV版+OVA」.
    fileprivate static let wholeSet = Pattern(
        #"(?<=\S)(?:[\s+&]*(?:全集|合集|全\s*\d{1,4}\s*[集话話]|完结|完結|TV(?:版|动画|動畫))|\s+TV(?=\s*[+&])|\s*[+&]\s*(?:OVA|OAD|SPs?|剧场版|劇場版|特典|特别篇|特別篇)s?)+\s*$"#)
    fileprivate static let range = Pattern(#"(?<=\S)\s+(?<first>\d{1,3})\s?[-~]\s?(?<last>\d{1,3})\s*$"#)
    /// 「0001-0100」, 「第1-26集」
    private static let numbersOnly = Pattern(#"^第?\s*(?:EP?\s?)?\d+(?:\s*[-~至]\s*(?:EP?\s?)?\d+)?\s*[集话話回]?$"#)
    /// 「02 游郭篇」
    private static let ordinal = Pattern(#"^\d{1,2}(?:\s*[-.、]\s*|\s+)(?=\D)"#)
    private static let release = Pattern(#"[\[【(\s](?:\d{3,4}[pi]\b|4K\b|UHD\b|(?:BD|HD|DVD|WEB|TV)[- ]?Rip\b|WEB[- ]?DL\b|Blu-?Ray\b|BDMV\b|HDTV\b|REMUX\b|x26[45]\b|[hx][. ]?26[45]\b|HEVC\b|AVC\b|10-?bit\b|Ma10p|AAC\b|FLAC\b|\d{3,4}x\d{3,4}\b)"#)

    private static let specialFolder = Pattern(#"^(?:Specials?|SPs?|OVAs?|OADs?|Season\s*0+|S0+|特别篇|特別篇|番外篇?)$"#)
    private static let extraFolder = Pattern(#"^(?:Extras?|Featurettes?|Trailers?|Behind the Scenes|Deleted Scenes|Interviews?|Samples?|Scans?|CDs?|Fonts?|Menus?|Bonus|NCOP.*|NCED.*|PVs?|CMs?|特典映像|映像特典)$"#)
    private static let extraFile = Pattern(#"\bNC(?:OP|ED)|[\[【](?:Menu|PV|CM|Trailer|Teaser|Preview)\s?\d*[\]】]|(?:^|[-._ ])(?:sample|trailer|teaser)\d*$|\s-\s(?:PV|CM)\s?\d*$"#)
    static let animeFolder = Pattern(#"番|动漫|動漫|动画|動畫|\banim[eé]s?\b"#)
    /// Folders that sort, and name no work.
    private static let category = Pattern(#"^(?:downloads?|下载|videos?|视频|影视|anim[eé]s?|番剧|新番|动漫|动画|动画片|TV|TV ?Shows?|series|剧集|电视剧|美剧|日剧|韩剧|movies?|films?|电影|media|媒体|complete[d]?|\d{4})$"#)
    private static let filmWord = Pattern(#"^(?:剧场版|劇場版|the movies?|movies?|films?|电影|電影)$"#)
    private static let disc = Pattern(#"^(?:(?:disc|disk|cd|dvd|bd|vol(?:ume)?)[\s._-]*\d{1,3}|第\s*[\d一二三四五六七八九十]{1,3}\s*[卷碟盘])$"#)
    private static let formats = #"\d{3,4}[pi]|\d{3,4}x\d{3,4}|[48]K|UHD|SDR|HDR(?:10)?|(?:BD|HD|DVD|WEB|TV)[- ]?Rip|WEB(?:[- ]?DL)?|Blu-?Ray|BDMV|BD|DVD|HDTV|REMUX|[xh][. ]?26[45]|HEVC|AVC|AV1|(?:8|10)-?bit|Ma10p|AAC|FLAC|mkv|mp4|chs|cht|简体|繁体|简中|繁中|简繁|内封|外挂|内嵌|字幕"#
    fileprivate static let format = Pattern(#"^(?:(?:"# + formats + #")[\s._+&-]*)+$"#)
    private static let edition = Pattern(
        #"(?<=\S)(?:[\s._+&(（-]*(?:(?<![A-Za-z0-9])(?:"# + formats + #"|TV(?:\s?Series)?|Completed?(?:\s?Series)?)(?![A-Za-z0-9])|全?系列|\d{1,2}\s?[-~]\s?\d{1,2}\s*季)[)）]*)+\s*$"#)
    fileprivate static let nameless = Pattern(
        #"^(?:(?:剧场版|劇場版|电影版?|電影版?|the movie|movies?|films?|正片|本篇|全集|合集|tv版?|tv ?series|bdmv|bd|dvd|disc|disk|vol|volume|episodes?|ep|videos?|视频|影片|main|feature|title|track|untitled)[\s._#-]*)+\d{0,4}$"#)
}

/// A regular expression that is only made once and may be used on any thread.
struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression
    private let names: [String]

    init(_ text: String, ignoringCase: Bool = true) {
        regex = try! NSRegularExpression(pattern: text, options: ignoringCase ? .caseInsensitive : [])
        names = ["show", "season", "number", "last", "mark", "version", "rest", "year", "first", "second"].filter { text.contains("(?<\($0)>") }
    }

    func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

    /// The named parts of the first match that aren't empty, nil without a match.
    func groups(_ text: String) -> [String: String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return names.reduce(into: [:]) { found, name in
            if let range = Range(match.range(withName: name), in: text), !range.isEmpty { found[name] = String(text[range]) }
        }
    }

    fileprivate func first(_ text: String) -> Range<String.Index>? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range, in: text) }
    }

    fileprivate func replace(_ text: String, _ new: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                       withTemplate: NSRegularExpression.escapedTemplate(for: new))
    }
}

private extension String {
    func replacing(_ pattern: Pattern, with new: String) -> String { pattern.replace(self, new) }
    func range(of pattern: Pattern) -> Range<String.Index>? { pattern.first(self) }
    func split(separator: Pattern) -> [Substring] {
        var parts: [Substring] = [], rest = self[...]
        while let cut = separator.first(String(rest)) {
            let text = String(rest)
            parts.append(Substring(text[..<cut.lowerBound]))
            rest = Substring(text[cut.upperBound...])
        }
        return parts + [rest]
    }
}
