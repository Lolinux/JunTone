import Foundation

/// Stored once per title/artist, rather than transliterating every search.
struct RomanizedSearchKey {
    let full: String
    let initials: String

    init(_ text: String) {
        let latin = (text.applyingTransform(.mandarinToLatin, reverse: false) ?? text)
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = latin.split { !$0.isLetter && !$0.isNumber }
        full = words.joined()
        initials = String(words.compactMap(\.first))
    }

    static func query(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // Preserve literal searches for punctuation, SQL syntax and Chinese text.
        guard folded.unicodeScalars.allSatisfy({
            (97...122).contains($0.value) || (48...57).contains($0.value) ||
            CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "'" || $0 == "-"
        }) else { return "" }
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }
}
