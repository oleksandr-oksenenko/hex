import Foundation

// "Always write X instead of Y": the keyboard follows the dictations it inserted for as long as
// you stay in the field, and when you replace dictated words it can offer to teach the fix.
// Apart from `DictationEditTracker`, which settles once and learns by itself.

/// A fix the strip can offer: the words Hex wrote and the ones you replaced them with.
nonisolated struct DictationFixOffer: Equatable, Sendable {
    let written: String
    let meant: String
    /// The language it was dictated in (`LanguageLearning.dictationCode`).
    let language: String?
}

nonisolated extension DictationEditClassifier {
    /// Words Hex wrote that were replaced by other words, wherever they are in the dictation.
    struct Replacement: Equatable, Sendable {
        let written: String
        let meant: String
        /// The words on each side as they compare.
        let old: [String]
        let new: [String]
        /// Where the new words are, in characters from the start of the text as it is now.
        let range: Range<Int>
    }

    /// Every replacement of up to three words by up to three, however different they are and
    /// however much of the dictation changed. Added and deleted words, new writing before or
    /// after the dictation, numbers, and a change of case or apostrophe alone aren't any.
    /// `offered` are replacements already dealt with: one beside a new one is left out of it.
    /// `isWord` tells a name at a sentence's start, which keeps its capital, from a word.
    static func replacements(
        inserted: String,
        now text: String,
        offered: [Replacement] = [],
        isWord: (String) -> Bool = { _ in true }
    ) -> [Replacement] {
        let oldWords = DictationText.words(in: inserted)
        let newWords = DictationText.words(in: text)
        guard !oldWords.isEmpty, oldWords.count <= maxWords, newWords.count <= maxWords * 2 else { return [] }
        let old = oldWords.map { DictationText.matchKey($0.text) }
        let new = newWords.map { DictationText.matchKey($0.text) }
        return DictationWordDiff.hunks(old, new).compactMap { hunk in
            var hunk = withoutNewWriting(hunk, old: old, new: new)
            // Taking one off an end can bring another to it.
            for _ in offered {
                for done in offered { hunk = without(done, in: hunk, old: old, new: new) }
            }
            guard 1...maxPairWords ~= hunk.old.count, 1...maxPairWords ~= hunk.new.count else { return nil }
            let lower = newWords[hunk.new.lowerBound].range.lowerBound
            let upper = newWords[hunk.new.upperBound - 1].range.upperBound
            // Words a mark stands between ("open, code") aren't one phrase the fix could find again.
            guard let written = phrase(Array(oldWords[hunk.old]), in: inserted, plainSpaces: true),
                  let meant = phrase(Array(newWords[hunk.new]), in: text, plainSpaces: false),
                  written.contains(where: \.isLetter)
            else { return nil }
            func spelling(_ words: String, startsSentence: Bool) -> String {
                let plain = normalizedMeant(words, sentenceStart: startsSentence)
                guard plain != words, let first = DictationText.words(in: plain).first?.text else { return words }
                return isWord(first) ? plain : words
            }
            return Replacement(
                written: spelling(written, startsSentence: isSentenceStart(oldWords[hunk.old.lowerBound], in: inserted)),
                meant: spelling(meant, startsSentence: isSentenceStart(newWords[hunk.new.lowerBound], in: text)),
                old: Array(old[hunk.old]),
                new: Array(new[hunk.new]),
                range: text.distance(from: text.startIndex, to: lower)..<text.distance(from: text.startIndex, to: upper)
            )
        }
    }

    /// At the dictation's edges the words beyond the ones replaced are new writing: as many are
    /// kept as read most like the old ones, or, when nothing does, as many as there were.
    private static func withoutNewWriting(_ hunk: DictationWordDiff.Hunk, old: [String], new: [String]) -> DictationWordDiff.Hunk {
        let atEnd = hunk.old.upperBound == old.count && hunk.new.upperBound == new.count
        let atStart = hunk.old.lowerBound == 0 && hunk.new.lowerBound == 0 && !atEnd
        guard atStart || atEnd, !hunk.old.isEmpty, hunk.new.count > hunk.old.count else { return hunk }
        var keep = bestLength(old: old[hunk.old], new: new[hunk.new], fromEnd: atStart)
        let kept = atStart ? new[hunk.new].suffix(keep) : new[hunk.new].prefix(keep)
        if !isPlausibleFix(old[hunk.old].joined(), kept.joined()) { keep = hunk.old.count }
        var result = hunk
        result.new = atStart
            ? (hunk.new.upperBound - keep)..<hunk.new.upperBound
            : hunk.new.lowerBound..<(hunk.new.lowerBound + keep)
        return result
    }

    /// `hunk` without `done` at either end of it, when words are left on both sides.
    private static func without(_ done: Replacement, in hunk: DictationWordDiff.Hunk, old: [String], new: [String]) -> DictationWordDiff.Hunk {
        guard hunk.old.count > done.old.count, hunk.new.count > done.new.count else { return hunk }
        var result = hunk
        if old[hunk.old].starts(with: done.old), new[hunk.new].starts(with: done.new) {
            result.old = (hunk.old.lowerBound + done.old.count)..<hunk.old.upperBound
            result.new = (hunk.new.lowerBound + done.new.count)..<hunk.new.upperBound
        } else if old[hunk.old].suffix(done.old.count).elementsEqual(done.old),
                  new[hunk.new].suffix(done.new.count).elementsEqual(done.new) {
            result.old = hunk.old.lowerBound..<(hunk.old.upperBound - done.old.count)
            result.new = hunk.new.lowerBound..<(hunk.new.upperBound - done.new.count)
        }
        return result
    }

    /// The words as written, when only spaces stand between them (or, without `plainSpaces`,
    /// marks inside one token: "e-mail", "Node.js").
    private static func phrase(_ words: [DictationWord], in text: String, plainSpaces: Bool) -> String? {
        guard let first = words.first, let last = words.last else { return nil }
        for (left, right) in zip(words, words.dropFirst()) {
            let gap = text[left.range.upperBound..<right.range.lowerBound]
            guard gap == " " || (!plainSpaces && !gap.contains(where: \.isWhitespace)) else { return nil }
        }
        return String(text[first.range.lowerBound..<last.range.upperBound])
    }
}

