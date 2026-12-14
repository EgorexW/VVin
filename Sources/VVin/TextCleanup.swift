import Foundation
import NaturalLanguage

enum TextCleanup {
    // Whisper's own annotations, like "[BLANK_AUDIO]" or "(laughs)". Only brackets that stand alone as a word,
    // so dictated code such as "foo(bar)" keeps its brackets.
    private static let removals = [
        #"<([A-Za-z][A-Za-z0-9:_-]*)[^>]*>[\s\S]*?</\1>"#,
        #"(?<!\S)\[[^\]]*\](?!\w)"#,
        #"(?<!\S)\([^)]*\)(?!\w)"#,
        #"(?<!\S)\{[^}]*\}(?!\w)"#,
    ]
    // Hyphenated fillers come first, so "mm-hmm" goes as a whole instead of leaving "-".
    private static let fillerWords = "mm-hmm|mm-mm|uh-huh|uh-uh|hmm-mm|mhm|uh|um|uhm|umm|uhh|uhhh|hmm|hm|mmm|mm|mh|ehh"
    private static let sentenceStartFiller = try! Regex(#"(^\s*|[.!?…]\s+)(?i:"# + fillerWords + #")\b[,.…]?\s*(\p{Ll})"#)
    private static let filler = #"(?i)\b(?:"# + fillerWords + #")\b[,…]?"#

    static func clean(_ raw: String) -> String {
        var text = raw
        for pattern in removals {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        // "Um, the player…" becomes "The player…", not "the player…".
        text = text.replacing(sentenceStartFiller) { match in
            String(match.output[1].substring!) + match.output[2].substring!.uppercased()
        }
        text = text.replacingOccurrences(of: filler, with: "", options: .regularExpression)
        // What a removed filler leaves behind: "Yes. . Okay", "I think, . Yes", a lone "." at the start.
        text = text.replacingOccurrences(of: #"([.!?…])\s+[.,;:]+(?=\s|$)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+([,.!?;:])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[,;:]+([.!?])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[\s,.;:!?…\-–—]+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whisper now and then starts a dictation in lowercase ("so I think…"), and a dictation almost always starts a sentence.
        // Only a fully lowercase first word is touched, so "iPhone" and "macOS" stay as they are.
        let firstWord = text.prefix { !$0.isWhitespace }
        if let first = text.first, first.isLowercase, firstWord == firstWord.lowercased() {
            text = first.uppercased() + text.dropFirst()
        }
        return paragraphs(text)
    }

    // Same rule VoiceInk uses: a new paragraph after ~50 words or four full sentences.
    private static func paragraphs(_ text: String) -> String {
        let language = NLLanguageRecognizer.dominantLanguage(for: text) ?? .english
        let sentences = NLTokenizer(unit: .sentence)
        sentences.string = text
        sentences.setLanguage(language)

        var paragraphs: [String] = []
        var current: [String] = []
        var words = 0
        var fullSentences = 0
        sentences.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return true }
            let count = wordCount(sentence, language)
            current.append(sentence)
            words += count
            if count >= 4 { fullSentences += 1 }
            if words >= 50 || fullSentences >= 4 {
                paragraphs.append(current.joined(separator: " "))
                current = []
                words = 0
                fullSentences = 0
            }
            return true
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func wordCount(_ sentence: String, _ language: NLLanguage) -> Int {
        let words = NLTokenizer(unit: .word)
        words.string = sentence
        words.setLanguage(language)
        return words.tokens(for: sentence.startIndex..<sentence.endIndex).count
    }
}
