import Foundation

/// What the path of a video says: which work, which season, which episode. Only what is written there; nothing is looked
/// up. A name that isn't clearly an episode is a film or a single video.
struct LibraryName: Hashable, Sendable {
    /// Of the work, without season, year and tags.
    var title: String
    /// Other names of the same work in the same path, such as the folder's or the one behind a slash.
    var others: [String] = []
    /// nil: the path doesn't say.
    var season: Int?
    /// "Part 2" or 第2クール of a season. nil: not said.
    var part: Int?
    /// nil for a film, and for a special without a number.
    var episode: Int?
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

    // MARK: Reading

    /// `path`: below the source, with "/". `numbered`: titles whose plain last number is an episode, see `numberedTitles`.
    static func read(_ path: String, numbered: Set<String> = []) -> LibraryName {
        let parts = path.split(separator: "/").map(String.init)
        var name = file(parts.last ?? path, numbered: numbered)
        let folders = parts.dropLast()
        name.isAnime = name.isAnime || folders.contains { Self.animeFolder.matches($0) }

        var folder: Mark?, isInSeason = false
        for text in folders.reversed() {
            if Self.specialFolder.matches(text) {
                isInSeason = true
                if !name.isSpecial {
                    name.isSpecial = true
                    name.isEpisode = true
                    name.label = name.label ?? name.episode.map { "SP \($0)" }
                }
                continue
            }
            let mark = Mark(cleaned(text).text)
            if mark.title.isEmpty, mark.season != nil || mark.part != nil {
                isInSeason = true
                if name.season == nil, !name.isSpecial { name.season = mark.season }
                name.part = name.part ?? mark.part
                continue
            }
            folder = mark
            break
        }
        guard let folder, !folder.title.isEmpty, !Self.category.matches(folder.title) else { return name }

        let own = key(name.title), theirs = key(folder.title)
        let isSame = !own.isEmpty && !theirs.isEmpty && (own.hasPrefix(theirs) || theirs.hasPrefix(own))
        guard name.isEpisode else {
            if isSame { name.year = name.year ?? folder.year }
            return name
        }
        // A folder for one show: the file has no name of its own, or the folder is laid out as one.
        if own.isEmpty || isInSeason || folder.year != nil || isSame {
            if !own.isEmpty, own != theirs { name.others.append(name.title) }
            name.title = folder.title
            name.year = folder.year ?? name.year
        } else {
            name.others.append(folder.title)
        }
        name.others += folder.others
        if !name.isSpecial { name.season = name.season ?? folder.season }
        // The part of another season says nothing about this one.
        if name.season == folder.season { name.part = name.part ?? folder.part }
        return name
    }

    /// "Show 01", "Show 02" … "Show 12": a number without any mark is an episode only where the folder counts like that.
    /// "Ocean's 11" is a film.
    static func numberedTitles(_ names: [String]) -> Set<String> {
        Set(names.compactMap { name in
            guard let found = bareNumber.groups(cleaned(stem(name)).text), found["number"]?.hasPrefix("0") == true else { return nil }
            return found["show"].map(key)
        })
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

    private static func file(_ name: String, numbered: Set<String>) -> LibraryName {
        let stem = stem(name)
        if let found = onlyNumber.groups(stem), let number = found["number"] { return episode(number, title: "") }

        let (text, isAnime) = cleaned(stem)
        var result: LibraryName?
        if let found = seasonal.groups(text), let season = found["season"].flatMap({ Int($0) }), let number = found["number"] {
            var name = episode(number, title: bracketed(found["show"] ?? ""))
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
            for pattern in counted {
                guard let found = pattern.groups(text), let number = found["number"] else { continue }
                result = episode(number, title: found["show"] ?? "")
                break
            }
        }
        if result == nil, let found = special.groups(text) {
            var name = LibraryName(title: found["show"] ?? "", isEpisode: true, isSpecial: true)
            name.episode = found["number"].flatMap { Int($0) }
            name.label = [found["mark"], found["number"]].compactMap { $0 }.joined(separator: " ")
            result = name
        }
        if result == nil, let found = bareNumber.groups(text), let show = found["show"], let number = found["number"],
           numbered.contains(key(show)) {
            result = episode(number, title: show)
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
        } else {
            // "Part 2" and "II" are part of a film's name.
            name.title = mark.whole.isEmpty ? stem : mark.whole
        }
        return name
    }

    private static func episode(_ number: String, title: String) -> LibraryName {
        var name = LibraryName(title: title, isEpisode: true)
        if let whole = Int(number) { name.episode = whole } else {
            name.isSpecial = true
            name.label = number
        }
        return name
    }

    private static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// Without the release group and the tags. `[Group][Title][03][1080p]` keeps its title and its number.
    private static func cleaned(_ name: String) -> (text: String, isAnime: Bool) {
        var text = name.contains(" ") ? name : name.replacing(underscores, with: " ")
        text = text.replacing(stars, with: " ")
        let isAnime = group.matches(text)
        if isAnime { text = text.replacing(group, with: "") }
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
            if let number = tagged.groups(rest)?["number"], tagged.groups(text) == nil { text += " [\(number)]" }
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
        var season: Int?
        var part: Int?
        var year: Int?
        var isSpecial = false
        /// Only without the year.
        var whole: String

        init(_ text: String) {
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
                part = part ?? found["number"].map(LibraryName.number) ?? 2
                text = text.replacing(pattern, with: " ")
            }
            for pattern in LibraryName.seasons {
                guard let found = pattern.groups(text) else { continue }
                season = season ?? found["number"].map(LibraryName.number)
                text = text.replacing(pattern, with: " ")
            }
            if let found = LibraryName.specialTail.groups(text), let show = found["show"] {
                isSpecial = true
                text = show
            }
            let names = Self.tidy(text).split(separator: LibraryName.slash).map { Self.tidy(String($0)) }.filter { !$0.isEmpty }
            title = names.first ?? ""
            others = Array(names.dropFirst())
            // 「葬送的芙莉莲 Sousou no Frieren」
            if let found = LibraryName.twoScripts.groups(title), let first = found["first"], let second = found["second"] {
                others += [Self.tidy(first), Self.tidy(second)]
            }
        }

        private static func tidy(_ text: String) -> String {
            text.replacing(LibraryName.emptyBrackets, with: " ").split(separator: " ").joined(separator: " ")
                .trimmingCharacters(in: LibraryName.edges)
        }
    }

