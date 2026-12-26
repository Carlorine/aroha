import Foundation

/// An episode that 自动追番 is downloading, in words for the user.
public struct ShowDownload: Identifiable, Equatable, Sendable {
    /// What the module remembers about a folder "番名/Season 2", also after the show was unsubscribed.
    public struct Name: Equatable, Sendable {
        public var subject: Int
        public var title: String
        public init(subject: Int, title: String) { self.subject = subject; self.title = title }

        /// From the module's setting `folders`.
        public static func all(_ folders: [String: Any]) -> [String: Name] {
            folders.compactMapValues { value in
                guard let value = value as? [String: Any], let subject = value["subject"] as? Int else { return nil }
                return Name(subject: subject, title: value["title"] as? String ?? "")
            }
        }
    }

    public let id: String
    public var title: String
    /// nil: not known yet. ani-rss gives a file its number a moment after the download has begun.
    public var episode: Int?
    public var cover: URL?
    /// 0–1.
    public var progress: Double
    /// Bytes. nil: nobody has sent yet what is in it.
    public var size: Int64?
    public var isQueued: Bool
    /// Nothing has arrived for a while.
    public var isIdle = false

    /// "/…/番名/Season 2" → "番名/Season 2".
    static func season(of path: String) -> String {
        path.precomposedStringWithCanonicalMapping.split(separator: "/").suffix(2).joined(separator: "/")
    }

    /// What it needs of an entry of `listAni`.
    struct Subscription {
        var id: String
        var title: String
        var season: Int
        var subject: Int?
        var image: String?

        var folder: String { ShowDownload.season(of: "\(title)/Season \(season)") }

        /// "药屋少女的呢喃 (2023)", 2 → "药屋少女的呢喃 第二季".
        var name: String {
            let name = title.replacing(#/ ?\((19|20)\d{2}\)$/#, with: "")
            guard season > 1 else { return name }
            let digits = Array("零一二三四五六七八九十")
            return name + (season < digits.count ? " 第\(digits[season])季" : " 第 \(season) 季")
        }

        static func all(_ answer: Data) -> [Subscription] {
            let list = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
            return (list?["weekList"] as? [[String: Any]] ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] }.compactMap { item in
                guard let id = item["id"] as? String, let title = item["title"] as? String, let season = item["season"] as? Int else { return nil }
                let subject = (item["bgmUrl"] as? String)?.firstMatch(of: #/subject\/(\d+)/#).flatMap { Int($0.1) }
                return Subscription(id: id, title: title, season: season, subject: subject, image: item["image"] as? String)
            }
        }
    }

    /// What it needs of an entry of `torrentsInfos`.
    struct Task {
        var hash: String
        var name: String
        var folder: String
        var progress: Double
        var completed: Int64
        var size: Int64
        var isQueued: Bool

        static func unfinished(_ answer: Data) -> [Task] {
            let list = (try? JSONSerialization.jsonObject(with: answer)) as? [[String: Any]] ?? []
            return list.compactMap { item in
                guard let hash = item["hash"] as? String else { return nil }
                let percent = (item["progress"] as? NSNumber)?.doubleValue ?? 0
                guard percent < 100 else { return nil }
                return Task(hash: hash, name: item["name"] as? String ?? "",
                            folder: ShowDownload.season(of: item["savePath"] as? String ?? item["downloadDir"] as? String ?? ""),
                            progress: percent / 100, completed: (item["completed"] as? NSNumber)?.int64Value ?? 0,
                            size: (item["size"] as? NSNumber)?.int64Value ?? 0,
                            // Transmission writes 3, qBittorrent the word.
                            isQueued: item["status"] as? Int == 3 || item["state"] as? String == "queuedDL")
            }
        }
    }

    /// Those that wait come last. A file's own name is never shown.
    static func rows(_ tasks: [Task], names: [String: Name], subscriptions: [Subscription]) -> [ShowDownload] {
        let rows = tasks.map { task in
            let name = names[task.folder]
            // The user's own ani-rss may keep its files in folders of another form.
            let show = subscriptions.first { $0.folder == task.folder } ?? subscriptions.first {
                name == nil && task.name.contains("\($0.title.replacing(#/ ?\((19|20)\d{2}\)$/#, with: "")) S\(String(format: "%02d", $0.season))E")
            }
            let title = [name?.title, show?.name].compactMap { $0 }.first { !$0.isEmpty }
            // Only ani-rss's own names end like this. The number in any other can be counted differently.
            let mark = task.name.firstMatch(of: #/ S\d+E(\d+)(\.5)?( \(\d+\))?(\.[^.]+)?$/#)
            return ShowDownload(id: task.hash, title: title ?? "番剧", episode: mark.flatMap { $0.2 == nil ? Int($0.1) : nil },
                                cover: (name?.subject ?? show?.subject).flatMap(LocalShows.cover) ?? show?.image.flatMap { URL(string: $0) },
                                progress: task.progress, size: task.size > 1 ? task.size : nil, isQueued: task.isQueued)
        }
        return rows.filter { !$0.isQueued } + rows.filter(\.isQueued)
    }
}
