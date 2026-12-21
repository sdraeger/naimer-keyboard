// Which hand types now: the hand set (naimer-keyboard hand), or one hand typing alone after three quick taps of its
// Shift key, until a key of the other half.
import Foundation

struct HandAlone {
    static let tapWindow: TimeInterval = 0.4
    static let tapsNeeded = 3
    static let stale: TimeInterval = 2

    enum Why: String { case otherHalfKey = "other-half-key", homeRowOff = "home-row-off", decoder = "decoder-takes-no-hands" }

    enum Event: Equatable {
        case on(Hand, was: Hand?)
        case recognised(Hand)
        case off(Why)
        case same
        case notTaken
        case handSet
        case switchOff
    }

    private(set) var tapped: Hand? { didSet { if tapped == nil { stretch = nil } } }
    var odds = HandOdds()
    struct Stretch: Equatable {
        var hand: Hand
        var run: Int
        var keys: Int
        var offRow: Int
        var lasted = 1
        var lines = 0
    }
    private(set) var stretch: Stretch?
    private(set) var ended: Stretch?
    mutating func endTold() { ended = nil }
    private var on = false
    private var tapShift: UInt16?
    private var taps = 0
    private var tapDown: TimeInterval?
    private var lastPress: TimeInterval = 0
    private var down: [UInt16: TimeInterval] = [:]
    private var optionLast: TimeInterval = 0
    private var optionDown = false

    static let otherModifiers: UInt64 = 0x40000 | 0x80000 | 0x100000 | 0x800000
    static let optionFlag: UInt64 = 0x80000

    private static let left = KeyMap.grid(Keys.layoutName, hand: .left)
    private static let right = KeyMap.grid(Keys.layoutName, hand: .right)
    private static let halves: [UInt16: Hand] = {
        var m: [UInt16: Hand] = [:]
        for row in KeyMap.codes { for (j, code) in row.enumerated() { m[code] = j < 5 ? .left : .right } }
        return m
    }()

    static func map(_ hand: Hand?) -> KeyMap {
        switch hand {
        case nil, .all?: return Keys.map
        case .left?: return left
        case .right?: return right
        }
    }

    static func half(_ code: UInt16) -> Hand? { halves[code] }

    var now: Hand? { (Keys.map.hand == .all ? nil : Keys.map.hand) ?? tapped }

    mutating func homeRow(on isOn: Bool) -> Event? {
        on = isOn
        forgetKeys()
        odds.cut()
        ended = isOn ? nil : stretch
        guard !isOn, tapped != nil else { return nil }
        tapped = nil
        return .off(.homeRowOff)
    }

    mutating func forgetKeys() {
        resetTaps()
        down = [:]
        optionLast = 0
        optionDown = false
    }

    private mutating func resetTaps() {
        tapShift = nil
        taps = 0
        tapDown = nil
        lastPress = 0
    }

    mutating func decoder(takes: Bool) -> Event? {
        guard tapped != nil, !takes else { return nil }
        ended = stretch
        tapped = nil
        odds.cut()
        return .off(.decoder)
    }

    mutating func modifier(_ code: UInt16, flags: UInt64, at t: TimeInterval, password: @autoclosure () -> Bool,
                           takes: @autoclosure () -> Bool) -> Event? {
        guard code == Keys.leftShift || code == Keys.rightShift else {
            resetTaps()
            return option(code, flags: flags, at: t)
        }
        optionLast = 0
        let isDown = ShiftPair.isDown(code, flags: flags)
        let otherShift = code == Keys.leftShift ? Keys.rightShiftBit : Keys.leftShiftBit
        guard on, flags & (Self.otherModifiers | otherShift) == 0, !keyDown(at: t), !password() else {
            resetTaps()
            return nil
        }
        if isDown {
            if !(tapShift == code && tapDown == nil && taps > 0 && t - lastPress <= Self.tapWindow + 1e-6) {
                tapShift = code
                taps = 0
            }
            tapDown = t
            lastPress = t
            return nil
        }
        guard tapShift == code, let pressed = tapDown, t - pressed <= Self.tapWindow + 1e-6 else {
            resetTaps()
            return nil
        }
        tapDown = nil
        taps += 1
        guard taps >= Self.tapsNeeded else { return nil }
        resetTaps()
        let hand: Hand = code == Keys.leftShift ? .left : .right
        guard Keys.map.hand == nil else { return .handSet }
        guard takes() else { return .notTaken }
        if tapped == hand {
            stretch = nil
            return .same
        }
        let was = tapped
        tapped = hand
        stretch = nil
        odds.tapped(hand)
        return .on(hand, was: was)
    }

    private mutating func option(_ code: UInt16, flags: UInt64, at t: TimeInterval) -> Event? {
        guard code == Keys.leftOption else {
            optionLast = 0
            return nil
        }
        let pressed = flags & Self.optionFlag != 0
        guard pressed, !optionDown else {
            optionDown = pressed
            return nil
        }
        optionDown = true
        guard optionLast > 0, t - optionLast <= Self.tapWindow else {
            optionLast = t
            return nil
        }
        optionLast = 0
        return on && tapped == .left && Keys.map.hand == nil ? .switchOff : nil
    }

    mutating func anyKey() {
        resetTaps()
        optionLast = 0
    }

    mutating func key(_ code: UInt16, shortcut: Bool, at t: TimeInterval, takes: @autoclosure () -> Bool)
        -> (mark: Hand?, event: Event?) {
        down[code] = t
        if down.count > 8 { down = down.filter { t - $0.value < Self.stale } }
        ended = nil
        if !shortcut, let half = Self.half(code) { odds.key(on: half) }
        guard let hand = tapped else { return (nil, nil) }
        guard Keys.map.hand == nil, takes() else {
            ended = stretch
            tapped = nil
            odds.cut()
            return (nil, .off(.decoder))
        }
        if let half = Self.half(code), half != hand {
            if shortcut { return (nil, nil) }
            ended = stretch
            tapped = nil
            return (nil, .off(.otherHalfKey))
        }
        if stretch != nil {
            if !shortcut, Self.half(code) != nil {
                stretch?.keys += 1
                stretch?.lasted += 1
                if !KeyMap.codes[1].contains(code) { stretch?.offRow += 1 }
            } else if code == Keys.returnKey || code == Keys.keypadEnter {
                stretch?.lines += 1
            }
        }
        return (hand, nil)
    }

    mutating func goesIn(_ code: UInt16, shortcut: Bool, takes: @autoclosure () -> Bool, standing: (Int) -> [Bool],
                         ofOneHand: (Hand) -> Bool) -> Event? {
        guard odds.on, tapped == nil, !shortcut, let half = Self.half(code), Keys.map.hand == nil, takes() else { return nil }
        guard odds.add(on: half, home: KeyMap.codes[1].contains(code), after: standing(odds.run)), ofOneHand(half) else { return nil }
        tapped = half
        odds.recognised()
        stretch = Stretch(hand: half, run: odds.run, keys: odds.keys, offRow: odds.offRow)
        return .recognised(half)
    }

    var run: Int? { odds.on && (tapped == nil || stretch != nil) ? odds.run : nil }

    mutating func held(_ code: UInt16, at t: TimeInterval) { down[code] = t }

    mutating func keyUp(_ code: UInt16) { down[code] = nil }

    private func keyDown(at t: TimeInterval) -> Bool { down.contains { t - $0.value < Self.stale } }
}
