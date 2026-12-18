import Foundation

/// Settings › Keyboard › Number row on the letters page: ten slots that fill with the symbols
/// you type most (Hex UA). Only a count per symbol is kept, never the text around it. A symbol
/// keeps its slot; a new one takes the least-used slot once it has `minimumUses` and twice that
/// slot's uses, so the keys do not shuffle under your thumbs. Uses fade by half every two weeks.
struct SymbolUsage: Codable, Equatable {
    static let starting = ["!", "?", ",", ".", "-", "(", ")", ":", "\"", "@"]
    static let halfLife: TimeInterval = 14 * 24 * 60 * 60
    static let minimumUses = 3.0
    static let replaceRatio = 2.0

    private(set) var row = Self.starting
    private(set) var counts: [String: Double] = [:]
    private var stamp: Date?

    /// Whether a typed text counts: one character that is no letter, digit or space.
    static func counts(_ text: String) -> Bool {
        guard text.count == 1, let c = text.first else { return false }
        return !c.isLetter && !c.isNumber && !c.isWhitespace && !c.isNewline
    }

    /// Counts one use of `symbol`; true when the row changed.
    @discardableResult
    mutating func record(_ symbol: String, at now: Date = Date()) -> Bool {
        guard Self.counts(symbol) else { return false }
        if let stamp, now > stamp {
            let factor = pow(0.5, now.timeIntervalSince(stamp) / Self.halfLife)
            counts = counts.compactMapValues { $0 * factor >= 0.01 ? $0 * factor : nil }
        }
        stamp = now
        let uses = counts[symbol, default: 0] + 1
        counts[symbol] = uses
        // A hair of slack: uses fade between taps, so a third tap seconds later is 2.9999.
        let slack = 0.01
        guard !row.contains(symbol), uses + slack >= Self.minimumUses else { return false }
        // The least-used slot, the rightmost of a tie, so the starting row gives way from its end.
        guard let weakest = row.indices.min(by: { a, b in
            let ca = counts[row[a], default: 0], cb = counts[row[b], default: 0]
            return ca < cb || (ca == cb && a > b)
        }), uses + slack >= Self.replaceRatio * counts[row[weakest], default: 0] else { return false }
        row[weakest] = symbol
        return true
    }
}