/// Follows the dictations Hex inserted into the field you are in, in memory only, and says when
/// dictated words were replaced. The host shows only the text near the cursor, so each dictation
/// is kept with the text around it, every edit is applied to that copy, and one the copy can't
/// account for stops the following until the field shows the same text again.
@MainActor
final class DictationFixFollower {
    /// The text around the cursor, as the host shows it.
    struct Field {
        var before: String
        var selected: String
        var after: String
        var hasText: Bool

        init(before: String?, selected: String? = nil, after: String?, hasText: Bool) {
            self.before = before ?? ""
            self.selected = selected ?? ""
            self.after = after ?? ""
            self.hasText = hasText
        }
    }

    enum Step: Equatable {
        /// Nothing in the text changed.
        case unchanged
        /// The text changed and no replaced word is ready.
        case nothing
        /// The replaced words are finished.
        case ready(DictationFixOffer)
        /// The cursor is still on them: they are finished once typing pauses (`pause`).
        case typing(DictationFixOffer)
    }

    /// Dictations followed at once, the newest.
    static let limit = 4
    /// Characters kept on each side of a dictation, and read on each side of the cursor.
    static let margin = 400
    /// Characters that must agree before text counts as the text around a dictation.
    static let minimumMatch = 12

    private struct Followed {
        let id: Int
        let inserted: String
        let language: String?
        /// The dictation as it is now with the text around it, and where in it the dictation is.
        var text: [Character]
        var range: Range<Int>
        /// The selection (or cursor) in `text`; nil while the field shows some other text.
        var cursor: Range<Int>?
        /// Where the text the host showed before the cursor started, in `text`.
        var windowStart: Int
        /// Whether its first or last word was changed: only then can text typed at that end be
        /// part of a correction rather than new writing.
        var startChanged = false
        var endChanged = false
        var offered: [DictationEditClassifier.Replacement] = []

