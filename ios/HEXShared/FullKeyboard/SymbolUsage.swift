import Foundation

/// Settings › Keyboard › Number row on the letters page: ten slots that fill with the symbols
/// you type most (Hex UA), use growing from left to right, so the most used are under the right
/// thumb. Only a count per symbol is kept, never the text around it. Typing only counts; the row
/// changes in `settle`, as the keyboard comes up, and only where use has clearly shifted, so the
/// keys do not shuffle under your thumbs. Uses fade by half every two weeks.
struct SymbolUsage: Codable, Equatable {
    static let starting = ["@", "\"", "(", ")", ":", "-", "!", "?", ",", "."]
    static let halfLife: TimeInterval = 14 * 24 * 60 * 60
    /// A symbol outside the row takes the least-used slot with this many uses, and this many
    /// times that slot's.
    static let minimumUses = 3.0
    static let replaceRatio = 2.0
    /// A symbol passes one on its right with this many times its uses, and this many more. Two
    /// symbols used equally then swap about twice a year at most; sorted by count, they would
    /// swap every week or two.
    static let passRatio = 1.5
    static let passMargin = 5.0
    /// Uses fade between taps, so a third tap seconds later is 2.9999.
    private static let slack = 0.01

    private(set) var row = Self.starting
    private(set) var counts: [String: Double] = [:]
    private var stamp: Date?
    /// Missing from rows saved while each symbol kept the slot it first took (`init(from:)`).
    private var growsRight = true

    /// Whether a typed text counts: one character that is no letter, digit or space.
    static func counts(_ text: String) -> Bool {
        guard text.count == 1, let c = text.first else { return false }
        return !c.isLetter && !c.isNumber && !c.isWhitespace && !c.isNewline
    }

    /// Counts one use of `symbol`; the row stays as it is until `settle`.
    mutating func record(_ symbol: String, at now: Date = Date()) {
        guard Self.counts(symbol) else { return }
        if let stamp, now > stamp {
            let factor = pow(0.5, now.timeIntervalSince(stamp) / Self.halfLife)
            counts = counts.compactMapValues { $0 * factor >= 0.01 ? $0 * factor : nil }
        }
        stamp = now
        counts[symbol, default: 0] += 1
    }

    /// Lets new symbols in and moves the ones whose use has clearly grown to the right; true
    /// when the row changed.
    mutating func settle() -> Bool {
        let before = row
        let newcomers = counts
            .filter { !before.contains($0.key) && $0.value + Self.slack >= Self.minimumUses }
            .sorted { ($0.value, $0.key) > ($1.value, $1.key) }
        for (symbol, uses) in newcomers {
            // The leftmost of a tie, so the starting row gives way from its least-used end.
            guard let weakest = row.indices.min(by: { self.uses(row[$0]) < self.uses(row[$1]) }),
                  uses + Self.slack >= Self.replaceRatio * self.uses(row[weakest]) else { break }
            row[weakest] = symbol
        }
        // From the right, each symbol goes just past the last one it clearly beats, so symbols
        // used about equally keep their order.
        var settled: [String] = []
        for symbol in row.reversed() {
            let passed = settled.lastIndex { clearlyBeats(symbol, $0) }
            settled.insert(symbol, at: passed.map { $0 + 1 } ?? 0)
        }
        row = settled
        return row != before
    }

    private func uses(_ symbol: String) -> Double { counts[symbol, default: 0] }

    private func clearlyBeats(_ symbol: String, _ other: String) -> Bool {
        uses(symbol) + Self.slack >= max(Self.passRatio * uses(other), uses(other) + Self.passMargin)
    }
}

extension SymbolUsage {
    /// A row saved before use grew to the right keeps its symbols and counts, sorted once by
    /// use; symbols used equally follow the starting row, others on its left.
    init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        row = try saved.decode([String].self, forKey: .row)
        counts = try saved.decode([String: Double].self, forKey: .counts)
        stamp = try saved.decodeIfPresent(Date.self, forKey: .stamp)
        guard try saved.decodeIfPresent(Bool.self, forKey: .growsRight) == nil else { return }
        let rank = { (symbol: String) in Self.starting.firstIndex(of: symbol) ?? -1 }
        row = row.sorted { (uses($0), rank($0)) < (uses($1), rank($1)) }
    }
}
