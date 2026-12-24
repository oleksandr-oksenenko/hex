import Foundation

/// How a Ukrainian word no dictionary has inflects ("деплой" -> "деплою", "деплоєм", …), read
/// from `uk.forms` (`scripts/build-ukrainian-forms.py`, which documents the file): the longest
/// ending of the word that the file has names the rules, each some letters off the end and others
/// on. The file is mapped read-only and searched in place, like the typing models.
nonisolated final class UkrainianWordForms: @unchecked Sendable {
    /// `LETTERS` of the script; a letter's code is its place here plus one.
    private static let letters = Array("абвгґдеєжзиіїйклмнопрстуфхцчшщьюя'")
    private static let codes = Dictionary(uniqueKeysWithValues: letters.enumerated().map { ($1, UInt64($0 + 1)) })
    private static let vowels = Set("аеєиіїоуюя")
    /// How many of a word's last letters the file looks at.
    private static let depth = 7

    private let file: NSData
    private let endings: Int
    private let setStarts, ruleStarts, endingSets, setRules, removals, additions: Int

    init?(url: URL) {
        guard let file = try? NSData(contentsOf: url, options: .alwaysMapped), file.length >= 32 else { return nil }
        let header = (0..<8).map { Int(file.bytes.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)) }
        guard header[0] == 0x4655_5848, header[1] == 1 else { return nil }  // "HXUF" v1
        let (sets, rules, entries, added) = (header[3], header[4], header[5], header[6])
        endings = header[2]
        setStarts = 32 + 8 * endings
        ruleStarts = setStarts + 4 * (sets + 1)
        endingSets = ruleStarts + 4 * (rules + 1)
        setRules = endingSets + 2 * endings
        removals = setRules + 2 * entries
        additions = removals + rules
        guard additions + added == file.length else { return nil }
        self.file = file
    }

    private func load<T: FixedWidthInteger>(_ at: Int, _ i: Int, as type: T.Type) -> T {
        file.bytes.loadUnaligned(fromByteOffset: at + i * MemoryLayout<T>.size, as: type)
    }

    private func u32(_ at: Int, _ i: Int) -> Int { Int(load(at, i, as: UInt32.self)) }
    private func u16(_ at: Int, _ i: Int) -> Int { Int(load(at, i, as: UInt16.self)) }
    private func u8(_ at: Int, _ i: Int) -> Int { Int(load(at, i, as: UInt8.self)) }

    /// The set of rules for the ending `key`, when the file has it.
    private func set(of key: UInt64) -> Int? {
        var lo = 0, hi = endings
        while lo < hi {
            let mid = (lo + hi) / 2
            if load(32, mid, as: UInt64.self) < key { lo = mid + 1 } else { hi = mid }
        }
        guard lo < endings, load(32, lo, as: UInt64.self) == key else { return nil }
        return u16(endingSets, lo)
    }

    /// The other forms of `word`, the shortest first and its capital kept; none for a word with a
    /// letter Ukrainian lacks, more than a first capital, or an ending too ambiguous to tell.
    func forms(of word: String) -> [String] {
        guard word.count >= 2, let first = word.first, !word.dropFirst().contains(where: \.isUppercase) else { return [] }
        var spelled: [Character] = []
        for c in word.lowercased() {
            let letter = TypingDecoderModel.apostrophes.contains(c) ? "'" : c
            guard Self.codes[letter] != nil else { return [] }
            spelled.append(letter)
        }
        var key: UInt64 = first.isUppercase ? 1 << 56 : 0
        var chosen: Int?
        for (i, letter) in spelled.reversed().prefix(Self.depth).enumerated() {
            key |= Self.codes[letter]! << UInt64(48 - 8 * i)
            if let set = set(of: key) { chosen = set }
        }
        guard let chosen else { return [] }
        var out: [String] = []
        for entry in u32(setStarts, chosen)..<u32(setStarts, chosen + 1) {
            let rule = u16(setRules, entry)
            let stem = word.dropLast(u8(removals, rule))
            // One letter, or none with a vowel, is no stem: the ending was read into the word.
            guard stem.count >= 2, stem.contains(where: { Self.vowels.contains(Character($0.lowercased())) }) else { continue }
            let added = (u32(ruleStarts, rule)..<u32(ruleStarts, rule + 1)).map { Self.letters[u8(additions, $0) - 1] }
            out.append(stem + String(added))
        }
        return out.sorted { ($0.count, $0) < ($1.count, $1) }
    }

    /// The keyboard's `uk.forms`, mapped once per process, as `TypingDecoderModel.bundled` finds
    /// its model; nil when the build has none.
    @MainActor static let bundled: UkrainianWordForms? = {
        var url = Bundle.main.url(forResource: "uk", withExtension: "forms")
        if url == nil, let plugins = Bundle.main.builtInPlugInsURL,
           let keyboard = Bundle(url: plugins.appendingPathComponent("HEXKeyboard.appex")) {
            url = keyboard.url(forResource: "uk", withExtension: "forms")
        }
        return url.flatMap { UkrainianWordForms(url: $0) }
    }()
}