        var latest: String { String(text[range]) }
    }

    private struct Pending {
        let dictation: Int
        let replacement: DictationEditClassifier.Replacement
        let offer: DictationFixOffer
    }

    private enum Change { case none, moved, edited(inside: Bool, typed: Bool), lost }

    private var dictations: [Followed] = []
    private var lastID = 0
    private var pending: Pending?
    /// Whether a word is one the keys' dictionary has in lowercase (`replacements`).
    var isWord: (String) -> Bool = { _ in true }

    var isFollowing: Bool { !dictations.isEmpty }

    /// Hex put `text` between `before` and `after`; the cursor is right after it.
    func follow(_ text: String, before: String, after: String, language: String?) {
        pending = nil
        guard !DictationText.words(in: text).isEmpty else { return }
        lastID += 1
        let lead = Array(before.suffix(Self.margin)), body = Array(text)
        dictations.append(Followed(
            id: lastID,
            inserted: text,
            language: language,
            text: lead + body + Array(after.prefix(Self.margin)),
            range: lead.count..<(lead.count + body.count),
            cursor: (lead.count + body.count)..<(lead.count + body.count),
            windowStart: 0
        ))
        if dictations.count > Self.limit { dictations.removeFirst() }
    }

    /// Undo dictation took the last one back.
    func didUndo() {
        pending = nil
        dictations = dictations.dropLast()
    }

    /// Another field, or the keyboard went away.
    func forget() {
        pending = nil
        dictations = []
    }

    /// `offer` was shown and is over, taken or not: these words aren't offered again.
    func settle(_ offer: DictationFixOffer) {
        for index in dictations.indices {
            let replacements = DictationEditClassifier.replacements(
                inserted: dictations[index].inserted, now: dictations[index].latest,
                offered: dictations[index].offered, isWord: isWord
            )
            dictations[index].offered += replacements.filter { $0.written == offer.written && $0.meant == offer.meant }
        }
    }

    /// Typing paused with the cursor still on the replaced words.
    func pause() -> DictationFixOffer? {
        defer { pending = nil }
        return pending?.offer
    }

    /// The field changed or its cursor moved; `fromKeys` when Hex's keys just typed, `dictated`
    /// when Hex put in another dictation, whose words are none of the ones before it.
    func observe(_ field: Field, fromKeys: Bool, dictated: Bool = false) -> Step {
        guard isFollowing else { return .unchanged }
        guard field.hasText else {
            pending = nil
            // The keys emptied it. The host emptying a field with words in it is a send.
            let deleted = fromKeys || dictations.allSatisfy { $0.text.count <= 1 }
            guard deleted else {
                forget()
                return .nothing
            }
            for index in dictations.indices {
                dictations[index].text = []
                dictations[index].range = 0..<0
                dictations[index].cursor = 0..<0
                dictations[index].windowStart = 0
                dictations[index].startChanged = true
                dictations[index].endChanged = true
            }
            return .nothing
        }

        let before = Array(field.before.suffix(Self.margin))
        let selected = field.selected.count
        let after = Array((field.selected + field.after).prefix(Self.margin))
        var edited = false, typed = false, moved = false
        var found: Pending?
        for index in dictations.indices.reversed() {
            switch Self.apply(before: before, after: after, selected: selected, fromKeys: fromKeys, dictated: dictated, to: &dictations[index]) {
            case .none:
                continue
            case .moved:
                moved = true
            case .lost:
                if pending?.dictation == dictations[index].id { pending = nil }
            case .edited(let inside, let inserted):
                edited = true
                typed = inserted
                if inside, found == nil { found = replacementAtCursor(in: dictations[index]) }
            }
        }
        if edited {
            pending = found
            guard let found, let dictation = dictations.first(where: { $0.id == found.dictation }) else { return .nothing }
            // Deleting back into a word: it is finished only once the cursor leaves it.
            if !typed, Self.isOn(found, in: dictation) { return .nothing }
            return step(found, in: dictation, afterEdit: true)
        }
        guard moved, let pending, let dictation = dictations.first(where: { $0.id == pending.dictation }) else { return .unchanged }
        return step(pending, in: dictation, afterEdit: false)
    }