    fileprivate static func number(_ text: String) -> Int {
        if let value = Int(text) { return value }
        let signs = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
                     "Ⅱ": 2, "Ⅲ": 3, "Ⅳ": 4, "Ⅴ": 5, "Ⅵ": 6, "II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6]
        return signs[text] ?? 1
    }

    // MARK: Patterns

    private static let digits = #"(?<number>(?:1[0-8]\d\d|\d{1,3})(?:\.\d)?)(?:\s?v\d)?(?:\s*(?:END|FIN|完))?"#
    private static let count = #"(?<number>[一二三四五六七八九十]|\d{1,2})"#

    private static let seasonal = Pattern(#"^(?<show>.*?)[\s\[(-]*\bS(?<season>\d{1,2})\s?E(?<number>\d{1,4}(?:\.\d)?)(?!\d)"#)
    private static let counted = [
        #"^(?<show>.+?)[\s-]+(?<!\d)\d{1,2}x(?<number>\d{2,3})\b"#,
        #"^(?<show>.*?)[\s\[-]*第\s*"# + digits + #"\s*[话話集回]"#,
        #"^(?<show>.*?\S)\s+-\s+(?:EP?\s?|#)?"# + digits + #"(?=\s*(?:[\[【(]|-\s|$))"#,
        #"^(?<show>.*?)\s*[\[【](?:EP?\s?|#)?"# + digits + #"[\]】]"#,
        #"^(?<show>.*?)[\s-]*\b(?:EP\.?\s?|E)"# + digits + #"(?=[\s\]\[]|$)"#,
        #"^(?<show>.+?)\s+#"# + digits + #"(?=\s|$)"#,
    ].map { Pattern($0) }
    private static let bareNumber = Pattern(#"^(?<show>.+?)\s+(?<number>\d{2,3})(?:v\d)?$"#)
    private static let onlyNumber = Pattern(#"^(?:EP?\s?|#)?"# + digits + #"(?=$|\s*[-.\s\[【(]\s*\D)"#)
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
        #"\b(?:Part|Cour)\s*(?<number>\d|II|III)\b"#,
        #"\b(?<number>\d)(?:st|nd|rd|th)\s+(?:Part|Cour)\b"#,
        #"(?<=\s)(?:后半|後半)(?=\s|$)"#,
    ].map { Pattern($0) }
    fileprivate static let severalSeasons = Pattern(
        #"\bS(?:eason\s*)?\d{1,2}\s*[-+~&]\s*S?\d{1,2}\b|第\s*[\d一二三四五]\s*[-+~至]\s*[\d一二三四五]\s*季|\bSeasons\s*\d.*$|全\s*[\d一二三四五]+\s*季"#)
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
    private static let group = Pattern(#"^\s*[\[【][^\]】]+[\]】]\s*(?=\S)"#)
    private static let release = Pattern(#"[\[【(\s](?:\d{3,4}[pi]\b|4K\b|UHD\b|(?:BD|HD|DVD|WEB|TV)[- ]?Rip\b|WEB[- ]?DL\b|Blu-?Ray\b|BDMV\b|HDTV\b|REMUX\b|x26[45]\b|[hx][. ]?26[45]\b|HEVC\b|AVC\b|10-?bit\b|Ma10p|AAC\b|FLAC\b|\d{3,4}x\d{3,4}\b)"#)

    private static let specialFolder = Pattern(#"^(?:Specials?|SPs?|OVAs?|OADs?|Season\s*0+|S0+|特别篇|特別篇|番外篇?)$"#)
    private static let extraFolder = Pattern(#"^(?:Extras?|Featurettes?|Trailers?|Behind the Scenes|Deleted Scenes|Interviews?|Samples?|Scans?|CDs?|Fonts?|Menus?|Bonus|NCOP.*|NCED.*|PVs?|CMs?|特典映像|映像特典)$"#)
    private static let extraFile = Pattern(#"\bNC(?:OP|ED)|[\[【](?:Menu|PV|CM|Trailer|Teaser|Preview)\s?\d*[\]】]|(?:^|[-._ ])(?:sample|trailer|teaser)\d*$|\s-\s(?:PV|CM)\s?\d*$"#)
    private static let animeFolder = Pattern(#"番|动漫|動漫|动画|動畫|\banim[eé]s?\b"#)
    /// Folders that sort, and name no work.
    private static let category = Pattern(#"^(?:downloads?|下载|videos?|视频|影视|anim[eé]s?|番剧|新番|动漫|动画|动画片|TV|TV ?Shows?|series|剧集|电视剧|美剧|日剧|韩剧|movies?|films?|电影|media|媒体|complete[d]?|\d{4})$"#)
}

/// A regular expression that is only made once and may be used on any thread.
struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression
    private let names: [String]

    init(_ text: String, ignoringCase: Bool = true) {
        regex = try! NSRegularExpression(pattern: text, options: ignoringCase ? .caseInsensitive : [])
        names = ["show", "season", "number", "mark", "year", "first", "second"].filter { text.contains("(?<\($0)>") }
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
