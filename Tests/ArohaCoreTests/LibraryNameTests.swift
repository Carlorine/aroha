import Foundation
import Testing
@testable import ArohaCore

private typealias Case = (path: String, title: String, season: Int?, episode: Int?, more: String)

/// `more`: the year, "part2", "anime", "film" or "special" and its label, "to2" for the last of several episodes, "≠" where
/// the path contradicts itself and "?" where a season can't be read.
private let cases: [Case] = [
    ("葬送的芙莉莲 (2023)/Season 1/葬送的芙莉莲 S01E05.mkv", "葬送的芙莉莲", 1, 5, "2023"),
    ("葬送的芙莉莲/[LoliHouse] Sousou no Frieren - 03 [WebRip 1080p HEVC-10bit AAC].mkv", "Sousou no Frieren", nil, 3, "anime"),
    ("Show/Season 2/01.mkv", "Show", 2, 1, ""),
    ("Show/Season 2/01v2.mkv", "Show", 2, 1, ""),
    ("葬送的芙莉莲/第2季/01.mkv", "葬送的芙莉莲", 2, 1, ""),
    ("葬送的芙莉莲/葬送的芙莉莲 第二季/03.mp4", "葬送的芙莉莲", 2, 3, ""),
    ("Show S1-S3/Season 3/Show S03E04.mkv", "Show", 3, 4, ""),
    ("[Group] Mob Psycho 100 II - 07 [1080p].mkv", "Mob Psycho 100", 2, 7, "anime"),
    ("[Group] Mob Psycho 100 - 07 [1080p].mkv", "Mob Psycho 100", nil, 7, "anime"),
    ("[Group] Spy x Family 2nd Season - 01 [1080p].mkv", "Spy x Family", 2, 1, "anime"),
    ("[Group] Dr. Stone S3 Part 2 - 01 [1080p].mkv", "Dr. Stone", 3, 1, "anime part2"),
    ("[Group] One Piece - 1090 [1080p].mkv", "One Piece", nil, 1090, "anime"),
    ("[Group][Oshi no Ko][03][1080p][CHS].mp4", "Oshi no Ko", nil, 3, "anime"),
    ("[Group] Show - 12.5 [1080p].mkv", "Show", nil, nil, "anime special 12.5"),
    ("[Group] Show - 05v2 [1080p].mkv", "Show", nil, 5, "anime"),
    ("[Group] Show OVA [1080p].mkv", "Show", nil, nil, "anime special OVA"),
    ("[Group] Show OVA 2 [1080p].mkv", "Show", nil, 2, "anime special OVA 2"),
    ("Show/Specials/Show S00E03.mkv", "Show", nil, 3, "special SP 3"),
    ("Show/SPs/[Group] Show - 01 [1080p].mkv", "Show", nil, 1, "anime special SP 1"),
    ("The.Last.of.Us.S01E02.1080p.WEB-DL.mkv", "The Last of Us", 1, 2, ""),
    ("One.Piece.2023.S01E02.1080p.WEB-DL.mkv", "One Piece", 1, 2, "2023"),
    ("1923/1923.S01E02.1080p.mkv", "1923", 1, 2, ""),
    ("Dune.Part.Two.2024.2160p.BluRay.x265.mkv", "Dune Part Two", nil, nil, "film 2024"),
    ("Dune (2021)/Dune (2021) 2160p.mkv", "Dune", nil, nil, "film 2021"),
    ("Blade.Runner.2049.2017.1080p.BluRay.mkv", "Blade Runner 2049", nil, nil, "film 2017"),
    ("Wonder Woman 1984.mkv", "Wonder Woman 1984", nil, nil, "film"),
    ("Ocean's 11.mkv", "Ocean's 11", nil, nil, "film"),
    ("Apollo 13 (1995).mkv", "Apollo 13", nil, nil, "film 1995"),
    ("Movies/The Godfather Part II (1974).mkv", "The Godfather Part II", nil, nil, "film 1974"),
    ("家庭录像/2024春节.mp4", "2024春节", nil, nil, "film"),
    ("繁花/繁花 第12集.mp4", "繁花", nil, 12, ""),
    ("SPY×FAMILY/SPY×FAMILY 第03话.mkv", "SPY×FAMILY", nil, 3, ""),
    ("番剧/[Group] 药屋少女的呢喃 / Kusuriya no Hitorigoto [05][1080p].mkv".replacingOccurrences(of: " / ", with: "／"),
     "药屋少女的呢喃", nil, 5, "anime"),
    ("无职转生 第二季 Part 2 (2024)/01.mkv", "无职转生", 2, 1, "2024 part2"),
    ("Show/Show 2x05.mkv", "Show", 2, 5, ""),
    ("Show S01E01-E02 1080p.mkv", "Show", 1, 1, "to2"),
    ("Show.S01E01E02.1080p.mkv", "Show", 1, 1, "to2"),
    ("[Group] Show - 01-02 [1080p].mkv", "Show", nil, 1, "anime to2"),
    ("[Group][Show][01-02][1080p].mkv", "Show", nil, 1, "anime to2"),
    ("Show 第01-02话.mkv", "Show", nil, 1, "to2"),
    ("Show S01E01 - 24 Hours.mkv", "Show", 1, 1, ""),
    ("Dr. Stone Part ii - 03.mkv", "Dr. Stone", nil, 3, "part2"),
    ("名侦探 第十二季/01.mkv", "名侦探", 12, 1, ""),
    ("名侦探 第二十季/01.mkv", "名侦探", 20, 1, ""),
    ("名侦探 第十十季/01.mkv", "名侦探", nil, 1, "?"),
    ("Show/Season 2/Show S01E03.mkv", "Show", 1, 3, "≠"),
    ("86 - 03.mkv", "86", nil, 3, ""),
    ("86/[Group] 86 - 03 [1080p].mkv", "86", nil, 3, "anime"),
    ("Show/01.mkv", "Show", nil, 1, ""),
    ("Show/05 [1080p].mkv", "Show", nil, 5, ""),
    ("Show/[05][1080p].mkv", "Show", nil, 5, ""),
    ("Show/12.5.mkv", "Show", nil, nil, "special 12.5"),
    ("Show/03 - 标题.mkv", "Show", nil, 3, ""),
    ("Show/Season 1/01 标题.mkv", "Show", 1, 1, ""),
    ("Show/Season 1/12.mkv", "Show", 1, 12, ""),
    ("007 Skyfall.mkv", "007 Skyfall", nil, nil, "film"),
    // A sequel or an arc in the folder of the show is a work of its own.
    ("鬼灭之刃 (2019)/[G] 鬼灭之刃 游郭篇 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("鬼灭之刃 (2019)/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃", nil, 1, "anime 2019"),
    ("鬼灭之刃 (2019)/鬼灭之刃 - 01.mkv", "鬼灭之刃", nil, 1, "2019"),
    ("鬼灭之刃/[G] 鬼灭之刃 游郭篇 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("鬼灭之刃/Season 1/[G] 鬼灭之刃 游郭篇 - 01.mkv", "鬼灭之刃 游郭篇", 1, 1, "anime"),
    ("鬼灭之刃/[G] 鬼灭之刃 Hashira Training Arc - 01.mkv", "鬼灭之刃 Hashira Training Arc", nil, 1, "anime"),
    ("鬼灭之刃 游郭篇/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("某番/[G] 某番 2 - 01.mkv", "某番 2", nil, 1, "anime"),
    ("Fate (2006)/[G] Fate Zero - 01.mkv", "Fate Zero", nil, 1, "anime"),
    ("Fate (2006)/[G] Fate stay night - 01.mkv", "Fate stay night", nil, 1, "anime"),
    ("Show/SPs/[G] Show Mini Theater - 01.mkv", "Show", nil, 1, "anime special SP 1"),
    ("机动战士高达/[G] 水星的魔女 - 01.mkv", "水星的魔女", nil, 1, "anime"),
    ("葬送的芙莉莲 合集/[G] 葬送的芙莉莲 - 01.mkv", "葬送的芙莉莲", nil, 1, "anime"),
    ("葬送的芙莉莲 01-28 [1080p]/[G] 葬送的芙莉莲 - 01.mkv", "葬送的芙莉莲", nil, 1, "anime"),
    ("葬送的芙莉莲 TV+SP 全28集/[G] 葬送的芙莉莲 - 01.mkv", "葬送的芙莉莲", nil, 1, "anime"),
    ("009-1/[G] 009-1 - 05.mkv", "009-1", nil, 5, "anime"),
    // An arc's folder within the show's.
    ("动漫/鬼灭之刃/游郭篇/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("鬼灭之刃 (2019)/02 游郭篇/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("鬼灭之刃系列/游郭篇/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃 游郭篇", nil, 1, "anime"),
    ("鬼灭之刃/游郭篇/Season 1/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃 游郭篇", 1, 1, "anime"),
    ("鬼灭之刃/第一季 立志篇/[G] 鬼灭之刃 - 01.mkv", "鬼灭之刃", 1, 1, "anime"),
    ("名侦探柯南/0001-0100/[G] 名侦探柯南 - 01.mkv", "名侦探柯南", nil, 1, "anime"),
    // Words for the edition, and the folder's year once more.
    ("[G] 孤山 BD/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 第二季 BD/[G] 孤山 - 01.mkv", "孤山", 2, 1, "anime"),
    ("孤山系列/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 全系列/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 TV/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 (TV)/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 TV Series/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 Complete/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 1-2季/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("孤山 简繁字幕/[G] 孤山 - 01.mkv", "孤山", nil, 1, "anime"),
    ("某番/[G] 某番 BD - 01.mkv", "某番", nil, 1, "anime"),
    ("某番/[G] 某番 TV - 01.mkv", "某番", nil, 1, "anime"),
    ("[G] 某番 TV - 01.mkv", "某番 TV", nil, 1, "anime"),
    ("Fruits Basket (2019)/[G] Fruits Basket 2019 - 01.mkv", "Fruits Basket", nil, 1, "anime 2019"),
    ("Fruits Basket (2001)/[G] Fruits Basket 2019 - 01.mkv", "Fruits Basket 2019", nil, 1, "anime"),
    // A range counts files only in a folder's name.
    ("[SubsPlease] Ranma 1-2 (2024) - 01 (1080p).mkv", "Ranma 1-2", nil, 1, "anime 2024"),
    ("Ranma 1-2 (2024)/[SubsPlease] Ranma 1-2 (2024) - 01 (1080p).mkv", "Ranma 1-2", nil, 1, "anime 2024"),
    ("某番 13-24/[G] 某番 - 13.mkv", "某番", nil, 13, "anime"),
    ("某番 01-02+SP/[G] 某番 - 01.mkv", "某番", nil, 1, "anime"),
    ("Episodes (2011)/Season 1/Episodes S01E01.mkv", "Episodes", 1, 1, "2011"),
    // Folders that say how the files are kept, but not what they are.
    ("A/TV/01.mkv", "A", nil, 1, ""),
    ("A/正片/01.mkv", "A", nil, 1, ""),
    ("A/1080p/01.mkv", "A", nil, 1, ""),
    ("A/BDMV/01.mkv", "A", nil, 1, ""),
    ("A/Season 2/BD 1080p/01 标题.mkv", "A", 2, 1, ""),
    ("A 第二季/WEB-DL/[G] A - 01.mkv", "A", 2, 1, "anime"),
    ("A/Disc 2/01.mkv", "A", nil, 1, "?"),
    ("动漫/TV/01.mkv", "", nil, 1, "anime"),
    ("TV/01.mkv", "", nil, 1, ""),
    // Films of a show.
    ("A/剧场版/01.mkv", "A", nil, 1, "special 剧场版 1"),
    ("名侦探柯南/剧场版/[G] 名侦探柯南 - 01.mkv", "名侦探柯南", nil, 1, "anime special 剧场版 1"),
    ("名侦探柯南/Movies/[G] 名侦探柯南 - 01.mkv", "名侦探柯南", nil, 1, "anime special 剧场版 1"),
    ("名侦探柯南/剧场版/名侦探柯南 贝克街的亡灵 (2002).mkv", "名侦探柯南 贝克街的亡灵", nil, nil, "film 2002"),
    ("名侦探柯南/剧场版 - 01.mkv", "名侦探柯南", nil, 1, "special 剧场版 1"),
    ("名侦探柯南/TV/[G] 名侦探柯南 - 01.mkv", "名侦探柯南", nil, 1, "anime"),
    ("Movies/[G] 某番 - 01.mkv", "某番", nil, 1, "anime"),
    // Titles that start with a number.
    ("7 Seeds/Season 2/[G] 7 Seeds - 01.mkv", "7 Seeds", 2, 1, "anime"),
    ("7 Seeds/Season 2/[G] 7 Seeds - 07.mkv", "7 Seeds", 2, 7, "anime"),
    ("86/Season 1/[SubsPlease] 86 - Eighty Six - 01 (1080p).mkv", "86 - Eighty Six", 1, 1, "anime"),
    ("86/Season 1/02 [1080p].mkv", "86", 1, 2, ""),
    ("Show/Season 1/03 Side Story #2.mkv", "Show", 1, 3, ""),
    ("Show/Season 1/03 第3话 标题.mkv", "Show", 1, 3, ""),
    // A site is no release group.
    ("【高清剧集网】孤独的美食家 第01集.mkv", "孤独的美食家", nil, 1, ""),
    ("[日菁字幕组]孤独的美食家 第01集[1080p].mkv", "孤独的美食家", nil, 1, ""),
    ("[电影天堂www.dytt89.com]流浪地球.2019.BD.1080p.mp4", "流浪地球 2019 BD", nil, nil, "film"),
    ("动漫/[G] 葬送的芙莉莲 第01集.mkv", "葬送的芙莉莲", nil, 1, "anime"),
    ("[G] 葬送的芙莉莲 第01话.mkv", "葬送的芙莉莲", nil, 1, "anime"),
    ("[G] 你的名字 [BDRip 1080p].mkv", "你的名字", nil, nil, "anime film"),
]

/// Films whose name starts with a number.
private let films: [(name: String, title: String, year: Int?)] = [
    ("12 Angry Men (1957)", "12 Angry Men", 1957), ("300 (2006)", "300", 2006), ("300", "300", nil),
    ("28 Days Later (2002)", "28 Days Later", 2002), ("3 Idiots (2009)", "3 Idiots", 2009),
    ("21.Grams.2003.1080p.BluRay", "21 Grams", 2003), ("50 First Dates", "50 First Dates", nil), ("1917 (2019)", "1917", 2019),
    ("2001 A Space Odyssey (1968)", "2001 A Space Odyssey", 1968),
]

private func more(_ name: LibraryName) -> String {
    [name.isAnime ? "anime" : nil, name.isEpisode ? nil : "film", name.isSpecial ? "special" : nil, name.year.map(String.init),
     name.part.map { "part\($0)" }, name.label, name.last.map { "to\($0)" }, name.doubt.map { $0 == .contradiction ? "≠" : "?" }].compactMap { $0 }.joined(separator: " ")
}

@Suite struct LibraryNameTests {
    @Test(arguments: cases.indices) func readsPath(_ index: Int) {
        let want = cases[index], name = LibraryName.read(want.path)
        #expect(name.title == want.title, "\(want.path)")
        #expect(name.season == want.season, "\(want.path)")
        #expect(name.episode == want.episode, "\(want.path)")
        #expect(more(name) == want.more, "\(want.path)")
    }

    /// What may be another work goes along, but not as a name of this one.
    @Test func aNameThatMayBeAnotherWorkIsKeptApart() {
        let series = LibraryName.read("机动战士高达/[G] 水星的魔女 - 01.mkv")
        #expect(series.folder == "机动战士高达" && series.alias == nil && series.others.isEmpty)
        let season = LibraryName.read("葬送的芙莉莲/Season 1/[G] Sousou no Frieren - 01.mkv")
        #expect(season.title == "葬送的芙莉莲" && season.alias == "Sousou no Frieren" && season.others.isEmpty)
        let both = LibraryName.read("[G] 葬送的芙莉莲／Sousou no Frieren - 01.mkv")
        #expect(both.title == "葬送的芙莉莲" && both.others == ["Sousou no Frieren"])
        #expect(LibraryName.read("[G] 鬼灭之刃 Hashira Training Arc - 01.mkv").others.isEmpty)
    }

    @Test func plainNumbersCountOnlyInAFolderThatCounts() {
        let show = ["Show 01.mkv", "Show 02.mkv", "Show 11.mkv"]
        #expect(episodes("Show", show) == [1, 2, 11])
        #expect(episodes("Films", ["Ocean's 11.mkv", "Ocean's 12.mkv", "Ocean's 13.mkv"]) == [nil, nil, nil])
        // Nothing but numbers, and numbers with a title behind them.
        #expect(episodes("Show", (1...12).map { "\($0).mkv" }) == Array(1...12))
        #expect(episodes("Show", ["1 起点.mkv", "2 途中.mkv", "3 终点.mkv"]) == [1, 2, 3])
        #expect(episodes("Films", ["7 Samurai.mkv", "12 Angry Men.mkv", "13 Assassins.mkv"]) == [nil, nil, nil])
        #expect(episodes("Films", ["11 Harrowhouse.mkv", "12 Angry Men.mkv", "13 Assassins.mkv"]) == [nil, nil, nil])
    }

    private func episodes(_ folder: String, _ names: [String]) -> [Int?] {
        let beside = LibraryName.Neighbours(names)
        return names.map { LibraryName.read(folder + "/" + $0, beside: beside).episode }
    }

    @Test(arguments: films.indices) func aFilmMayStartWithANumber(_ index: Int) {
        let film = films[index]
        for path in ["\(film.name).mkv", "\(film.name)/\(film.name).mkv"] {
            let name = LibraryName.read(path, beside: LibraryName.Neighbours([film.name + ".mkv"]))
            #expect(!name.isEpisode && name.title == film.title && name.year == film.year, "\(path): \(name)")
        }
    }

    @Test func extrasAreLeftOut() {
        for path in ["Show/[G] Show NCOP [1080p].mkv", "Show/[G] Show [Menu01].mkv", "Film/sample.mkv", "Film/film-sample.mkv",
                     "Film/Featurettes/Making of.mkv", "Show/[G] Show - PV 1.mkv"] {
            #expect(LibraryName.isExtra(path), "\(path)")
        }
        for path in ["The Menu (2022).mkv", "Show/SPs/[G] Show - 01.mkv", "Trailer Park Boys S01E01.mkv", "Show/Show S01E01.mkv"] {
            #expect(!LibraryName.isExtra(path), "\(path)")
        }
    }

    @Test func oneNameInManyWritings() {
        #expect(LibraryName.key("幼女戰記！") == LibraryName.key("幼女战记"))
        #expect(LibraryName.key("Ｓｐｙ x Family") == LibraryName.key("SPY X FAMILY"))
    }
}