    private func step(_ pending: Pending, in dictation: Followed, afterEdit: Bool) -> Step {
        guard dictation.cursor != nil else { return .unchanged }
        // Two words deleted and one typed so far: the second may still come.
        let mayGoOn = afterEdit && pending.replacement.new.count < pending.replacement.old.count
        if Self.isOn(pending, in: dictation) || mayGoOn { return afterEdit ? .typing(pending.offer) : .unchanged }
        self.pending = nil
        return .ready(pending.offer)
    }

    /// Whether the cursor touches the replaced words.
    private static func isOn(_ pending: Pending, in dictation: Followed) -> Bool {
        guard let cursor = dictation.cursor else { return false }
        let words = pending.replacement.range
        return words.lowerBound...words.upperBound ~= cursor.lowerBound - dictation.range.lowerBound
    }

    /// The replaced words the cursor is on, or right after with no other word between.
    private func replacementAtCursor(in dictation: Followed) -> Pending? {
        guard let cursor = dictation.cursor else { return nil }
        let at = cursor.lowerBound - dictation.range.lowerBound
        let text = Array(dictation.latest)
        let replacement = DictationEditClassifier.replacements(
            inserted: dictation.inserted, now: dictation.latest, offered: dictation.offered, isWord: isWord
        ).last { candidate in
            guard candidate.range.lowerBound <= at else { return false }
            guard candidate.range.upperBound < at else { return true }
            return !text[candidate.range.upperBound..<min(at, text.count)].contains { $0.isLetter || $0.isNumber }
        }
        guard let replacement,
              !dictation.offered.contains(where: { $0.old == replacement.old && $0.new == replacement.new }) else { return nil }
        return Pending(
            dictation: dictation.id,
            replacement: replacement,
            offer: DictationFixOffer(written: replacement.written, meant: replacement.meant, language: dictation.language)
        )
    }

    // MARK: - Keeping the copy

    /// Brings `dictation` up to the text the host shows now.
    private static func apply(
        before: [Character], after: [Character], selected: Int, fromKeys: Bool, dictated: Bool, to dictation: inout Followed
    ) -> Change {
        if let place = samePlace(before: before, after: after, fromKeys: fromKeys, in: dictation) {
            let moved = dictation.cursor != place..<(place + selected)
            // The host may show more around it than the copy holds.
            let lead = max(0, before.count - place)
            let tail = max(0, after.count - (dictation.text.count - place))
            dictation.text = Array(before.prefix(lead)) + dictation.text + Array(after.suffix(tail))
            dictation.range = (dictation.range.lowerBound + lead)..<(dictation.range.upperBound + lead)
            dictation.cursor = (place + lead)..<(place + lead + selected)
            dictation.windowStart = place + lead - before.count
            trim(&dictation)
            return moved ? .moved : .none
        }
        guard let edit = edit(before: before, after: after, fromKeys: fromKeys, in: dictation) else {
            dictation.cursor = nil
            return .lost
        }
        let inside = replace(edit.old, with: edit.new, dictated: dictated, in: &dictation)
        let cursor = edit.old.lowerBound + edit.new.count
        let tail = max(0, after.count - (dictation.text.count - cursor))
        dictation.text += after.suffix(tail)
        dictation.windowStart = edit.windowStart
        dictation.cursor = cursor..<(cursor + selected)
        trim(&dictation)
        return .edited(inside: inside, typed: !edit.new.isEmpty)
    }

