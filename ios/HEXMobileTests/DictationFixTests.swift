@testable import HEX
import XCTest

/// "Always write X instead of Y": which corrections of a dictation get the offer, and when.
@MainActor
final class DictationFixFollowerTests: XCTestCase {
    /// A text field as a keyboard sees it: the text near the cursor, read after every change.
    @MainActor
    private final class Field {
        let follower = DictationFixFollower()
        private(set) var text: [Character] = []
        private(set) var selection = 0..<0
        /// How far from the cursor the host shows text.
        var reach = Int.max
        private(set) var step = DictationFixFollower.Step.unchanged

        init(_ text: String = "") {
            self.text = Array(text)
            selection = self.text.count..<self.text.count
        }

        var string: String { String(text) }

        func dictate(_ words: String, language: String? = "en") {
            let before = String(text[..<selection.lowerBound]), after = String(text[selection.upperBound...])
            replaceSelection(with: Array(words))
            step = observe(keys: true, dictated: true)
            follower.follow(words, before: before, after: after, language: language)
        }

        /// One key at a time, as fingers do; returns what the last one led to.
        @discardableResult
        func type(_ words: String) -> DictationFixFollower.Step {
            for character in words {
                replaceSelection(with: [character])
                step = observe(keys: true)
            }
            return step
        }

        @discardableResult
        func delete(_ count: Int = 1) -> DictationFixFollower.Step {
            for _ in 0..<count {
                if selection.isEmpty { selection = max(0, selection.lowerBound - 1)..<selection.upperBound }
                replaceSelection(with: [])
                step = observe(keys: true)
            }
            return step
        }

        /// A tap in the field puts the cursor right after `words`.
        @discardableResult
        func tap(after words: String) -> DictationFixFollower.Step {
            let at = place(of: words).upperBound
            selection = at..<at
            step = observe(keys: false)
            return step
        }

        @discardableResult
        func select(_ words: String) -> DictationFixFollower.Step {
            selection = place(of: words)
            step = observe(keys: false)
            return step
        }

        /// The app changes the text itself.
        @discardableResult
        func host(sets words: String) -> DictationFixFollower.Step {
            text = Array(words)
            selection = text.count..<text.count
            step = observe(keys: false)
            return step
        }

        private func place(of words: String) -> Range<Int> {
            let range = string.range(of: words)!
            let lower = string.distance(from: string.startIndex, to: range.lowerBound)
            return lower..<(lower + words.count)
        }

        private func replaceSelection(with new: [Character]) {
            text.replaceSubrange(selection, with: new)
            let at = selection.lowerBound + new.count
            selection = at..<at
        }

        private func observe(keys: Bool, dictated: Bool = false) -> DictationFixFollower.Step {
            let shown = follower.observe(.init(
                before: String(text[..<selection.lowerBound].suffix(reach)),
                selected: String(text[selection]),
                after: String(text[selection.upperBound...].prefix(reach)),
                hasText: !text.isEmpty
            ), fromKeys: keys, dictated: dictated)
            return shown
        }
    }

    private func fix(_ written: String, _ meant: String, _ language: String? = "en") -> DictationFixOffer {
        DictationFixOffer(written: written, meant: meant, language: language)
    }

    // MARK: When

    func testTheOfferComesOnceTheCorrectedWordIsFinishedNotWhileItIsTyped() {
        let field = Field()
        field.dictate("Meet me at cloud")
        XCTAssertEqual(field.delete(5), .nothing, "a deleted word is no replacement")
        XCTAssertEqual(field.type("Claude"), .typing(fix("cloud", "Claude")), "still on the word")
        XCTAssertEqual(field.type(" "), .ready(fix("cloud", "Claude")))
        field.follower.settle(fix("cloud", "Claude"))
        XCTAssertEqual(field.type("and Sam. "), .nothing, "typing on isn't a fix")
        XCTAssertNil(field.follower.pause())
    }

    func testInTheMiddleItComesWhenTypingPausesOrTheCursorLeaves() {
        for leaves in [false, true] {
            let field = Field()
            field.dictate("Meet at cloud nine.")
            field.tap(after: "cloud")
            field.delete(5)
            XCTAssertEqual(field.type("Claude"), .typing(fix("cloud", "Claude")))
            if leaves {
                XCTAssertEqual(field.tap(after: "nine."), .ready(fix("cloud", "Claude")))
            } else {
                XCTAssertEqual(field.follower.pause(), fix("cloud", "Claude"))
            }
        }
    }

