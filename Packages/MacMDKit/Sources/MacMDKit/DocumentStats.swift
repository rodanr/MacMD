import Foundation

/// Word, character, line, paragraph and reading-time statistics for a document.
public struct DocumentStats: Hashable, Sendable {
    public static let wordsPerMinute = 230

    public let words: Int
    public let characters: Int
    public let charactersWithoutSpaces: Int
    public let lines: Int
    public let paragraphs: Int

    public init(text: String) {
        var words = 0
        (text as NSString).enumerateSubstrings(
            in: NSRange(location: 0, length: (text as NSString).length),
            options: [.byWords, .substringNotRequired]
        ) { _, _, _, _ in words += 1 }
        self.words = words
        self.characters = text.count

        var nonWhitespace = 0
        var lineCount = text.isEmpty ? 0 : 1
        var paragraphCount = 0
        var inParagraph = false
        var lineHasContent = false

        for ch in text {
            if ch.isNewline {
                lineCount += 1
                if lineHasContent {
                    if !inParagraph {
                        paragraphCount += 1
                        inParagraph = true
                    }
                    lineHasContent = false
                } else {
                    inParagraph = false
                }
            } else if !ch.isWhitespace {
                nonWhitespace += 1
                lineHasContent = true
            }
        }
        if lineHasContent && !inParagraph {
            paragraphCount += 1
        }

        self.charactersWithoutSpaces = nonWhitespace
        self.lines = lineCount
        self.paragraphs = paragraphCount
    }

    public var readingMinutes: Int {
        (words + Self.wordsPerMinute - 1) / Self.wordsPerMinute
    }
}
