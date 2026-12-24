import Foundation

/// Hex's keyboards that iOS has on screen at once. It should be one.
///
/// iOS makes a new input view controller each time the keyboard comes up, tells the one before
/// that it disappeared, and frees it. In one case it doesn't (iOS 27.0 and 27.2 simulators,
/// every time): a field that takes focus as its screen appears and has an input accessory
/// view, opened with Hex. There, switching to Apple's keyboard never tells Hex it disappeared
/// and keeps its remote view in the app's view tree; Apple's keyboard is added beside it, and
/// switching back puts a second Hex on top without taking Apple's away (a
/// `UIKeyboardAutomatic` between two remote views in `_UIKBCompatInputView`). Hex's keys are
/// translucent on iOS's glass, so Apple's keys showed through a row above its own (TestFlight
/// build 56, iPhone 17, iOS 27.0.1). Opened with Apple's keyboard, the same field hides and
/// frees Hex as usual, and nothing is left behind.
///
/// A keyboard can't see the app's views, but it can see this: an earlier Hex keyboard that
/// was never told to disappear, still on screen in the same field. That is exactly when
/// Apple's keys may be under the new one, and the only time Hex draws its backdrop
/// (`KeyboardBackdropView`). Otherwise Hex draws nothing behind its keys and is iOS's glass.
///
/// Two things hid that from Hex while Apple's keys stayed (iOS 27.0, 27.2 and 27.3 simulators,
/// only Hex and Emoji on; either fits a TestFlight 9.0.0 (3) screenshot). Leaving the app and coming back, or focusing another field,
/// gives the field a new identifier under the same keyboard, so a keyboard keeps every field it
/// has been in. And where iOS ends Hex's process it shows its own letters, whichever keyboards
/// are on, then a new Hex over them: the field keeps its identifier, so the fields a process
/// was on screen in outlive it (`KeyboardsOnScreenStore`).
nonisolated struct KeyboardsOnScreen: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        let keyboard: Int
        /// Every field the keyboard has been in since it came on screen, empty until UIKit
        /// names one. What is under a keyboard stays there when it moves to another field.
        var fields: Set<UUID>
    }

    /// In the order they appeared.
    private var entries: [Entry] = []
    /// Fields an earlier process was still on screen in when it ended.
    private var leftBehind: Set<UUID>

    init(leftBehind: Set<UUID> = []) {
        self.leftBehind = leftBehind
    }

    var count: Int { entries.count }

    /// The fields with a keyboard of Hex's on screen, for the process after this one.
    var fields: Set<UUID> { entries.reduce(leftBehind) { $0.union($1.fields) } }

    /// `keyboard` came on screen in `field`, after every keyboard already there.
    mutating func appeared(_ keyboard: Int, in field: UUID?) {
        var entry = entries.first { $0.keyboard == keyboard } ?? Entry(keyboard: keyboard, fields: [])
        if let field { entry.fields.insert(field) }
        entries.removeAll { $0.keyboard == keyboard }
        entries.append(entry)
    }

    /// UIKit named `keyboard`'s field, or it moved to another. Nothing for a keyboard off screen,
    /// or while UIKit has no name for the field.
    mutating func moved(_ keyboard: Int, to field: UUID?) {
        guard let field, let index = entries.firstIndex(where: { $0.keyboard == keyboard }) else { return }
        entries[index].fields.insert(field)
    }

    /// iOS said `keyboard` disappeared, or freed it. Whatever an earlier process left in its
    /// fields went with it, unless another keyboard is still there.
    mutating func disappeared(_ keyboard: Int) {
        guard let index = entries.firstIndex(where: { $0.keyboard == keyboard }) else { return }
        let gone = entries.remove(at: index).fields
        if !entries.contains(where: { !$0.fields.isDisjoint(with: gone) }) { leftBehind.subtract(gone) }
    }

    /// Whether an earlier keyboard is still on screen in a field `keyboard` has been in: iOS kept
    /// it, and with it whatever it showed in between. A field UIKit hasn't named counts as the
    /// same one, so the doubt covers; one an earlier process left has to be named.
    func isOverAnother(_ keyboard: Int) -> Bool {
        guard let index = entries.firstIndex(where: { $0.keyboard == keyboard }) else { return false }
        let fields = entries[index].fields
        return !leftBehind.isDisjoint(with: fields)
            || entries[..<index].contains { $0.fields.isEmpty || fields.isEmpty || !$0.fields.isDisjoint(with: fields) }
    }

    /// Whether a later keyboard is currently on screen in a named field `keyboard` has been in:
    /// `keyboard` sits underneath it and can retire its surface until no later keyboard remains.
    func isSuperseded(_ keyboard: Int) -> Bool {
        guard let index = entries.firstIndex(where: { $0.keyboard == keyboard }) else { return false }
        return entries[(index + 1)...].contains { !$0.fields.isDisjoint(with: entries[index].fields) }
    }
}