    func testDeletingBackIntoAWordWaitsForTheCursorToLeaveIt() {
        let field = Field()
        field.dictate("Send the clouds today")
        field.tap(after: "clouds")
        XCTAssertEqual(field.delete(), .nothing, "\"cloud\" may still be on its way to another word")
        XCTAssertEqual(field.tap(after: "today"), .ready(fix("clouds", "cloud")))
    }

    func testTheSecondOfTwoWordsIsWaitedFor() {
        let field = Field()
        field.dictate("Look at their car")
        field.delete(9)
        XCTAssertEqual(field.type("there "), .typing(fix("their car", "there")))
        XCTAssertEqual(field.type("cat "), .ready(fix("their car", "there cat")))
    }

    // MARK: What

    func testWordsThatLookNothingAlikeAndShortDictationsAreOffered() {
        let selected = Field("Hi Sam, ")
        selected.dictate("order the banana")
        selected.select("banana")
        selected.type("Kubernetes")
        XCTAssertEqual(selected.follower.pause(), fix("banana", "Kubernetes"))

        let short = Field()
        short.follower.isWord = { $0 != "zubov" }
        short.dictate("Sue bow")
        short.delete(7)
        short.type("Zubov")
        XCTAssertEqual(short.follower.pause(), fix("sue bow", "Zubov"), "all of it changed")
    }

    func testUkrainianWordsWithAnApostrophe() {
        let field = Field()
        field.dictate("Це моя пам ять.", language: "uk")
        field.tap(after: "пам ять")
        field.delete(6)
        field.type("амʼять")
        XCTAssertEqual(field.follower.pause(), fix("пам ять", "памʼять", "uk"))

        let whole = Field()
        whole.dictate("Маємо п'ять днів", language: "uk")
        whole.select("п'ять")
        whole.type("дев\u{2BC}ять ")
        XCTAssertEqual(whole.step, .ready(fix("п'ять", "дев\u{2BC}ять", "uk")))
        let same = Field()
        same.dictate("Маємо п'ять днів", language: "uk")
        same.select("п'ять")
        same.type("п\u{2BC}ять")
        XCTAssertNil(same.follower.pause(), "the same word with the keys' apostrophe")
    }

    func testNewWritingAddedAndDeletedWordsGetNoOffer() {
        func steps(_ dictated: String, _ edit: (Field) -> Void) -> DictationFixOffer? {
            let field = Field("Hi. ")
            field.dictate(dictated)
            edit(field)
            if case .ready(let offer) = field.step { return offer }
            return field.follower.pause()
        }
        XCTAssertNil(steps("See you soon.") { $0.type(" Bring snacks ") }, "typed after it")
        XCTAssertNil(steps("See you soon") { $0.type(" at the office ") }, "typed after it, no period")
        XCTAssertNil(steps("See you soon") { $0.tap(after: "Hi."); $0.type(" Sam ") }, "typed before it")
        XCTAssertNil(steps("See you soon") { $0.tap(after: "you"); $0.type(" very ") }, "added")
        XCTAssertNil(steps("See you very soon") { $0.tap(after: "very"); $0.delete(5); $0.tap(after: "soon") }, "deleted")
        XCTAssertNil(steps("Home by 7:30 or so") { $0.tap(after: "7"); $0.delete(); $0.type("8"); $0.tap(after: "so") }, "a number is what you meant this time")
        XCTAssertNil(steps("ask claude today") { $0.select("claude"); $0.type("Claude"); $0.tap(after: "today") }, "the same word")
        XCTAssertNil(steps("one two three four five") { $0.select("one two three four"); $0.type("a b c d"); $0.tap(after: "five") }, "four words")
    }

    func testAWordCorrectedAfterAnotherIsOfferedAlone() {
        let field = Field()
        field.dictate("Ask cloud nein today")
        field.select("cloud")
        field.type("Claude")
        XCTAssertEqual(field.tap(after: "nein"), .ready(fix("cloud", "Claude")))
        field.follower.settle(fix("cloud", "Claude"))
        field.delete(4)
        field.type("nine")
        XCTAssertEqual(field.tap(after: "today"), .ready(fix("nein", "nine")))
    }

