import XCTest
@testable import HEX

/// Tapping a word Hex doesn't know adds it to the vocabulary (`FullKeyboardView+Vocabulary`),
/// and a Ukrainian word counts in its other forms (`UkrainianWordForms`).
@MainActor
final class VocabularyTapTests: XCTestCase {
    private var savedTerms: [String] = []
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        savedTerms = CustomVocabularySettings().terms
        CustomVocabularySettings().terms = []
        suite = "VocabularyTapTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws {
        CustomVocabularySettings().terms = savedTerms
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Tap to add

    private func keyboard(_ text: String, _ language: KeyboardLanguage = .ukrainian, fullAccess: Bool = true) -> (FullKeyboardView, FixtureTextTarget) {
        let model = KeyboardViewModel()
        model.hasFullAccess = fullAccess
        let target = FixtureTextTarget(text: text)
        let view = FullKeyboardView(model: model, target: target)
        view.engine.language = language
        view.engine.configureForField()
        return (view, target)
    }

    /// What the strip does when its left slot is tapped.
    private func tapTyped(_ word: String, in view: FullKeyboardView) {
        view.engine.acceptSuggestion(KeyboardSuggestion(displayText: "“\(word)”", replacement: word, kind: .keepLiteral))
        view.showTappedWord()
    }

    func testTappingAnUnknownWordAddsItAndUndoLeavesNothingBehind() throws {
        let (view, target) = keyboard("мій вумплой")
        let autocorrect = view.engine.autocorrect
        XCTAssertTrue(autocorrect.isNewWord("вумплой"))

        tapTyped("вумплой", in: view)
        XCTAssertEqual(target.text, "мій вумплой ")
        XCTAssertEqual(CustomVocabularySettings().terms, ["вумплой"], "the list Settings shows, without its forms")
        XCTAssertEqual(view.vocabularyOffer, .added("вумплой"))
        XCTAssertEqual(view.vocabularyNotice?.button, "Undo")
        XCTAssertEqual(autocorrect.vocabularyTerm(for: "вумплой"), "вумплой")
        XCTAssertFalse(autocorrect.isNewWord("вумплой"))

        view.takeVocabularyOffer(.added("вумплой"))
        XCTAssertEqual(CustomVocabularySettings().terms, [])
        XCTAssertNil(view.vocabularyNotice)
        XCTAssertTrue(autocorrect.isNewWord("вумплой"))
        XCTAssertFalse(autocorrect.knowsAsTyped("вумплой"), "a typo taken back is corrected again")
        XCTAssertFalse(autocorrect.learnedWords.contains("вумплой"))
        XCTAssertFalse(autocorrect.suppressedInSession.contains("вумплой"))
    }

    func testTappingAKnownWordAddsNothing() {
        for (text, word, language) in [
            ("на столі", "столі", KeyboardLanguage.ukrainian), ("це Київ", "Київ", .ukrainian), ("the table", "table", .english),
        ] {
            let (view, _) = keyboard(text, language)
            tapTyped(word, in: view)
            XCTAssertEqual(CustomVocabularySettings().terms, [], word)
            XCTAssertNil(view.vocabularyNotice, word)
        }
        // A form of a word already added is known too.
        CustomVocabularySettings().terms = ["вумплой"]
        let (view, _) = keyboard("після вумплою")
        tapTyped("вумплою", in: view)
        XCTAssertEqual(CustomVocabularySettings().terms, ["вумплой"])
    }

    func testASentenceStartsCapitalIsNotAdded() {
        let (view, target) = keyboard("Вумплой")
        tapTyped("Вумплой", in: view)
        XCTAssertEqual(target.text, "Вумплой ")
        XCTAssertEqual(CustomVocabularySettings().terms, ["вумплой"])
    }

    func testTheHundredAndFirstWordStaysAndDictationKeepsTheFirstHundred() {
        let settings = CustomVocabularySettings()
        let wasEnabled = settings.isEnabled
        defer { settings.isEnabled = wasEnabled }
        settings.isEnabled = true
        let hundred = (1...100).map { "Term \($0)" }
        settings.terms = hundred
        let (view, _) = keyboard("мій вумплой")
        tapTyped("вумплой", in: view)
        XCTAssertEqual(settings.terms, hundred + ["вумплой"])
        XCTAssertEqual(settings.activeTerms, hundred)
    }

