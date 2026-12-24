import Foundation

/// Hex's vocabulary list (`CustomVocabularySettings.terms`) and learned dictation spellings as
/// the keys use them: programmer slang, names and other words the dictionary doesn't know are
/// kept as typed, spelled your way ("github" -> "GitHub"), completed in the strip and read by
/// Swipe typing. In Ukrainian so are the other forms of the vocabulary's words (`VocabularyForms`).
@MainActor
extension AutocorrectEngine {
    /// The vocabulary's words (`vocabularyWords`), exactly as added and by their lowercase
    /// letters: a word is looked up several times a key, and the list may hold thousands.
    struct VocabularyIndex {
        private(set) var spellings: Set<String> = []
        private(set) var byLetters: [String: String] = [:]

        init(_ terms: [String] = []) {
            for word in AutocorrectEngine.vocabularyWords(terms) {
                spellings.insert(word)
                if byLetters[word.lowercased()] == nil { byLetters[word.lowercased()] = word }
            }
        }
    }

    /// The other forms of the vocabulary's words ("деплою", "деплоєм" for "деплой"), worked out
    /// from their endings (`UkrainianWordForms`), so some are wrong guesses. They are never stored
    /// or listed. Typed, a form stands like a word of yours; the strip offers one after every word
    /// Hex knows, and space puts one in only for a word Hex doesn't know, on a clear match
    /// (`SuggestionSearch.decide`). A form that is a word Hex knows is left out, as it needs no
    /// help and a name's form would capitalise it ("Марка", of Марко, is also a brand).
    struct VocabularyForms {
        private(set) var byLetters: [String: String] = [:]
        /// By their first two letters, which every completion asks for.
        private var byStart: [Substring: [String]] = [:]

        var isEmpty: Bool { byLetters.isEmpty }
        var all: some Collection<String> { byLetters.values }

        mutating func add(_ form: String) {
            let lower = form.lowercased()
            byLetters[lower] = form
            byStart[lower.prefix(2), default: []].append(form)
        }

        /// The shortest form that starts with `lower` and is longer.
        func completion(of lower: String) -> String? {
            byStart[lower.prefix(2)]?.filter { $0.count > lower.count && $0.lowercased().hasPrefix(lower) }.min { $0.count < $1.count }
        }
    }

    /// The words your vocabulary adds to your own: each term, and each word of a phrase.
    nonisolated static func vocabularyWords(_ terms: [String]) -> [String] {
        var words: [String] = []
        for term in terms {
            words.append(term)
            if term.contains(" ") { words += term.split(separator: " ").map(String.init) }
        }
        return words
    }

    /// `VocabularyForms` of the vocabulary's single words, in Ukrainian only.
    func makeVocabularyForms() -> VocabularyForms {
        var forms = VocabularyForms()
        guard language == .ukrainian, !vocabulary.isEmpty, let inflection = UkrainianWordForms.bundled else { return forms }
        for term in vocabulary {
            for form in inflection.forms(of: term) {
                let lower = form.lowercased()
                guard forms.byLetters[lower] == nil, vocabularyIndex.byLetters[lower] == nil, !isInWordLists(form) else { continue }
                forms.add(form)
            }
        }
        return forms
    }

    /// The vocabulary or learned-dictation word `token` spells, or the form of one, whatever its
    /// capitals; nil when it isn't one.
    func vocabularyTerm(for token: String) -> String? {
        let lower = token.lowercased()
        return vocabularyIndex.byLetters[lower]
            ?? learning.dictationWords.first { mayOffer($0) && $0.caseInsensitiveCompare(token) == .orderedSame }
            ?? vocabularyForms.byLetters[lower]
    }

    /// Whether `word` is only a form worked out from your vocabulary.
    func isVocabularyForm(_ word: String) -> Bool { vocabularyForms.byLetters[word.lowercased()] != nil }

    /// Whether `word` is in your vocabulary (or learned dictation fixes) spelled exactly so,
    /// capitals and all: it keeps them anywhere in a sentence, as you added it.
    func isVocabularySpelling(_ word: String) -> Bool {
        if vocabularyIndex.spellings.contains(word) || vocabularyForms.byLetters[word.lowercased()] == word { return true }
        return learning.dictationWords.contains(word) && mayOffer(word)
    }

    /// What space puts in for `token`, a vocabulary word: your spelling, with a capital you
    /// typed first ("github" -> "GitHub", "Kubectl" stays); nil when that is what you typed.
    static func vocabularySpelling(of token: String, as term: String) -> String? {
        let spelled = matchCase(of: token, onto: term)
        return spelled == token ? nil : spelled
    }

    /// Your vocabulary's first term that starts with `token` (two letters or more) and is
    /// longer, cased as `token` starts.
    func vocabularyCompletion(for token: String) -> String? {
        guard token.count >= 2 else { return nil }
        let lower = token.lowercased()
        func completes(_ word: String) -> Bool { word.count > token.count && word.lowercased().hasPrefix(lower) }
        let word = vocabulary.first(where: completes)
            ?? learning.dictationWords.first { completes($0) && mayOffer($0) }
        return word.map { Self.matchCase(of: token, onto: $0) }
    }
}
