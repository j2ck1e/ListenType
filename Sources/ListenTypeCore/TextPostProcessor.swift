import Foundation

/// Deterministic, offline rule-based post-processing for raw Whisper output.
enum TextPostProcessor {
    /// Non-speech tags commonly emitted by Whisper (e.g. `[музыка]`, `(аплодисменты)`, `[BLANK_AUDIO]`).
    private static let bracketedTagPattern = try! NSRegularExpression(
        pattern: #"(?:\[[^\]]{1,40}\]|\((?:музыка|аплодисменты|смех|тишина|вздох|вздохи|кашель|шум|music|applause|laughter|silence|sighs?)\)|♪[^♪\n]{0,80}♪)"#,
        options: [.caseInsensitive]
    )

    private static let multiSpacePattern = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)
    private static let spaceBeforePunctPattern = try! NSRegularExpression(pattern: #"[ \t]+([,.;:!?])"#)
    private static let leadingPunctPattern = try! NSRegularExpression(pattern: #"^[,.;:!?]+\s*"#)

    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = bracketedTagPattern.stringByReplacingMatches(in: text, range: fullRange, withTemplate: " ")

        let r2 = NSRange(text.startIndex..<text.endIndex, in: text)
        text = spaceBeforePunctPattern.stringByReplacingMatches(in: text, range: r2, withTemplate: "$1")

        let r3 = NSRange(text.startIndex..<text.endIndex, in: text)
        text = multiSpacePattern.stringByReplacingMatches(in: text, range: r3, withTemplate: " ")

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let r4 = NSRange(text.startIndex..<text.endIndex, in: text)
        text = leadingPunctPattern.stringByReplacingMatches(in: text, range: r4, withTemplate: "")

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Capitalize the very first letter if Whisper started lowercase after stripping a tag.
        if let first = text.first, first.isLetter, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        return text
    }
}