    /// Without Full Access the keyboard keeps the words itself; with it, Hex's list takes them.
    func testWordsAddedWithoutFullAccessWaitForIt() {
        let settings = CustomVocabularySettings(defaults: UserDefaults(suiteName: suite + ".group"))
        defer { UserDefaults().removePersistentDomain(forName: suite + ".group") }
        settings.terms = ["OpenCode"]
        let without = KeyboardVocabulary(hasFullAccess: false, settings: settings, ownDefaults: defaults)
        XCTAssertTrue(without.add("вумплой"))
        XCTAssertTrue(without.add("крінж"))
        XCTAssertFalse(without.add("Вумплой"), "already there")
        XCTAssertEqual(settings.terms, ["OpenCode"], "it can't write Hex's list")
        XCTAssertEqual(without.terms(), ["OpenCode", "вумплой", "крінж"])
        XCTAssertTrue(without.canRemove("крінж"))
        XCTAssertFalse(without.canRemove("OpenCode"))
        without.remove("крінж")

        let with = KeyboardVocabulary(hasFullAccess: true, settings: settings, ownDefaults: defaults)
        XCTAssertEqual(with.terms(), ["OpenCode", "вумплой"])
        XCTAssertEqual(settings.terms, ["OpenCode", "вумплой"])
        with.remove("вумплой")
        XCTAssertEqual(with.terms(), ["OpenCode"], "taken over, so removing it in Hex sticks")
    }

    // MARK: Ukrainian forms

    private func engine(_ vocabulary: [String], _ language: KeyboardLanguage = .ukrainian) throws -> AutocorrectEngine {
        let engine = AutocorrectEngine(learnedWords: LearnedWordsStore(defaults: defaults))
        engine.setLanguage(language)
        engine.decoder = TypingDecoder(model: try XCTUnwrap(TypingDecoderModel.bundled(language.rawValue)))
        engine.setVocabulary(vocabulary)
        return engine
    }

    func testAWordInflectsAsWordsWithItsEndingDo() throws {
        let inflection = try XCTUnwrap(UkrainianWordForms.bundled)
        XCTAssertTrue(Set(inflection.forms(of: "хейтер")).isSuperset(of: ["хейтера", "хейтером", "хейтери", "хейтерів"]))
        XCTAssertTrue(Set(inflection.forms(of: "крінжовий")).isSuperset(of: ["крінжова", "крінжового", "крінжових"]))
        XCTAssertTrue(Set(inflection.forms(of: "лайкати")).isSuperset(of: ["лайкаю", "лайкає", "лайкав", "лайкали"]))
        XCTAssertTrue(Set(inflection.forms(of: "нейронка")).isSuperset(of: ["нейронки", "нейронку", "нейронці"]), "к -> ц")
        XCTAssertTrue(Set(inflection.forms(of: "Оксененко")).isSuperset(of: ["Оксененка", "Оксененком"]), "a name keeps its capital")
        XCTAssertTrue(inflection.forms(of: "лінтером").contains("лінтера"), "from a form other than the basic one")
        XCTAssertEqual(inflection.forms(of: "кринжово"), [], "an adverb has none")
        for word in ["kubectl", "iPhone", "ЗСУ", "Нова Пошта", "ы", "", "й"] {
            XCTAssertEqual(inflection.forms(of: word), [], word)
        }
    }

    private func strip(_ engine: AutocorrectEngine, _ text: String) -> [String] {
        engine.suggestions(beforeInput: text, field: .text, autocorrectionType: .default, predictionModel: engine.decoder?.model).map(\.replacement)
    }

    func testFormsAreKeptAndOfferedInUkrainianOnlyAndGoWithTheirWord() throws {
        let uk = try engine(["лінтер"])
        XCTAssertTrue(uk.knowsAsTyped("лінтером"))
        XCTAssertEqual(uk.vocabularyCompletion(for: "лінт"), "лінтер", "the word before its forms")
        XCTAssertTrue(strip(uk, "Лінтера").contains("Лінтерам"))
        uk.setVocabulary([])
        XCTAssertFalse(uk.knowsAsTyped("лінтером"))
        XCTAssertFalse(strip(uk, "Лінтера").contains("Лінтерам"))

        let other = try engine(["лінтер"], .english)
        XCTAssertNil(other.vocabularyTerm(for: "лінтером"))
        other.setLanguage(.ukrainian)
        XCTAssertTrue(other.knowsAsTyped("лінтером"), "worked out again for the new language")
    }

    /// Words of each kind the owner might add, names among them.
    private static let added = [
        "вумплой", "лінтер", "домат", "крінж", "фідбек", "промпт", "повербанк", "фіча", "нейронка", "крінжовий",
        "скролити", "доматити", "лайк", "деплой", "коміт", "Марко", "Зеник", "Оксененко", "Монобанк",
    ]

