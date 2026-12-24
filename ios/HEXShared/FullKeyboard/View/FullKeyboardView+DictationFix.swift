import UIKit

/// "Always write X instead of Y" in the strip: you replaced words Hex dictated, and one tap
/// teaches the fix for the next dictation (`TypingJournal.teach`). Typing on puts the offer
/// away and teaches nothing. After the tap the strip says so, with Undo, for a few seconds.
@MainActor
struct DictationFixPrompt {
    /// How long typing rests with the cursor still on the corrected word before it counts as finished.
    static let pause: TimeInterval = 1.5
    static let offerDuration: TimeInterval = 8
    static let taughtDuration: TimeInterval = 6
    /// A host that reports Hex's own edit late does so within this.
    static let hostDelay: TimeInterval = 1

    let follower = DictationFixFollower()
    fileprivate var offer: DictationFixOffer?
    fileprivate var taught: TaughtDictationFix?
    fileprivate var pauseWork: DispatchWorkItem?
    fileprivate var hideWork: DispatchWorkItem?
    fileprivate var lastKeyAt: TimeInterval = 0
}

@MainActor
extension FullKeyboardView {
    /// Hex put `text` between `before` and `after`, and may learn from it. Without Full Access
    /// nothing could be saved, so nothing is followed.
    func followDictationFixes(_ text: String, before: String, after: String, language: String?) {
        guard model.hasFullAccess, engine.learning != nil else { return }
        dictationFix.follower.isWord = { [weak self] in self?.engine.autocorrect.checker.isWordValid($0) ?? true }
        dictationFix.follower.follow(text, before: before, after: after, language: language)
    }

    /// Another field, or the keyboard is going away.
    func forgetDictationFixes() {
        dictationFix.follower.forget()
        endDictationFixNotice()
    }

    /// Reads the field after an edit, a cursor move, or (`dictated`) another dictation. The
    /// caller refreshes the strip.
    func dictationFieldChanged(fromKeys: Bool, dictated: Bool = false) {
        let now = CACurrentMediaTime()
        if fromKeys { dictationFix.lastKeyAt = now }
        let target = engine.target
        let step = dictationFix.follower.observe(
            DictationFixFollower.Field(
                before: target.documentContextBeforeInput,
                selected: target.selectedText,
                after: target.documentContextAfterInput,
                hasText: target.hasText
            ),
            fromKeys: fromKeys || now - dictationFix.lastKeyAt < DictationFixPrompt.hostDelay,
            dictated: dictated
        )
        switch step {
        case .unchanged:
            if fromKeys { endDictationFixNotice() }
        case .nothing:
            endDictationFixNotice()
        case .ready(let offer):
            dictationFix.pauseWork?.cancel()
            offerDictationFix(offer)
        case .typing(let offer):
            dictationFix.pauseWork?.cancel()
            // The same fix still stands: a space after it isn't typing on.
            guard dictationFix.offer != offer else { return }
            endDictationFixNotice()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let offer = self.dictationFix.follower.pause() else { return }
                self.offerDictationFix(offer)
                self.refreshStrip()
            }
            dictationFix.pauseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + DictationFixPrompt.pause, execute: work)
        }
    }

    private func offerDictationFix(_ offer: DictationFixOffer) {
        guard dictationFix.offer != offer else { return }
        endDictationFixNotice()
        guard model.hasFullAccess, let journal = engine.learning, !journal.knows(offer) else {
            dictationFix.follower.settle(offer)
            return
        }
        dictationFix.offer = offer
        typingLog?.ui("dictation_fix_offer")
    }

    /// Puts away whichever of the two notices is up; an offer not taken is not made again.
    func endDictationFixNotice() {
        dictationFix.pauseWork?.cancel()
        dictationFix.pauseWork = nil
        dictationFix.hideWork?.cancel()
        dictationFix.hideWork = nil
        if let offer = dictationFix.offer { dictationFix.follower.settle(offer) }
        dictationFix.offer = nil
        dictationFix.taught = nil
    }

    var dictationFixNotice: KeyboardStripNotice? {
        if let offer = dictationFix.taught?.offer {
            return KeyboardStripNotice(
                title: String(localized: "“\(offer.meant)” from now on"),
                detail: String(localized: "instead of “\(offer.written)”"),
                button: String(localized: "Undo")
            )
        }
        guard let offer = dictationFix.offer else { return nil }
        return KeyboardStripNotice(
            title: String(localized: "Always write “\(offer.meant)”"),
            detail: String(localized: "instead of “\(offer.written)”"),
            button: String(localized: "Remember")
        )
    }

    /// The strip was drawn, with the dictation fix's notice or another in front of it. Its time
    /// runs only while it can be seen.
    func dictationFixNoticeDrawn(_ shown: Bool) {
        guard shown else {
            dictationFix.hideWork?.cancel()
            dictationFix.hideWork = nil
            return
        }
        guard dictationFix.hideWork == nil, let notice = dictationFixNotice else { return }
        UIAccessibility.post(notification: .announcement, argument: "\(notice.title), \(notice.detail)")
        let work = DispatchWorkItem { [weak self] in
            self?.endDictationFixNotice()
            self?.refreshStrip()
        }
        dictationFix.hideWork = work
        let duration = dictationFix.taught == nil ? DictationFixPrompt.offerDuration : DictationFixPrompt.taughtDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// The notice's button: Remember teaches the fix, Undo takes it back.
    func takeDictationFixNotice() {
        let offer = dictationFix.offer, taught = dictationFix.taught
        endDictationFixNotice()
        // Learn how I type may have been turned off since.
        if let journal = engine.learning {
            if let taught {
                typingLog?.ui("dictation_fix_undo")
                journal.forget(taught)
            } else if let offer {
                typingLog?.ui("dictation_fix_teach")
                dictationFix.taught = journal.teach(offer)
            }
            engine.refreshSuggestions()
        }
        refreshStrip()
    }
}
