import UIKit

/// The vocabulary from the strip (`CustomVocabularySettings`, the list Settings › Keyboard ›
/// Vocabulary and Settings › Dictation edit), whose words the keys never autocorrect away,
/// complete and swipe. Tapping the word you typed (the strip's left slot) adds it when Hex
/// doesn't know it, and the strip says so with an Undo. Holding it offers to add any other
/// word, or to take one of the vocabulary's out.
@MainActor
extension FullKeyboardView {
    /// What the strip says about a word and the vocabulary, in place of the words.
    enum VocabularyOffer: Equatable {
        /// A held word: the chip adds it, or takes it out.
        case add(String)
        case remove(String)
        /// A tapped word went in: the chip takes it back.
        case added(String)
        /// A tapped word didn't fit; it is kept as typed all the same.
        case full(String)
    }

    /// How long the strip says a tapped word went in, unless you type on first.
    static let vocabularyAddedDuration: TimeInterval = 6

    private var keyboardVocabulary: KeyboardVocabulary {
        KeyboardVocabulary(hasFullAccess: model.hasFullAccess)
    }

    /// Reads the list again; true when it changed.
    @discardableResult
    func syncVocabulary() -> Bool {
        let terms = keyboardVocabulary.terms()
        guard engine.autocorrect.vocabulary != terms else { return false }
        engine.autocorrect.setVocabulary(terms)
        return true
    }

    /// `word` before the cursor without a capital only the sentence's start gave it ("Kubectl"
    /// opening a message), which isn't its own.
    private func withoutSentenceCapital(_ word: String) -> String {
        guard let first = word.first, first.isUppercase, !word.dropFirst().contains(where: \.isUppercase),
              AutocorrectEngine.startsSentence(before: engine.target.documentContextBeforeInput ?? "", token: word) else { return word }
        return first.lowercased() + word.dropFirst()
    }

    // MARK: Tap

    /// `FullKeyboardEngine.addsNewWord`: `token`, a word Hex doesn't know, was tapped to keep it.
    /// Adds it; false when it couldn't. `showTappedWord` says so once the word is in the text.
    func addTappedWord(_ token: String) -> Bool {
        let word = withoutSentenceCapital(token)
        let vocabulary = keyboardVocabulary
        guard vocabulary.add(word) else {
            tappedWord = vocabulary.isFull ? .full(word) : nil
            return false
        }
        typingLog?.ui("vocabulary_tap_add")
        syncVocabulary()
        tappedWord = .added(word)
        return true
    }

    func showTappedWord() {
        guard let offer = tappedWord, let notice = vocabularyNotice(for: offer) else { return }
        tappedWord = nil
        vocabularyOffer = offer
        refreshStrip()
        UIAccessibility.post(notification: .announcement, argument: "\(notice.title), \(notice.detail)")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.vocabularyAddedDuration) { [weak self] in
            guard let self, self.vocabularyOffer == offer else { return }
            self.vocabularyOffer = nil
            self.refreshStrip()
        }
    }

    // MARK: Hold

    func offerVocabulary(_ suggestion: KeyboardSuggestion) {
        guard suggestion.kind == .keepLiteral else { return }
        let word = withoutSentenceCapital(suggestion.replacement)
        if let term = engine.autocorrect.vocabulary.first(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            guard keyboardVocabulary.canRemove(term) else { return }
            typingLog?.ui("vocabulary_offer_remove")
            vocabularyOffer = .remove(term)
        } else {
            guard engine.autocorrect.vocabularyTerm(for: word) == nil, VocabularySpelling.normalizedKey(word).count >= 2 else { return }
            typingLog?.ui("vocabulary_offer")
            vocabularyOffer = .add(word)
        }
        selectionFeedback()
        refreshStrip()
    }

    // MARK: The notice

    var vocabularyNotice: KeyboardStripNotice? {
        vocabularyOffer.flatMap(vocabularyNotice(for:))
    }

    private func vocabularyNotice(for offer: VocabularyOffer) -> KeyboardStripNotice? {
        switch offer {
        case .add(let word):
            KeyboardStripNotice(
                title: "“\(word)”",
                detail: String(localized: "Never autocorrected"),
                button: String(localized: "Add to vocabulary")
            )
        case .remove(let word):
            KeyboardStripNotice(
                title: "“\(word)”",
                detail: String(localized: "In your vocabulary"),
                button: String(localized: "Remove")
            )
        case .added(let word):
            KeyboardStripNotice(
                title: "“\(word)”",
                detail: model.hasFullAccess
                    ? String(localized: "Added to vocabulary")
                    : String(localized: "Added to this keyboard only"),
                button: String(localized: "Undo")
            )
        case .full(let word):
            KeyboardStripNotice(title: "“\(word)”", detail: String(localized: "Vocabulary is full"), button: "")
        }
    }

    /// The notice's chip.
    func takeVocabularyOffer(_ offer: VocabularyOffer) {
        switch offer {
        case .add(let word):
            typingLog?.ui("vocabulary_add")
            guard keyboardVocabulary.add(word) else {
                vocabularyOffer = keyboardVocabulary.isFull ? .full(word) : nil
                return refreshStrip()
            }
        case .remove(let word), .added(let word):
            typingLog?.ui("vocabulary_remove")
            keyboardVocabulary.remove(word)
        case .full:
            return
        }
        vocabularyOffer = nil
        syncVocabulary()
        engine.refreshSuggestions()
        refreshStrip()
    }
}
