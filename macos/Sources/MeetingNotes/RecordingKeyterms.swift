import Foundation

/// Limits of the recognition vocabulary sent with a Deepgram request (Nova-3 keyterm prompting).
enum DeepgramKeyterms {
    static let maxTerms = 50
    static let maxTermLength = 50
    static let characterBudget = 1000

    /// Collapses whitespace, drops empty and overlong terms (never cut: a clipped name would boost wrong words),
    /// removes case-insensitive duplicates (first spelling wins) and stops at the term and character limits.
    /// The input order is the priority: what comes last is cut first.
    static func normalize(_ raw: [String]) -> [String] {
        var terms: [String] = [], seen = Set<String>(), characters = 0
        for value in raw {
            let term = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let length = term.utf16.count
            guard length > 0, length <= maxTermLength, characters + length <= characterBudget,
                  seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term); characters += length
            if terms.count == maxTerms { break }
        }
        return terms
    }
}

/// The vocabulary of one recording: own name, known participants, custom vocabulary, title words.
enum RecordingKeyterms {
    static let minimumTitleWordLength = 4

    static func raw(ownerName: String, participants: [MeetingParticipant], vocabulary: [String], title: String) -> [String] {
        [ownerName] + participantNames(participants) + vocabulary + titleWords(title)
    }
    static func terms(ownerName: String, participants: [MeetingParticipant], vocabulary: [String], title: String) -> [String] {
        DeepgramKeyterms.normalize(raw(ownerName: ownerName, participants: participants, vocabulary: vocabulary, title: title))
    }
    /// "Speaker k" entries of the acoustic separation are labels, not names.
    static func participantNames(_ participants: [MeetingParticipant]) -> [String] {
        participants.filter { !($0.sourceKey ?? "").hasPrefix(Meeting.acousticSourceKeyPrefix) }
            .map(\.name).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// Changes whenever the title or the known names change; the vocabulary setting is not part of it.
    static func signature(title: String, participants: [MeetingParticipant]) -> String {
        ([title] + participantNames(participants)).joined(separator: "\u{1}")
    }

    static func titleWords(_ title: String) -> [String] {
        guard !Meeting.isPlaceholderTitle(title) else { return [] }
        return title.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "'") }).compactMap { part in
            let word = part.drop(while: { $0 == "-" || $0 == "'" }).reversed().drop(while: { $0 == "-" || $0 == "'" }).reversed()
            let text = String(word)
            guard text.utf16.count >= minimumTitleWordLength, text.contains(where: \.isLetter),
                  !stopWords.contains(text.lowercased()) else { return nil }
            return text
        }
    }

    /// One entry per line or comma-separated; trimmed, empty entries dropped, first spelling of a duplicate wins.
    static func parseVocabulary(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static let stopWords: Set<String> = [
        "about", "after", "also", "before", "from", "have", "into", "just", "like", "more", "only", "other", "over", "some",
        "than", "that", "their", "them", "then", "there", "these", "they", "this", "what", "when", "where", "which", "while",
        "will", "with", "your",
        "meeting", "call", "sync", "weekly", "daily", "monthly", "update", "updates", "review", "check", "catch", "intro",
        "follow", "discussion", "session", "team", "teams", "online", "today", "tomorrow", "next",
        "aber", "alle", "auch", "auf", "aus", "beim", "bitte", "dass", "dein", "deine", "denn", "dies", "diese", "dieser",
        "doch", "eine", "einen", "einem", "einer", "noch", "nach", "oder", "ohne", "sein", "seine", "sich", "sind", "über",
        "unser", "unsere", "unter", "viel", "vom", "von", "wegen", "weil", "wenn", "wird", "wir", "zum", "zur", "zwischen",
        "besprechung", "termin", "abstimmung", "runde", "gespräch", "treffen", "jour", "fixe", "kurz", "kurze", "kurzes",
        "wöchentlich", "wöchentliche", "täglich", "tägliche", "heute", "morgen", "nächste", "nächster",
    ]
}

/// A value replaced as a whole and read from any thread.
final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}