    /// Where the cursor is when the host shows the same text as the copy.
    private static func samePlace(before: [Character], after: [Character], fromKeys: Bool, in dictation: Followed) -> Int? {
        let text = dictation.text
        if let cursor = dictation.cursor {
            for place in [cursor.lowerBound, cursor.upperBound] where before.count <= place {
                if matchBack(before, text, to: place) != nil, matchOn(after, text, from: place) != nil { return place }
            }
        }
        var best: (place: Int, count: Int)?
        for place in 0...text.count {
            guard let left = matchBack(before, text, to: place), let right = matchOn(after, text, from: place) else { continue }
            let count = left + right
            // Text typed right before a copy that starts the field is an edit, not a wider view.
            if fromKeys, place == dictation.cursor?.lowerBound, before.count > place { continue }
            guard count >= minimumMatch || (count == text.count && count > 0) else { continue }
            let here = dictation.cursor?.lowerBound ?? place
            if let known = best, (known.count, -abs(known.place - here)) >= (count, -abs(place - here)) { continue }
            best = (place, count)
        }
        return best?.place
    }

    /// The one edit that turns the copy into the text the host shows, ending at the cursor.
    private static func edit(
        before: [Character], after: [Character], fromKeys: Bool, in dictation: Followed
    ) -> (old: Range<Int>, new: [Character], windowStart: Int)? {
        guard let cursor = dictation.cursor else { return nil }
        let text = dictation.text

        // Where the untouched text after the edit starts: the old cursor, or the nearest place that reads the same.
        var end: (at: Int, matched: Int)?
        if let matched = matchOn(after, text, from: cursor.upperBound) {
            end = (cursor.upperBound, matched)
        } else {
            for place in (0...text.count).sorted(by: { abs($0 - cursor.upperBound) < abs($1 - cursor.upperBound) }) {
                guard let matched = matchOn(after, text, from: place),
                      matched >= minimumMatch || place + matched == text.count else { continue }
                end = (place, matched)
                break
            }
        }
        guard let end else { return nil }

        // How the host's text before the cursor lines up with the copy: as last time, or shifted.
        var starts = [dictation.windowStart]
        let probe = minimumMatch
        if before.count >= probe, text.count >= probe {
            starts += (0...(text.count - probe)).filter { matches(before, 0, text, $0, probe) }
            starts += (1...max(1, before.count - probe)).filter { $0 + probe <= before.count && matches(before, $0, text, 0, probe) }.map { -$0 }
        }
        var start = (window: dictation.windowStart, matched: -1)
        for window in starts {
            var at = max(0, -window)
            while at < before.count, window + at < text.count, same(before[at], text[window + at]) { at += 1 }
            let matched = at - max(0, -window)
            if matched > start.matched { start = (window, matched) }
        }
        let lower = min(max(0, start.window) + max(0, start.matched), end.at)
        guard lower - start.window <= before.count, lower >= start.window else { return nil }
        let new = Array(before[(lower - start.window)...])
        let removed = text[lower..<end.at]

        let followsOn = fromKeys && start.window == dictation.windowStart && end.at == cursor.upperBound
        if followsOn {
            // Everything before the cursor gone at once is the host showing less, not a key.
            let gone = text[lower..<max(lower, cursor.lowerBound)]
            if start.matched <= 0, gone.contains(where: \.isWhitespace) { return nil }
        } else if start.matched + end.matched < minimumMatch {
            return nil
        }
        guard new.count <= margin / 2, !(new.isEmpty && removed.isEmpty) else { return nil }
        // A host that shows nothing of a field with text isn't showing an edit.
        guard text.count - removed.count + new.count + after.count > 0 else { return nil }
        return (lower..<end.at, new, start.window)
    }

    /// Puts `new` in place of `old` and moves the dictation's place; true when it changed the
    /// dictation rather than the text around it.
    private static func replace(_ old: Range<Int>, with new: [Character], dictated: Bool, in dictation: inout Followed) -> Bool {
        let range = dictation.range
        let grows = new.count - old.count
        let inside: Bool
        if old.lowerBound >= range.upperBound {
            inside = old.lowerBound == range.upperBound && !dictated && takesTyping(new, atEndOf: dictation)
        } else if old.upperBound <= range.lowerBound {
            inside = old.upperBound == range.lowerBound && !dictated && takesTyping(new, atStartOf: dictation)
        } else {
            inside = true
        }
        dictation.text.replaceSubrange(old, with: new)
        if inside {
            if old.lowerBound <= range.lowerBound { dictation.startChanged = true }
            if old.upperBound >= range.upperBound { dictation.endChanged = true }
            dictation.range = min(range.lowerBound, old.lowerBound)..<(max(range.upperBound, old.upperBound) + grows)
        } else if old.upperBound <= range.lowerBound {
            dictation.range = (range.lowerBound + grows)..<(range.upperBound + grows)
        }
        return inside
    }

