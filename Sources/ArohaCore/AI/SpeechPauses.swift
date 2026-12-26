import Foundation

/// Speech models put two sentences into one segment now and then, so that the second is shown long before it is spoken.
/// The times of the words tell where the pause is.
enum SpeechPauses {
    struct Word {
        let letters: [Unicode.Scalar]
        let start, end: Double

        init?(_ entry: [String: Any]) {
            guard let text = entry["word"] as? String, let start = (entry["start"] as? NSNumber)?.doubleValue,
                  let end = (entry["end"] as? NSNumber)?.doubleValue, start.isFinite, end >= start else { return nil }
            letters = text.unicodeScalars.filter(SpeechPauses.isLetter)
            self.start = start; self.end = end
        }
    }

    /// Shorter ones are left alone. In recorded answers, 1.2 s took "Tom, there she is." apart.
    private static let pause = 1.5
    /// The models have no pauses: the word before or after one is stretched over it. At the end of a sentence, only this much is the word.
    private static let longestWord = 0.5

    /// A segment whose words can't be told for certain stays whole. One that was made up is left out.
    static func split(_ segments: [AIService.Segment], at words: [Word]) -> [AIService.Segment] {
        var rest = words.filter { !$0.letters.isEmpty }[...]
        return segments.flatMap { segment -> [AIService.Segment] in
            let letters = segment.text.unicodeScalars.filter(isLetter)
            var taken: [Unicode.Scalar] = [], count = 0
            while taken.count < letters.count, count < rest.count {
                taken += rest[rest.startIndex + count].letters
                count += 1
            }
            guard count > 0, taken == Array(letters) else { return [segment] }
            defer { rest = rest.dropFirst(count) }
            let own = Array(rest.prefix(count))
            return isMadeUp(segment, own) ? [] : parts(of: segment, own)
        }
    }

    /// Words that nobody says have no place in the sound: most of them last no time at all. In recorded answers these were
    /// at least three of four words in lines made up, and at most half in real ones.
    private static func isMadeUp(_ segment: AIService.Segment, _ words: [Word]) -> Bool {
        words.count >= 4 && (segment.noSpeech ?? 0) > 0.5 && words.count { $0.end - $0.start < 0.001 } * 3 >= words.count * 2
    }

    private static func parts(of segment: AIService.Segment, _ words: [Word]) -> [AIService.Segment] {
        // One word at the end is no line of its own.
        guard words.count > 2, words[0].start > segment.start - 0.1, words[words.count - 1].end < segment.end + 0.1,
              zip(words, words.dropFirst()).allSatisfy({ $0.start <= $1.start }) else { return [segment] }
        let text = Array(segment.text.unicodeScalars)
        var at = 0
        let places = words.map { word -> Range<Int> in
            var first: Int?, missing = word.letters.count
            while missing > 0 {
                if isLetter(text[at]) { first = first ?? at; missing -= 1 }
                at += 1
            }
            return (first ?? at)..<at
        }

        var found: [AIService.Segment] = [], begin = segment.start, from = 0
        func add(to: Int, end: Double) {
            var part = String.UnicodeScalarView()
            part.append(contentsOf: text[from..<to])
            found.append(.init(start: begin, end: end, text: String(part).trimmingCharacters(in: .whitespacesAndNewlines), noSpeech: segment.noSpeech))
        }
        for next in 1..<(words.count - 1) {
            let before = words[next - 1], after = words[next], gap = places[next - 1].upperBound..<places[next].lowerBound
            let isBreak = endsSentence(text, gap)
            let end = isBreak ? min(before.end, before.start + longestWord) : before.end
            let start = isBreak ? max(after.start, after.end - longestWord) : after.start
            guard start - end >= pause else { continue }
            var cut = gap.upperBound
            while cut > gap.lowerBound, isOpening(text[cut - 1]) { cut -= 1 }
            add(to: cut, end: max(end, begin + 0.1))
            (begin, from) = (start, cut)
        }
        add(to: text.count, end: segment.end)
        return found
    }

    /// A mark between the words, or a space where the script has none between words.
    private static func endsSentence(_ text: [Unicode.Scalar], _ gap: Range<Int>) -> Bool {
        let between = text[gap]
        if between.contains(where: { !$0.properties.isWhitespace && !"'’-".unicodeScalars.contains($0) }) { return true }
        return !between.isEmpty && isUnspaced(text[gap.lowerBound - 1]) && isUnspaced(text[gap.upperBound])
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isAlphabetic || scalar.properties.numericType != nil }

    private static func isOpening(_ scalar: Unicode.Scalar) -> Bool {
        [.openPunctuation, .initialPunctuation].contains(scalar.properties.generalCategory) || scalar == "¿" || scalar == "¡"
    }

    /// Thai, Lao, kana and Han.
    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        [0x0E00...0x0EFF, 0x3040...0x30FF, 0x3400...0x9FFF].contains { $0.contains(scalar.value) }
    }
}
