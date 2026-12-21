// The gestures with both Shift keys: the next reading of a word or of the line, and retyping an earlier word.
import Foundation

final class ShiftEdit<Key> {
    var pair = ShiftPair()
    private(set) var selector: [Character]?
    private(set) var applied = false
    private(set) var held: [Key] = []
    private(set) var letters: [Int: Character] = [:]
    private(set) var hands: [Hand?] = []
    private(set) var asked: [Hand?] = []
    private var openedBy = 0
    private var openedAt: TimeInterval = 0
    private(set) var sequence = false
    private var meant = false
    private var tried = false
    private var missed = false
    private var missedAt: (time: TimeInterval, keys: Int)?
    static var lateKey: TimeInterval { 0.15 }

    var count: (String) -> Void = { _ in }
    var log: ([(String, Double)]) -> Void = { _ in }
    var fit: ([Character]) -> Typist.SelectFit = { _ in .noWord }
    enum Pick { case changed, same, none }
    var pick: (_ keys: [Character], _ letters: [Int: Character], _ fresh: Bool) -> Pick = { _, _, _ in .none }
    var next: (_ sequence: Bool) -> Void = { _ in }
    var typeAgain: ([Key]) -> Void = { _ in }
    var ended: () -> Void = {}
    var canOpen: () -> Bool = { true }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private(set) var backing = false

    func shift(_ code: UInt16, down: Bool, at time: TimeInterval) -> ShiftPair.Gesture? {
        let g = pair.shift(code, down: down, at: time)
        if g == nil && !down && !pair.noCapital { bothUp() }
        return g
    }

    private func bothUp() {
        guard let m = missedAt, let sel = selector, !applied else { return }
        missedAt = nil
        if sel.count > m.keys {
            count("select-late-key")
            tap(sel)
        }
        if !applied && missed { end("pick-failed") }
    }

    func act(_ g: ShiftPair.Gesture) {
        switch g {
        case .leftFirst, .rightFirst:
            backing = pair.back
            defer { backing = false }
            if let gap = pair.stepGap { count("shift-step-gap-\(ShiftPair.stepBin(gap))-\(pair.back ? "back" : "on")") }
            if let sel = selector, !sel.isEmpty {
                tap(sel)
                meant = true
                if !applied && missed { end("pick-failed") }
            } else {
                if selector != nil {
                    count("select-empty")
                    count("select-empty-nothing")
                    end("")
                    return
                }
                next(g == .rightFirst)
            }
        case .hold:
            count("both-shift-hold")
            open()
        case .typed:
            count("both-shift-typed")
            guard let sel = selector, !applied else { return }
            if sel.isEmpty {
                end("")
                return
            }
            count("select-pick-at-release")
            tap(sel)
            if !applied && missed {
                if pair.noCapital { missedAt = (now(), sel.count) } else { end("pick-failed") }
            }
        }
    }

    func noteKey() -> Bool {
        let g = pair.gesture
        pair.key()
        return g
    }

