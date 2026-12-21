// What a key does while an earlier word is selected for retyping.
import Foundation

enum SelectionStep: Equatable {
    case add(home: Character, letter: Character?)
    case back
    case pick
    case cancel
    case other

    static func of(keyCode: UInt16, character: Character?, modifiers: Modifiers, hasKeys: Bool,
                   hand: Hand? = nil) -> SelectionStep {
        let shortcut = !modifiers.intersection([.command, .control, .option]).isEmpty
        if keyCode == Keys.escape && !shortcut { return .cancel }
        guard !shortcut && !modifiers.contains(.function) else { return .other }
        let map = HandAlone.map(hand)
        if let h = map.home[keyCode] { return .add(home: h, letter: nil) }
        switch keyCode {
        case Keys.backspace: return hasKeys ? .back : .other
        case Keys.space, Keys.returnKey, Keys.keypadEnter: return hasKeys ? .pick : .other
        default: break
        }
        if let c = character, let h = map.keyOf[c] { return .add(home: h, letter: c) }
        return .other
    }

    static func endingKind(keyCode: UInt16, modifiers: Modifiers) -> Int {
        if !modifiers.intersection([.command, .control, .option]).isEmpty { return 6 }
        switch keyCode {
        case Keys.space: return 1
        case Keys.returnKey, Keys.keypadEnter: return 2
        case Keys.backspace: return 3
        case Keys.escape: return 4
        default: return modifiers.contains(.function) ? 5 : 7
        }
    }
}
