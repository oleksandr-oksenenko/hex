import Foundation

/// The vocabulary (`CustomVocabularySettings.terms`) as the full keyboard reads it and adds to
/// it. Without Full Access the keyboard can read Hex's list but not write the App Group, so a
/// word added there waits in the keyboard's own defaults: it works in the keyboard at once and
/// after a restart, and joins Hex's list the first time the keyboard has Full Access.
nonisolated struct KeyboardVocabulary {
    private static let waitingKey = "keyboard.vocabulary.waiting"

    let hasFullAccess: Bool
    var settings = CustomVocabularySettings()
    var ownDefaults = UserDefaults.standard

    /// The words Hex's list doesn't have yet.
    private var waiting: [String] {
        get { ownDefaults.stringArray(forKey: Self.waitingKey) ?? [] }
        nonmutating set {
            if newValue.isEmpty { ownDefaults.removeObject(forKey: Self.waitingKey) } else { ownDefaults.set(newValue, forKey: Self.waitingKey) }
        }
    }

    /// Hex's list and the waiting words, which it takes over with Full Access while they fit.
    func terms() -> [String] {
        let saved = settings.terms, waiting = waiting
        guard !waiting.isEmpty else { return saved }
        let all = CustomVocabularySettings.sanitize(saved + waiting)
        if hasFullAccess, all.count < CustomVocabularySettings.maxTermCount {
            settings.terms = all
            self.waiting = []
        }
        return all
    }

    var isFull: Bool { terms().count >= CustomVocabularySettings.maxTermCount }

    /// Adds `word` at the end; false when the list is full or spells it already.
    func add(_ word: String) -> Bool {
        let before = terms()
        let after = CustomVocabularySettings.sanitize(before + [word])
        guard after.count > before.count else { return false }
        if hasFullAccess { settings.terms = after } else { waiting += [word] }
        return true
    }

    /// Whether `remove` can take `word` out for good: without Full Access only a waiting word.
    func canRemove(_ word: String) -> Bool {
        waiting.contains(word) || (hasFullAccess && settings.terms.contains(word))
    }

    func remove(_ word: String) {
        waiting.removeAll { $0 == word }
        if hasFullAccess { settings.terms = settings.terms.filter { $0 != word } }
    }
}