    /// A form may be a wrong guess, so it never takes the place of a word Hex knows: typed on its
    /// keys, every known word one letter away from a form comes out as it does without the forms.
    func testFormsNeverReplaceAKnownWord() throws {
        let keys = try XCTUnwrap(TypingDecoder.Keys(layout: KeyboardLayout(width: 393, language: .ukrainian)))
        // A phrase's words are in the vocabulary without forms.
        let with = try engine(Self.added), without = try engine(Self.added.map { "у \($0)" })
        XCTAssertTrue(without.vocabularyForms.isEmpty)
        let letters = Array("абвгдежзийклмнопрстуфхцчшщьюяіє")
        var checked = 0
        for form in with.vocabularyForms.all.map({ $0.lowercased() }) {
            let spelled = Array(form)
            for i in spelled.indices {
                for letter in letters where letter != spelled[i] {
                    var near = spelled
                    near[i] = letter
                    let word = String(near)
                    let taps = near.compactMap { keys.centres[$0] }
                    guard taps.count == near.count, with.isInWordLists(word) else { continue }
                    checked += 1
                    func fix(_ engine: AutocorrectEngine) -> String? {
                        engine.decoderKeys = keys
                        engine.decoderTaps = taps
                        return engine.replacementOnSpace(beforeInput: "про " + word, field: .text, autocorrectionType: .default)?.replacement
                    }
                    XCTAssertEqual(fix(with), fix(without), word)
                }
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    /// A slip of a form is read as it only on a clear match, and never where Hex reads a word it
    /// knows.
    func testASlipOfAFormIsReadAsItOnlyOnAClearMatch() throws {
        let keys = try XCTUnwrap(TypingDecoder.Keys(layout: KeyboardLayout(width: 393, language: .ukrainian)))
        func fix(_ typed: String, _ engine: AutocorrectEngine) throws -> String? {
            engine.decoderKeys = keys
            engine.decoderTaps = try typed.map { try XCTUnwrap(keys.centres[$0]) }
            return engine.replacementOnSpace(beforeInput: "про " + typed, field: .text, autocorrectionType: .default)?.replacement
        }
        let with = try engine(["лінтер", "домат"]), without = try engine(["у лінтер", "у домат"])
        XCTAssertEqual(try fix("лінтерлм", with), "лінтером")
        XCTAssertEqual(try fix("домвтом", with), "доматом")
        for typed in ["лінтероа", "домату"] { XCTAssertNil(try fix(typed, with), typed) }

        var fixed = 0
        for i in 0..<6 {
            for letter in "абвгдежзийклмнопрстуфхцчшщьюяіє" {
                var near = Array("домату")
                near[i] = letter
                guard !with.isVocabularyForm(String(near)), let known = try fix(String(near), without) else { continue }
                fixed += 1
                XCTAssertEqual(try fix(String(near), with), known, String(near))
            }
        }
        XCTAssertGreaterThan(fixed, 5)
    }

    func testFormsComeAfterTheWordsHexKnowsInTheStrip() throws {
        let uk = try engine(Self.added)
        for typed in ["дон", "хей", "ком", "лай", "фід", "мар", "про", "донат", "лінт", "промпт"] {
            let offered = strip(uk, "про " + typed).dropFirst()
            let forms = offered.drop { !uk.isVocabularyForm($0) }
            XCTAssertTrue(forms.allSatisfy(uk.isVocabularyForm), "\(typed): \(offered)")
        }
    }

    /// A form reads first on its own path, but not on a known word's, and a name's keeps its capital.
    func testASwipedFormIsReadAndKeepsItsCapital() throws {
        let engine = FullKeyboardEngine(
            suggestionExecution: .immediate, target: FixtureTextTarget(),
            autocorrect: try engine(Self.added)
        )
        engine.width = 393
        engine.configureForField()
        engine.language = .ukrainian
        engine.autocorrect.setVocabulary(Self.added)
        let swipe = SwipeTyping(engine: engine, model: try XCTUnwrap(TypingDecoderModel.bundled("uk")))
        swipe.syncWords()
        func read(_ word: String) -> String? {
            let points = SwipePath.through(word, keys: engine.swipeKeys)
            return swipe.decoder.decode(points, times: points.indices.map { Double($0) * 0.01 }, keys: engine.swipeKeys, previous: "про", limit: 4).first?.text
        }
        XCTAssertEqual(read("лінтером"), "лінтером")
        XCTAssertEqual(read("оксененком"), "Оксененком")
        for word in ["донька", "команду", "комітет", "лайка", "людину"] { XCTAssertEqual(read(word), word) }
        engine.autoCapitalizes = false
        XCTAssertEqual(engine.swipeCased("Оксененком", capital: false), "Оксененком")
    }

    /// A name's form that is also an ordinary word leaves that word alone, and its capital with it.
    func testAFormThatIsAKnownWordChangesNothing() throws {
        let inflection = try XCTUnwrap(UkrainianWordForms.bundled)
        let uk = try engine(["Дарина"])
        for form in inflection.forms(of: "Дарина") where uk.isInWordLists(form) {
            XCTAssertNil(uk.vocabularyTerm(for: form), form)
        }
        XCTAssertTrue(uk.isInWordLists("Дарину"))
    }
}