    /// Text typed right after the dictation is new writing, unless it goes on with its last word
    /// or stands for last words that were deleted.
    private static func takesTyping(_ new: [Character], atEndOf dictation: Followed) -> Bool {
        if let last = dictation.text[dictation.range].last, let first = new.first, isInWord(last), isInWord(first) { return true }
        let (old, now) = words(of: dictation)
        guard dictation.endChanged, old.last != now.last else { return false }
        return (DictationWordDiff.hunks(old, now).last?.new.count ?? 0) <= DictationEditClassifier.maxPairWords
    }

    private static func takesTyping(_ new: [Character], atStartOf dictation: Followed) -> Bool {
        if let first = dictation.text[dictation.range].first, let last = new.last, isInWord(first), isInWord(last) { return true }
        let (old, now) = words(of: dictation)
        guard dictation.startChanged, old.first != now.first else { return false }
        return (DictationWordDiff.hunks(old, now).first?.new.count ?? 0) <= DictationEditClassifier.maxPairWords
    }

    private static func words(of dictation: Followed) -> (old: [String], now: [String]) {
        func keys(_ text: String) -> [String] { DictationText.words(in: text).map { DictationText.matchKey($0.text) } }
        return (keys(dictation.inserted), keys(dictation.latest))
    }

    private static func trim(_ dictation: inout Followed) {
        let upper = min(dictation.text.count, dictation.range.upperBound + margin)
        dictation.text.removeSubrange(upper...)
        let lower = max(0, dictation.range.lowerBound - margin)
        dictation.text.removeSubrange(..<lower)
        dictation.range = (dictation.range.lowerBound - lower)..<(dictation.range.upperBound - lower)
        dictation.windowStart -= lower
        guard let cursor = dictation.cursor else { return }
        let moved = (cursor.lowerBound - lower)..<(cursor.upperBound - lower)
        dictation.cursor = moved.lowerBound >= 0 && moved.upperBound <= dictation.text.count ? moved : nil
    }

    // MARK: - Comparing

    /// How many characters of `shown` read the same as `text` before `place`; nil when any that
    /// both have differ, or when the host shows nothing where the copy has text on that line.
    private static func matchBack(_ shown: [Character], _ text: [Character], to place: Int) -> Int? {
        guard !shown.isEmpty else { return place == 0 || text[place - 1].isNewline ? 0 : nil }
        let count = min(shown.count, place)
        return matches(shown, shown.count - count, text, place - count, count) ? count : nil
    }

    private static func matchOn(_ shown: [Character], _ text: [Character], from place: Int) -> Int? {
        guard !shown.isEmpty else { return place == text.count || text[place].isNewline ? 0 : nil }
        let count = min(shown.count, text.count - place)
        return matches(shown, 0, text, place, count) ? count : nil
    }

    private static func matches(_ a: [Character], _ i: Int, _ b: [Character], _ j: Int, _ count: Int) -> Bool {
        for step in 0..<count where !same(a[i + step], b[j + step]) { return false }
        return true
    }

    /// The host's Smart Punctuation may curl what Hex typed straight.
    private static func same(_ a: Character, _ b: Character) -> Bool {
        a == b || plain(a) == plain(b)
    }

    private static func plain(_ character: Character) -> Character {
        switch character {
        case "\u{2019}", "\u{2018}": "'"
        case "\u{201C}", "\u{201D}": "\""
        case "\u{A0}": " "
        default: character
        }
    }

    private static func isInWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || DictationText.isApostrophe(character)
    }
}
