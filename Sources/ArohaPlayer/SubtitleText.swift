import Foundation

/// What a text subtitle says and when, without its looks.
enum SubtitleText {
    // MARK: Files

    /// nil: none of the three formats.
    static func cues(_ data: Data) -> [SubtitleCue]? {
        guard let text = decode(data)?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") else { return nil }
        if text.contains("[Events]") || text.contains("[Script Info]") { return ass(text) }
        if text.drop(while: \.isWhitespace).hasPrefix("WEBVTT") { return blocks(text, vtt) }
        return text.contains("-->") ? blocks(text, srt) : nil
    }

    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        // UTF-16 without its mark: every other byte of the ASCII in it is zero.
        let head = data.prefix(400)
        let zeros = head.enumerated().filter { $0.element == 0 }
        if zeros.count > head.count / 8 {
            let odd = zeros.filter { $0.offset % 2 == 1 }.count
            return String(data: data, encoding: odd * 2 > zeros.count ? .utf16LittleEndian : .utf16BigEndian)
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return legacy(data) ?? String(data: data, encoding: .windowsCP1252)
    }

    /// The East Asian encodings share their bytes, so nearly any text can be read as any of them. The right one is the one
    /// that gives everyday characters.
    private static func legacy(_ data: Data) -> String? {
        let candidates: [CFStringEncodings] = [.GB_18030_2000, .big5, .shiftJIS, .EUC_KR]
        var best: (text: String, score: Double)?
        for candidate in candidates {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(candidate.rawValue)))
            guard let text = String(data: data, encoding: encoding) else { continue }
            var all = 0, everyday = 0, hangul = 0
            for scalar in text.unicodeScalars where scalar.value > 0x7F {
                all += 1
                if (0x3041...0x30FA).contains(scalar.value) || common.contains(scalar) { everyday += 1 }
                if (0xAC00...0xD7A3).contains(scalar.value) { hangul += 1 }
            }
            guard all > 0 else { continue }
            // Half of the Chinese characters look like Korean syllables too, but never all of them.
            let score = candidate == .EUC_KR ? (hangul * 10 > all * 9 ? 1 : 0) : Double(everyday) / Double(all)
            if score > best?.score ?? 0 { best = (text, score) }
        }
        return best?.text
    }

    private static let common = Set("""
        的一是不了在人有我他这個个们們中来來上大为為和国國地到以说說时時要就出会會可也你对對生能而子那得于於着著下自之年过過发發后後作里裡道行所然家种種事成方多经經么麼去法学學如都同现現当當没沒\
        动動面起看定天分还還进進好小部其些主样樣理心她本前开開但因只从從想实實吗嗎吧啊呢什谁誰很让讓给給知怎，。！？、…「」：
        """.unicodeScalars)

    // MARK: SubRip and WebVTT

    /// Both are blocks with a line of times in them. Damaged files leave out the empty line, so the times decide.
    private static func blocks(_ text: String, _ clean: (String) -> String) -> [SubtitleCue] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let marks = lines.indices.compactMap { index in times(lines[index]).map { (index, $0.0, $0.1) } }
        var cues: [SubtitleCue] = []
        for (place, (index, start, end)) in marks.enumerated() {
            var body = lines[(index + 1)..<(place + 1 < marks.count ? marks[place + 1].0 : lines.count)]
            // The next block's number or name, right above its times.
            if place + 1 < marks.count, let last = body.last, !last.allSatisfy(\.isWhitespace) { body = body.dropLast() }
            // A note or a style sheet of WebVTT after the empty line.
            let own = body.drop { $0.allSatisfy(\.isWhitespace) }.prefix { !$0.allSatisfy(\.isWhitespace) }
            cues.append(SubtitleCue(start: start, end: end, text: clean(own.joined(separator: "\n"))))
        }
        return tidy(cues)
    }

    private static func times(_ line: Substring) -> (Double, Double)? {
        guard line.contains("-->"),
              let found = line.firstMatch(of: /^\s*(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.:](\d{1,3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.:](\d{1,3})/) else { return nil }
        func seconds(_ h: Substring?, _ m: Substring, _ s: Substring, _ f: Substring) -> Double {
            let hours = Double(h ?? "0") ?? 0, minutes = Double(m) ?? 0, rest = Double("\(s).\(f)") ?? 0
            return hours * 3600 + minutes * 60 + rest
        }
        return (seconds(found.1, found.2, found.3, found.4), seconds(found.5, found.6, found.7, found.8))
    }

    static func srt(_ text: String) -> String {
        plain(text.replacing(/<\/?(?i:b|i|u|s|font|c|v|lang|ruby|rt)(?:[\s.=][^>]*)?>/, with: "")
            .replacing(/\{\\[^}]*\}|\{[CcFfoPSsYy]:[^}]*\}/, with: ""))
    }

    static func vtt(_ text: String) -> String {
        var text = text.replacing(/<rt>.*?<\/rt>/, with: "").replacing(/<[^>]*>/, with: "")
        for (name, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: name, with: sign)
        }
        return plain(text)
    }

    /// No marks without a width, no empty lines.
    private static func plain(_ text: String) -> String {
        var text = text
        text.unicodeScalars.removeAll { ["\u{2060}", "\u{200B}", "\u{FEFF}", "\u{200E}", "\u{200F}"].contains($0) }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: ASS

    private static func ass(_ text: String) -> [SubtitleCue] {
        var columns = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var lines: [(kind: Substring, fields: [String: Substring])] = []
        var inEvents = false
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[") { inEvents = line.lowercased().hasPrefix("[events]"); continue }
            guard inEvents, let colon = line.firstIndex(of: ":") else { continue }
            let kind = line[..<colon], rest = line[line.index(after: colon)...]
            if kind == "Format" {
                columns = rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if kind == "Dialogue" || kind == "Comment" {
                let values = rest.split(separator: ",", maxSplits: columns.count - 1, omittingEmptySubsequences: false)
                guard values.count == columns.count else { continue }
                lines.append((kind, Dictionary(zip(columns, values)) { first, _ in first }))
            }
        }
        // Karaoke that was worked out syllable by syllable. The line it was made from is still there as a comment.
        let hasEffects = lines.contains { $0.kind == "Dialogue" && isEffect($0.fields["effect"]) }
        return tidy(lines.compactMap { kind, fields in
            let effect = fields["effect"]?.trimmingCharacters(in: .whitespaces).lowercased()
            guard kind == "Dialogue" ? !isEffect(fields["effect"]) : hasEffects && effect == "karaoke",
                  let start = fields["start"].flatMap(assTime), let end = fields["end"].flatMap(assTime) else { return nil }
            return SubtitleCue(start: start, end: end, text: assText(String(fields["text"] ?? "")))
        })
    }

    private static func isEffect(_ field: Substring?) -> Bool { field?.trimmingCharacters(in: .whitespaces).lowercased() == "fx" }

    private static func assTime(_ text: Substring) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// `ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`: how FFmpeg and Matroska hold a line. nil: an effect.
    static func assPacket(_ packet: String) -> String? {
        let fields = packet.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9, !isEffect(fields[7]) else { return nil }
        return assText(String(fields[8]))
    }

    static func assText(_ text: String) -> String {
        var out = "", isDrawing = false
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if !isDrawing { out += rest[..<open] }
            // \p1 begins a drawing, \p0 ends it. \pos and \pbo are something else.
            for mark in rest[open..<close].matches(of: /\\p(\d+)/) { isDrawing = Int(mark.1) != 0 }
            rest = rest[rest.index(after: close)...]
        }
        if !isDrawing { out += rest }
        return plain(out.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " "))
    }

    // MARK: Order

    /// By time, without empty lines. The same words in layers, or moved from picture to picture, are one line.
    static func tidy(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        let sorted = cues.filter { !$0.text.isEmpty && $0.end > $0.start }.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        var out: [SubtitleCue] = []
        var last: [String: Int] = [:]
        for cue in sorted {
            if let index = last[cue.text], cue.start <= out[index].end + 0.05 {
                out[index].end = max(out[index].end, cue.end)
            } else {
                last[cue.text] = out.count
                out.append(cue)
            }
        }
        return out
    }
}
