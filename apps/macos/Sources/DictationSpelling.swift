import Foundation

/// Context proposes a spelling. A second reading of the audio must confirm a
/// near miss before it can alter a word; the active app alone supplies no terms.
enum DictationSpelling {
    struct Review: Sendable {
        let original: String
        let spelling: String
        let startMilliseconds: Int
        let endMilliseconds: Int
    }

    private static let latin = try! NSRegularExpression(
        pattern: #"(?<![\p{Latin}\p{N}_])[A-Za-z][A-Za-z0-9]*(?:[._'’-][A-Za-z0-9]+)*(?:\+\+|#)?(?![\p{Latin}\p{N}_])"#
    )

    private static func tokens(_ text: String) -> [(word: String, range: NSRange)] {
        let source = text as NSString
        return latin.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { (source.substring(with: $0.range), $0.range) }
    }

    static func candidates(saved: [String], context: String) -> [String] {
        let nearbyText = String(context.suffix(1200))
        let source = nearbyText as NSString
        let matches = tokens(nearbyText)
        var nearby: [String] = []
        var longerWords: [String] = []
        for index in matches.indices.reversed() {
            let current = matches[index]
            guard current.word.count >= 3 else { continue }
            guard current.word.contains(where: { $0.isUppercase || $0.isNumber || $0.isPunctuation || $0.isSymbol }) else {
                if current.word.count >= 8 { longerWords.append(current.word) }
                continue
            }
            if index > 0, matches[index - 1].word.first?.isUppercase == true {
                let left = matches[index - 1]
                let between = NSRange(location: NSMaxRange(left.range), length: current.range.location - NSMaxRange(left.range))
                if between.length == 1, source.substring(with: between) == " " {
                    nearby.append(left.word + " " + current.word)
                }
            }
            nearby.append(current.word)
        }
        var result: [String] = []
        var seen = Set<String>()
        for value in saved + nearby + longerWords {
            let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 3, term.count <= 64, isTerm(term),
                  seen.insert(term.lowercased()).inserted else { continue }
            result.append(term)
            if result.count == 24 { break }
        }
        return result
    }

    private static func isTerm(_ value: String) -> Bool {
        let source = value as NSString
        let parts = tokens(value)
        guard let first = parts.first, let last = parts.last, first.range.location == 0,
              NSMaxRange(last.range) == source.length, parts.count <= 4 else { return false }
        return zip(parts, parts.dropFirst()).allSatisfy { left, right in
            let between = NSRange(location: NSMaxRange(left.range), length: right.range.location - NSMaxRange(left.range))
            return source.substring(with: between) == " "
        }
    }

    private static func occurrences(of word: String, in text: String, ignoringCase: Bool = true) -> [NSRange] {
        let spelling = NSRegularExpression.escapedPattern(for: word)
        let edge = #"[\p{Latin}\p{N}_+#]"#
        let left = "(?<!\(edge))" + #"(?<![\p{Latin}\p{N}][.-])"#
        let right = "(?!\(edge))" + #"(?![.-][\p{Latin}\p{N}])"#
        guard let regex = try? NSRegularExpression(pattern: left + spelling + right,
                                                  options: ignoringCase ? .caseInsensitive : []) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)).map(\.range)
    }

    static func review(_ transcript: OnlineASRTranscript, candidates known: [String]) -> Review? {
        guard !transcript.utterances.isEmpty, transcript.text.utf16.count <= 12_000 else { return nil }
        let repeated = candidates(saved: [], context: transcript.text).filter {
            occurrences(of: $0, in: transcript.text, ignoringCase: false).count >= 2
        }
        let candidates = candidates(saved: known + repeated, context: "")
        guard !candidates.isEmpty else { return nil }
        for utterance in transcript.utterances {
            let words = utterance.words
            for spelling in candidates {
                // Existing occurrences are already suitable as cleanup anchors. Review
                // only the words in the clip, with all text around a match kept intact.
                let expected = tokens(spelling).map { $0.word.lowercased() }
                guard !expected.isEmpty, words.count >= expected.count else { continue }
                for start in 0...(words.count - expected.count) {
                    let slice = words[start..<(start + expected.count)]
                    let actual = slice.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    guard actual.allSatisfy({ $0.count <= 64 && $0.first?.isASCII == true }),
                          isNear(actual.map { $0.lowercased() }, expected) else { continue }
                    let original = actual.joined(separator: " ")
                    guard isTerm(original),
                          occurrences(of: original, in: transcript.text).count == 1,
                          let first = slice.first, let last = slice.last,
                          first.startMilliseconds >= 0, last.endMilliseconds > first.startMilliseconds,
                          last.endMilliseconds - first.startMilliseconds <= 1300 else { continue }
                    return Review(original: original, spelling: spelling, startMilliseconds: first.startMilliseconds,
                                  endMilliseconds: last.endMilliseconds)
                }
            }
        }
        return nil
    }

    private static func isNear(_ words: [String], _ expected: [String]) -> Bool {
        let changed = zip(words, expected).filter { $0 != $1 }
        guard changed.count == 1, let (source, target) = changed.first, min(source.count, target.count) >= 4, source.first == target.first else { return false }
        let limit = words.count > 1 || min(source.count, target.count) >= 8 ? 2 : 1
        guard abs(source.count - target.count) <= limit else { return false }
        let left = Array(source), right = Array(target)
        var row = Array(0...right.count)
        for (i, a) in left.enumerated() {
            var next = [i + 1]
            for (j, b) in right.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (a == b ? 0 : 1)))
            }
            row = next
        }
        return row[right.count] <= limit
    }

    static func confirmed(_ review: Review, replay: String, in transcript: String) -> String {
        guard occurrences(of: review.spelling, in: replay).count == 1,
              occurrences(of: review.original, in: replay).isEmpty,
              let match = occurrences(of: review.original, in: transcript).first else { return transcript }
        return (transcript as NSString).replacingCharacters(in: match, with: review.spelling)
    }

    static func anchors(_ candidates: [String], in recognized: String) -> [String] {
        candidates.filter { !occurrences(of: $0, in: recognized, ignoringCase: false).isEmpty }
            .sorted { $0.count > $1.count }
    }

    static func preserving(_ candidates: [String], in text: String, recognized: String) -> String? {
        var output = text
        for term in anchors(candidates, in: recognized) {
            let matches = occurrences(of: term, in: output)
            guard !matches.isEmpty else { return nil }
            let updated = NSMutableString(string: output)
            for match in matches.reversed() { updated.replaceCharacters(in: match, with: term) }
            output = updated as String
        }
        return output
    }

    static func clip(_ review: Review, from wav: Data) -> Data? {
        guard Wav.isCanonical(wav), review.startMilliseconds >= 0,
              review.endMilliseconds > review.startMilliseconds, review.endMilliseconds <= 600_000 else { return nil }
        let bytesPerMillisecond = Int(Wav.sampleRate) * Int(Wav.channels) * Int(Wav.bitsPerSample / 8) / 1000
        let start = 44 + max(0, review.startMilliseconds - 220) * bytesPerMillisecond
        let end = min(wav.count, 44 + (review.endMilliseconds + 220) * bytesPerMillisecond)
        guard start < end, 44 + review.endMilliseconds * bytesPerMillisecond <= wav.count else { return nil }
        return Wav.wrap(pcm: wav.subdata(in: start..<end))
    }
}