/// `KeyboardsOnScreen.fields` in the keyboard's own defaults, outliving its process: only the
/// identifiers UIKit makes up for fields. One keyboard process may run beside another, so each
/// adds and removes its own fields and leaves the rest.
nonisolated struct KeyboardsOnScreenStore {
    private static let key = "keyboard.onScreen.fields"
    /// An app closed with its keyboard up never takes its field out; the oldest go first.
    static let limit = 32

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var fields: Set<UUID> { Set(stored.compactMap(UUID.init(uuidString:))) }

    private var stored: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func update(from old: Set<UUID>, to new: Set<UUID>) {
        guard old != new else { return }
        let removed = Set(old.subtracting(new).map(\.uuidString))
        let added = new.subtracting(old).map(\.uuidString)
        let kept = stored.filter { !removed.contains($0) && !added.contains($0) }
        defaults.set(Array((kept + added).suffix(Self.limit)), forKey: Self.key)
    }
}

/// Single-owner bookkeeping for the keyboard process's shared capture web view. Only the
/// current owner—or any caller while the capture is parked with no owner—may park, evict on a
/// memory warning, or tear down the shared web view; a former owner that still held a pointer
/// drops only its own reference so an active recording on a newer keyboard is never disturbed.
nonisolated struct KeyboardCaptureOwnership: Equatable, Sendable {
    private(set) var hasSharedCapture = false
    private(set) var owner: Int?
    private(set) var isCapturing = false

    /// Whether `requester` may attach or start the shared capture. False while another keyboard
    /// is actively recording with it.
    func canAcquire(by requester: Int) -> Bool {
        !isCapturing || owner == requester
    }

    /// `requester` attached the shared capture while idle (creating it if needed).
    mutating func acquireIdle(by requester: Int) {
        hasSharedCapture = true
        owner = requester
        isCapturing = false
    }

    /// `requester` armed or started microphone capture on the shared web view.
    mutating func beginCapture(by requester: Int) {
        hasSharedCapture = true
        owner = requester
        isCapturing = true
    }

    /// `requester`'s capture stopped, failed or was discarded while its keyboard stays on screen.
    mutating func endCapture(by requester: Int) {
        guard owner == requester else { return }
        isCapturing = false
    }

    /// `requester`'s keyboard hid: true when `requester` owned the shared capture (or nobody did),
    /// so the caller detaches and parks it; false when another keyboard now owns it.
    mutating func park(by requester: Int) -> Bool {
        guard hasSharedCapture, owner == nil || owner == requester else { return false }
        owner = nil
        isCapturing = false
        return true
    }

    /// `requester` deallocated: true when `requester` still owned the shared capture (or nobody
    /// did), so the caller stops, detaches and parks it; false when another keyboard owns it.
    mutating func ownerDidDeinit(_ requester: Int) -> Bool {
        guard hasSharedCapture, owner == nil || owner == requester else { return false }
        owner = nil
        isCapturing = false
        return true
    }

    /// `requester` received a memory warning while idle: true only when the shared capture is not
    /// capturing and either nobody owns it or `requester` itself owns it.
    mutating func evictForMemoryWarning(by requester: Int) -> Bool {
        guard hasSharedCapture, !isCapturing, owner == nil || owner == requester else { return false }
        hasSharedCapture = false
        owner = nil
        return true
    }

    /// WebKit's content process terminated under `requester` (or `nil` while parked).
    mutating func dropTerminated(by requester: Int?) -> Bool {
        guard hasSharedCapture, requester == nil || owner == nil || owner == requester else { return false }
        hasSharedCapture = false
        owner = nil
        isCapturing = false
        return true
    }
}
