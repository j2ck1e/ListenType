import Foundation

struct TinyASRWord: Decodable, Equatable {
    let text: String
    let start: Double?
    let end: Double?
    let join: Bool?
}

enum TinyASRWordParser {
    /// Parses a JSON array of word objects returned by `tinyasr_file_next`.
    static func parseWords(from json: String) -> [TinyASRWord] {
        guard let data = json.data(using: .utf8),
              let words = try? JSONDecoder().decode([TinyASRWord].self, from: data)
        else { return [] }
        return words
    }

    /// Joins words into final text, honoring TinyASR's `join` flag.
    static func joinWords(_ words: [TinyASRWord]) -> String {
        var result = ""
        for word in words {
            let token = word.text
            guard !token.isEmpty else { continue }
            let shouldJoin = word.join == true
                || result.isEmpty
                || result.hasSuffix("\n")
                || result.hasSuffix(" ")
                || token.hasPrefix("\n")
            if !shouldJoin {
                result.append(" ")
            }
            result.append(token)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
