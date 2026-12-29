import Foundation
import ArohaCore

/// Where the film stood when a screenshot was about to be taken, see `PlayerModel.placeForScreenshot`.
public struct ScreenshotPlace: Sendable {
    let load: Int
    let seek: Int
    let position: Double?
}

/// What a screenshot says about itself, inside the PNG: the work, the episode, the place in it and public ids of the
/// work. Nothing about servers, accounts or files. Take it when the picture is taken, not when it is saved.
public struct ScreenshotMetadata: Sendable, Equatable {
    /// Of the show, for an episode. Empty when only a file name is known that may be anything.
    public let title: String
    public let season: Int?
    public let episode: Int?
    /// Seconds. nil when it isn't certain.
    public let position: Double?
    /// Of the show or film, by `idNames`.
    public let ids: [String: String]

    /// Only these, and only when they look like one. Servers also report addresses and ids of their own.
    private static let idNames = ["bangumi": #"^\d+$"#, "tmdb": #"^\d+$"#, "tvdb": #"^\d+$"#, "imdb": #"^tt\d+$"#, "anidb": #"^\d+$"#]
    static let namespace = "https://aroha.win/ns/screenshot/1.0/"

    public init(_ request: PlaybackRequest?, position: Double?, works: @autoclosure () -> WorkStore = .shared) {
        var ids: [String: String] = [:]
        if let item = request?.item {
            let isEpisode = item.kind == .episode
            title = Self.safeTitle(isEpisode ? item.seriesTitle ?? item.title : item.title)
            season = isEpisode ? item.parentIndex : nil
            episode = isEpisode ? item.index : nil
            // An episode's own ids name the episode, not the show.
            for (name, value) in (isEpisode ? item.seriesProviderIds : item.providerIds) ?? [:] { ids[name.lowercased()] = value }
            // A server gives a show one Bangumi id, but every season has its own.
            ids["bangumi"] = works().match(item)?.subject.map(String.init)
        } else {
            let name = FileTitle.recognised(Self.safeTitle(request?.title ?? ""))
            title = name?.title ?? ""
            season = name?.season
            episode = name?.episode
        }
        self.ids = ids.filter { name, value in
            Self.idNames[name].map { value.range(of: $0, options: .regularExpression) != nil } ?? false
        }
        self.position = position.flatMap { $0.isFinite ? max(($0 * 1000).rounded() / 1000, 0) : nil }
    }

    /// Empty for what is an address or a path rather than a title.
    public static func safeTitle(_ title: String) -> String {
        let text = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let isPlace = text.hasPrefix("/") || text.hasPrefix("~/") || text.contains("://") || text.contains("\\")
            || text.contains("?token=")
        return isPlace ? "" : text
    }

    // MARK: PNG

    /// Adds it to the file. The picture stays as it was, and stays there when this fails.
    @discardableResult
    func embed(in file: URL) -> Bool {
        guard let png = try? Data(contentsOf: file), let tagged = embedded(in: png) else { return false }
        return (try? tagged.write(to: file, options: .atomic)) != nil
    }

    /// The same PNG with this in it, in place of what an earlier call wrote. The picture is not encoded again. nil when
    /// `png` isn't one.
    public func embedded(in png: Data) -> Data? {
        let png = Data(png) // Offsets from 0.
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard png.starts(with: signature) else { return nil }
        let own = [Self.textChunk("XML:com.adobe.xmp", xmp)] + (title.isEmpty ? [] : [Self.textChunk("Title", title)])
        let replaced = ["XML:com.adobe.xmp", "Title"].map { Data($0.utf8) + [0] }
        var out = Data(signature)
        out.reserveCapacity(png.count + own.reduce(0) { $0 + $1.count })
        var place = signature.count
        while place + 12 <= png.count {
            let length = png[place..<place + 4].reduce(0) { $0 << 8 | Int($1) }
            let end = place + 12 + length
            guard end <= png.count else { return nil }
            let type = png[place + 4..<place + 8]
            let isOld = type.elementsEqual("iTXt".utf8) && replaced.contains { png[place + 8..<end - 4].starts(with: $0) }
            if !isOld { out.append(png[place..<end]) }
            if place == signature.count {
                guard type.elementsEqual("IHDR".utf8) else { return nil }
                own.forEach { out.append($0) }
            }
            if type.elementsEqual("IEND".utf8) { return out }
            place = end
        }
        return nil
    }

    private var xmp: String {
        var fields: [(String, String)] = []
        if !title.isEmpty { fields.append(("title", Self.escaped(title))) }
        if let season { fields.append(("season", String(season))) }
        if let episode { fields.append(("episode", String(episode))) }
        if let position { fields.append(("position", String(position))) }
        for (name, value) in ids.sorted(by: { $0.key < $1.key }) { fields.append((name, value)) }
        let own = fields.map { "<aroha:\($0.0)>\($0.1)</aroha:\($0.0)>" }.joined()
        let common = title.isEmpty ? ""
            : "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\(Self.escaped(title))</rdf:li></rdf:Alt></dc:title>"
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>\
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:aroha="\(Self.namespace)">\
        \(common)\(own)</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="r"?>
        """
    }

    private static func escaped(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0xFFFE && $0.value != 0xFFFF }))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// An uncompressed `iTXt` chunk: UTF-8, no language.
    private static func textChunk(_ keyword: String, _ text: String) -> Data {
        let content = Data(keyword.utf8) + [0, 0, 0, 0, 0] + Data(text.utf8)
        let body = Data("iTXt".utf8) + content
        return bigEndian(UInt32(content.count)) + body + bigEndian(checksum(body))
    }

    private static func bigEndian(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    /// CRC-32 as PNG wants it.
    private static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }
}