    func testAnIgnoredOfferIsNotMadeAgain() {
        let field = Field()
        field.dictate("Ask cloud today")
        field.select("cloud")
        field.type("Claude")
        let offer = field.follower.pause()
        XCTAssertEqual(offer, fix("cloud", "Claude"))
        field.follower.settle(fix("cloud", "Claude"))
        XCTAssertEqual(field.type(" "), .nothing)
        XCTAssertEqual(field.tap(after: "today"), .unchanged)
    }

    func testANameAtTheStartOfASentenceKeepsItsCapital() {
        let field = Field()
        field.follower.isWord = { $0 != "claude" }
        field.dictate("Cloud is down. Their car too.")
        field.select("Cloud")
        field.type("Claude")
        XCTAssertEqual(field.follower.pause(), fix("cloud", "Claude"))
        field.select("Their")
        field.type("There")
        XCTAssertEqual(field.follower.pause(), fix("their", "there"))
    }

    // MARK: Finding the dictation again

    func testALateCorrectionAfterMuchTypingAndASecondDictationIsStillOffered() {
        let field = Field("Dear all,\n")
        field.dictate("we moved the cluster to cooper net is last week.")
        field.type(" It went fine, and nobody noticed anything at all until Friday evening. ")
        field.dictate("The banana is next.")
        field.type(" More on that later.")
        field.select("cooper net is")
        field.type("Kubernetes")
        XCTAssertEqual(field.tap(after: "last"), .ready(fix("cooper net is", "Kubernetes")))
        field.select("banana")
        field.type("database")
        XCTAssertEqual(field.tap(after: "later."), .ready(fix("banana", "database")))
        XCTAssertNil(field.follower.pause())
    }

    func testAHostThatShowsLittleOfTheTextIsStillFollowed() {
        let field = Field()
        field.reach = 24
        field.dictate("We moved the whole cluster to a banana last week and then went home early on Friday.")
        field.type(" Nobody noticed anything at all, which was nice.")
        XCTAssertEqual(field.tap(after: "banana"), .unchanged)
        field.delete(6)
        field.type("bandana")
        XCTAssertEqual(field.tap(after: "last week"), .ready(fix("banana", "bandana")))
    }

    func testOtherTextInTheFieldIsNeverTakenForTheDictation() {
        let field = Field("The cloud was here first, long before anything else was said. ")
        field.dictate("Ask cloud today.")
        field.select("cloud")
        field.type("clown")
        XCTAssertNil(field.follower.pause(), "typed by hand, not dictated")
        field.select("cloud")
        field.type("Claude")
        XCTAssertEqual(field.tap(after: "today"), .ready(fix("cloud", "Claude")))
    }

    func testAFieldTheAppEmptiedOrReplacedIsForgotten() {
        let sent = Field()
        sent.dictate("Ask cloud today")
        sent.host(sets: "")
        XCTAssertFalse(sent.follower.isFollowing)

        let replaced = Field()
        replaced.dictate("Ask cloud today")
        replaced.host(sets: "Something else entirely")
        replaced.delete(8)
        XCTAssertEqual(replaced.type("wholly "), .unchanged)
        XCTAssertNil(replaced.follower.pause())
    }

    func testAnUndoneDictationIsNotFollowed() {
        let field = Field()
        field.dictate("cloud")
        field.follower.didUndo()
        field.delete(5)
        XCTAssertEqual(field.type("Claude "), .unchanged)
    }

    func testSmartQuotesTheHostCurledStillMatch() {
        let field = Field()
        field.dictate("I'm sure it's the cloud again")
        field.host(sets: "I\u{2019}m sure it\u{2019}s the cloud again")
        field.select("cloud")
        field.type("crowd")
        XCTAssertEqual(field.tap(after: "again"), .ready(fix("cloud", "crowd")))
    }

    func testWhatComesAfterACorrectedLastWordIsNotPartOfTheCorrection() {
        for typed in [true, false] {
            let field = Field()
            field.dictate("Order the banana.")
            field.select("banana")
            XCTAssertEqual(field.type("grape"), .typing(fix("banana", "grape")))
            field.follower.settle(fix("banana", "grape"))
            field.tap(after: "grape.")
            // The word that was heard wrong comes again, meant this time.
            if typed { field.type(" One banana") } else { field.dictate(" One banana.") }
            field.select("the")
            XCTAssertEqual(field.type("this"), .typing(fix("the", "this")), "typed: \(typed)")
        }
    }

    func testADictationAfterAReplacedLastWordEndsTheCorrection() {
        let field = Field()
        field.dictate("order the banana")
        field.delete(6)
        field.type("grape")
        field.dictate(" now")
        XCTAssertEqual(field.step, .nothing)
        field.select("the")
        XCTAssertEqual(field.type("this"), .typing(fix("the banana", "this grape")))
    }
}