    func key(_ input: KeyInput, held: Key, isRepeat: Bool, gesture: Bool) -> Bool {
        let step = SelectionStep.of(keyCode: input.keyCode, character: input.character, modifiers: input.modifiers,
                                    hasKeys: !(selector ?? []).isEmpty, hand: input.hand)
        let kind = SelectionStep.endingKind(keyCode: input.keyCode, modifiers: input.modifiers)
        if gesture, case let .add(h, letter) = step, selector != nil || canOpen() {
            if isRepeat { return true }
            if applied || tried { end("next-word", key: kind) }
            if selector == nil { open(by: 2) }
            meant = true
            add(h, letter, held, input.hand)
            return true
        }
        guard let sel = selector else { return false }
        if step == .cancel && sel.isEmpty && !applied {
            end("other-key", key: kind, asTap: true)
            return false
        }
        if step == .cancel {
            if !isRepeat {
                self.held = []
                end("", key: kind)
                count("select-cancelled")
            }
            return true
        }
        if !applied {
            if meant && !gesture {
                if let m = missedAt, case let .add(h, letter) = step, pair.noCapital, now() - m.time < Self.lateKey {
                    if !isRepeat { add(h, letter, held, input.hand) }
                    return true
                }
                end("other-key", key: kind)
                return false
            }
            switch step {
            case let .add(h, letter):
                if isRepeat { return true }
                if let why = cannot(sel + [h], hands + [input.hand]) {
                    end(why, typeHeld: true, key: kind, asTap: true)
                    return false
                }
                add(h, letter, held, input.hand)
                return true
            case .back:
                if !isRepeat {
                    letters[sel.count - 1] = nil
                    selector = Array(sel.dropLast())
                    hands = Array(hands.dropLast())
                    if !self.held.isEmpty { self.held.removeLast() }
                }
                return true
            case .pick:
                if isRepeat { return true }
                count("select-pick-key")
                tap(sel)
                if applied { return true }
                let drop = meant
                end("pick-failed", typeHeld: true, key: kind)
                return drop
            default:
                break
            }
        }
        end("other-key", typeHeld: true, key: kind, asTap: true)
        return false
    }

    private func add(_ h: Character, _ letter: Character?, _ key: Key, _ hand: Hand?) {
        let n = selector?.count ?? 0
        if let letter { letters[n] = letter }
        selector = (selector ?? []) + [h]
        hands.append(hand)
        held.append(key)
    }

    private func cannot(_ keys: [Character], _ by: [Hand?]) -> String? {
        asked = by
        defer { asked = [] }
        switch fit(keys) {
        case .fits: return nil
        case .tooLong: return "too-long"
        case .noWord: return "no-word"
        }
    }

    private func open(by how: Int = 1) {
        end("new-hold", typeHeld: true, asTap: true)
        sequence = !pair.leftFirst
        selector = []
        letters = [:]
        hands = []
        held = []
        applied = false
        meant = false
        tried = false
        missedAt = nil
        openedBy = how
        openedAt = now()
        count("select-opened")
    }

    private func tap(_ sel: [Character]) {
        asked = hands
        defer { asked = [] }
        let p = pick(sel, letters, !applied)
        missed = p == .none
        tried = p != .changed
        if p == .changed { applied = true }
    }

    static var ends: [String: Int] { ["": 0, "other-key": 1, "new-hold": 2, "no-word": 3, "too-long": 4, "pick-failed": 5,
                                      "run-ended": 6, "off": 7, "next-word": 8] }

    func end(_ why: String, typeHeld: Bool = false, key: Int = 0, asTap: Bool = false) {
        guard let sel = selector else { return }
        let used = applied
        let kept = used ? [] : held
        let tapNow = asTap && !used && sel.isEmpty && !meant
        let again = typeHeld && !meant
        log([("opened_by", Double(openedBy)), ("keys", Double(sel.count)), ("letters", Double(letters.count)),
             ("picked", used ? 1 : 0), ("ended", Double(Self.ends[why] ?? 9)), ("key", Double(key)),
             ("ms", (now() - openedAt) * 1000), ("as_tap", tapNow ? 1 : 0)])
        selector = nil
        letters = [:]
        hands = []
        held = []
        applied = false
        meant = false
        tried = false
        missedAt = nil
        ended()
        guard !used else { return }
        if !why.isEmpty { count("select-dropped-" + why) }
        if tapNow {
            count("select-empty-nothing")
            return
        }
        guard !kept.isEmpty else { return }
        count("select-dropped")
        if again { typeAgain(kept) } else { for _ in kept { count("select-key-lost") } }
    }

    @discardableResult
    func pickArrived() -> Bool {
        guard selector != nil else { return false }
        applied = true
        tried = false
        missed = false
        missedAt = nil
        return true
    }

    func reset() {
        pair.reset()
        selector = nil
        letters = [:]
        hands = []
        held = []
        applied = false
        meant = false
        tried = false
        missedAt = nil
    }
}