/// From the tap to the next dictation: the strip's two notices, what the journal keeps, and
/// what the pipeline writes.
@MainActor
final class DictationFixTeachingTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var settings: TypingJournalSettings!
    private var journal: TypingJournal!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-fix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "DictationFixTeachingTests-\(UUID().uuidString)"
        settings = TypingJournalSettings(defaults: UserDefaults(suiteName: suiteName)!)
        journal = TypingJournal(directory: directory, settings: settings)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func offer(_ written: String, _ meant: String, _ language: String? = "en") -> DictationFixOffer {
        DictationFixOffer(written: written, meant: meant, language: language)
    }

    /// What the app's dictation in `language` would apply, read from the file as it does.
    private func stored(_ language: String) -> [String] {
        TypingJournal.storedDictationCorrections(settings: settings, directory: directory, language: language)
            .map { "\($0.heard) → \($0.meant)" }
    }

    private func write(
        _ heard: String, _ language: String, vocabulary: [String] = [],
        cleanup: ((String) async -> String?)? = nil, refine: ((String) async -> String)? = nil
    ) async -> String {
        let pipeline = DictationPipeline(
            style: .polished, language: language, vocabulary: vocabulary,
            corrections: TypingJournal.storedDictationCorrections(settings: settings, directory: directory, language: language),
            cleanupTagger: true
        )
        return await pipeline.run(heard, cleanupOverride: cleanup, refine: refine).formatted
    }

    // MARK: The strip

    private func keyboard(_ text: String = "", access: Bool = true) -> (view: FullKeyboardView, field: FixtureTextTarget) {
        let model = KeyboardViewModel()
        model.configureFixture(
            snapshot: KeyboardSnapshot(state: .ready, heartbeat: 10_000, expiresAt: 10_900), now: 10_000, hasFullAccess: access
        )
        let field = FixtureTextTarget(text: text)
        let view = FullKeyboardView(model: model, target: field)
        view.languageOverride = .english
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 262)
        view.layoutIfNeeded()
        view.engine.autocorrect.isEnabled = false
        view.engine.journal = journal
        return (view, field)
    }

    private func dictate(_ words: String, into keyboard: (view: FullKeyboardView, field: FixtureTextTarget)) {
        let before = keyboard.field.documentContextBeforeInput ?? "", after = keyboard.field.documentContextAfterInput ?? ""
        keyboard.field.insertText(words)
        keyboard.view.didInsertDictation(words, before: before, after: after)
        keyboard.view.followDictationFixes(words, before: before, after: after, language: "en")
    }

    private func press(_ kind: KeyKind, on view: FullKeyboardView) {
        guard let key = view.engine.layout.key(kind) else { return XCTFail("no key \(kind)") }
        let at = CGPoint(x: key.frame.midX, y: key.frame.midY)
        view.engine.touchBegan(id: 1, at: at)
        view.engine.touchEnded(id: 1, at: at)
    }

    private func type(_ words: String, on view: FullKeyboardView) {
        for character in words { press(character == " " ? .space : .character(String(character)), on: view) }
    }

    func testOneTapOnTheStripTeachesAndUndoTakesItBack() async {
        let keyboard = keyboard()
        let view = keyboard.view
        dictate("Order the banana", into: keyboard)
        for _ in 0..<6 { press(.delete, on: view) }
        type("grape", on: view)
        XCTAssertNil(view.dictationFixNotice, "still typing the word")
        type(" ", on: view)
        XCTAssertEqual(view.dictationFixNotice, KeyboardStripNotice(
            title: "Always write “grape”", detail: "instead of “banana”", button: "Remember"
        ))
        XCTAssertTrue(stored("en").isEmpty, "nothing is taught without the tap")

        view.stripView.onOpenNotice?()
        XCTAssertEqual(view.dictationFixNotice, KeyboardStripNotice(
            title: "“grape” from now on", detail: "instead of “banana”", button: "Undo"
        ))
        XCTAssertEqual(stored("en"), ["banana → grape"])
        XCTAssertEqual(journal.typingLearning.dictationWords, ["grape"], "the keys know the word too")
        let next = await write("we need a banana", "en")
        XCTAssertEqual(next, "We need a grape.")

        view.stripView.onOpenNotice?()
        XCTAssertNil(view.dictationFixNotice)
        XCTAssertTrue(stored("en").isEmpty)
        let after = await write("we need a banana", "en")
        XCTAssertEqual(after, "We need a banana.")
    }

    /// Correcting a dictated word to one Hex doesn't know and tapping it does both, one notice
    /// after the other: the word joins the vocabulary first, then the fix is still there to teach.
    func testATappedNewWordIsAddedFirstThenItsFixIsOffered() {
        let saved = CustomVocabularySettings().terms
        defer { CustomVocabularySettings().terms = saved }
        CustomVocabularySettings().terms = []
        let keyboard = keyboard()
        let view = keyboard.view
        dictate("Order the banana", into: keyboard)
        for _ in 0..<6 { press(.delete, on: view) }
        type("vumploy", on: view)
        view.engine.acceptSuggestion(KeyboardSuggestion(displayText: "“vumploy”", replacement: "vumploy", kind: .keepLiteral))
        view.showTappedWord()
        XCTAssertEqual(view.vocabularyOffer, .added("vumploy"))
        XCTAssertEqual(view.dictationFixNotice?.title, "Always write “vumploy”", "waiting behind it")

        view.takeVocabularyOffer(.added("vumploy"))
        XCTAssertEqual(CustomVocabularySettings().terms, [])
        XCTAssertNil(view.vocabularyNotice)
        XCTAssertEqual(view.dictationFixNotice?.title, "Always write “vumploy”")
        view.takeDictationFixNotice()
        XCTAssertEqual(stored("en").count, 1)
    }

    func testTypingOnPutsTheOfferAwayAndTeachesNothing() {
        let keyboard = keyboard()
        dictate("Order the banana", into: keyboard)
        for _ in 0..<6 { press(.delete, on: keyboard.view) }
        type("grape ", on: keyboard.view)
        XCTAssertNotNil(keyboard.view.dictationFixNotice)
        type("n", on: keyboard.view)
        XCTAssertNil(keyboard.view.dictationFixNotice)
        XCTAssertTrue(journal.current.taughtFixes.isEmpty)
    }

    func testNoOfferWithoutFullAccessLearningOrInAFieldHexMustNotLearnFrom() {
        func offers(_ setUp: ((view: FullKeyboardView, field: FixtureTextTarget)) -> Void, access: Bool = true) -> Bool {
            let keyboard = keyboard(access: access)
            setUp(keyboard)
            dictate("Order the banana", into: keyboard)
            for _ in 0..<6 { press(.delete, on: keyboard.view) }
            type("grape ", on: keyboard.view)
            return keyboard.view.dictationFixNotice != nil
        }
        XCTAssertTrue(offers { _ in })
        XCTAssertFalse(offers({ _ in }, access: false))
        XCTAssertFalse(offers { $0.view.engine.journal = nil }, "Learn how I type is off")
        XCTAssertFalse(offers { $0.field.textContentType = .username })
        XCTAssertFalse(offers { $0.field.autocorrectionType = .no })
    }

    func testAKnownOrSwitchedOffFixIsNotOffered() {
        _ = journal.teach(offer("banana", "grape"))
        func offers() -> Bool {
            let keyboard = keyboard()
            dictate("Order the banana", into: keyboard)
            for _ in 0..<6 { press(.delete, on: keyboard.view) }
            type("grape ", on: keyboard.view)
            return keyboard.view.dictationFixNotice != nil
        }
        XCTAssertFalse(offers())
        settings.disabledDictationFixes = ["banana → grape"]
        XCTAssertFalse(offers(), "you switched it off")
    }

    // MARK: What is kept

    func testATaughtFixStaysInItsLanguageIsListedSwitchedOffAndDeleted() throws {
        _ = journal.teach(offer("бананна", "Kubernetes", "uk"))
        XCTAssertEqual(stored("uk-UA"), ["бананна → Kubernetes"])
        XCTAssertTrue(stored("en-US").isEmpty)

        let file = directory.appendingPathComponent(TypingJournal.fileName)
        let listed = try XCTUnwrap(TypingJournal.load(from: file).learnedDictationFixesByLanguage().first)
        XCTAssertTrue(listed.taught)
        settings.disabledDictationFixes = [listed.id]
        XCTAssertTrue(stored("uk").isEmpty)
        settings.disabledDictationFixes = []

        TypingJournal.delete(in: directory, settings: settings)
        XCTAssertTrue(stored("uk").isEmpty)
        XCTAssertTrue(journal.current.isEmpty)
    }

    func testLeavingTheHeardWordOnceBlocksALearnedFixButNotATaughtOne() {
        let fix = DictationEditResult(
            outcome: .edited, pairs: [DictationEditPair(kind: .substituted, heard: "cloud", inserted: "cloud", meant: "Claude")],
            wordCount: 5, changedWordCount: 1
        )
        let kept = DictationEditResult(outcome: .edited, wordCount: 5, changedWordCount: 1, keptHeard: [["the", "cloud"]])
        journal.recordDictation(fix, language: "en")
        journal.recordDictation(kept, language: "en")
        journal.recordDictation(fix, language: "en")
        journal.flush()
        XCTAssertTrue(stored("en").isEmpty)
        _ = journal.teach(offer("cloud", "Claude"))
        journal.recordDictation(kept, language: "en")
        journal.flush()
        XCTAssertEqual(stored("en"), ["cloud → Claude"])
    }

    func testTeachingOtherWordsReplacesAFixAndUndoBringsItBack() {
        _ = journal.teach(offer("cloud", "clown"))
        let second = journal.teach(offer("cloud", "Claude"))
        XCTAssertEqual(stored("en"), ["cloud → Claude"])
        journal.forget(second)
        XCTAssertEqual(stored("en"), ["cloud → clown"])
        _ = journal.teach(offer("clown", "cloud"))
        XCTAssertEqual(stored("en"), ["clown → cloud"], "never both ways round")
        _ = journal.teach(offer("сова", "Слава", "uk"))
        _ = journal.teach(offer("chef", "Shiv"))
        XCTAssertEqual(
            journal.current.learnedDictationFixesByLanguage().map(\.meant), ["Shiv", "Слава", "cloud"],
            "listed newest first, whatever the language"
        )
    }

    // MARK: What the next dictation writes

    func testAWordALaterStepWroteIsFixedToo() async {
        // Custom vocabulary spells what was heard before you see it; the correction is of that.
        let before = await write("deploy jet hub now", "en", vocabulary: ["JetHub"])
        XCTAssertEqual(before, "Deploy JetHub now.")
        _ = journal.teach(offer("JetHub", "GitHub"))
        let fixed = await write("deploy jet hub now", "en", vocabulary: ["JetHub"])
        XCTAssertEqual(fixed, "Deploy GitHub now.")
    }

    func testAWordCleanupChangedIsFixedAsYouSawIt() async {
        // Clean up what I say wrote one word for the two heard, before you saw it.
        let cleanup: (String) async -> String? = { $0.replacingOccurrences(of: "clo clout", with: "cloud") }
        let before = await write("ask clo clout about it", "en", cleanup: cleanup)
        XCTAssertEqual(before, "Ask cloud about it.")
        _ = journal.teach(offer("cloud", "Shiv"))
        let fixed = await write("ask clo clout about it", "en", cleanup: cleanup)
        XCTAssertEqual(fixed, "Ask Shiv about it.")

        // Ukrainian has no cleanup rules, but the rewrite after them can change a word too.
        let refine: (String) async -> String = { $0.replacingOccurrences(of: "кубер на тіс", with: "кубер нетіс") }
        let seen = await write("постав кубер на тіс сьогодні", "uk-UA", refine: refine)
        XCTAssertEqual(seen, "Постав кубер нетіс сьогодні.")
        _ = journal.teach(offer("кубер нетіс", "Kubernetes", "uk"))
        let taught = await write("постав кубер на тіс сьогодні", "uk-UA", refine: refine)
        XCTAssertEqual(taught, "Постав Kubernetes сьогодні.")
    }

    func testAFixWhoseWordsAreInWhatItWritesAppliesOnce() async {
        _ = journal.teach(offer("york", "New York"))
        let written = await write("we fly to york", "en")
        XCTAssertEqual(written, "We fly to New York.")
    }

    func testUkrainianFixesApplyWhicheverApostropheWasHeard() async {
        _ = journal.teach(offer("пам\u{2BC}ятка", "вказівка", "uk"))
        _ = journal.teach(offer("кубер нетіс", "Kubernetes", "uk"))
        for apostrophe in ["'", "\u{2019}", "\u{2BC}"] {
            let written = await write("моя пам\(apostrophe)ятка про кубер нетіс", "uk-UA")
            XCTAssertEqual(written, "Моя вказівка про Kubernetes.")
        }
    }
}
