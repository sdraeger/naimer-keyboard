// In native text fields, the line is looked at again after a space, so that the app's own changes (a dash, a correction)
// are followed. Read into memory only.
import Foundation

final class LineCheck {
    static let settle: TimeInterval = 0.02
    static let again: TimeInterval = 0.03
    static let slower: TimeInterval = 0.1
    static let slowest: TimeInterval = 60
    static let late: TimeInterval = 0.18
    static let steady: TimeInterval = 0.05
    static let patience: TimeInterval = 0.5
    static let tries = 3
    static let askWait: TimeInterval = 0.1
    static let freshWait: TimeInterval = 0.3
    static let kept = 8
    static let longest = 4096
    static let most = 256

    enum Seen: Equatable {
        case shows(index: Int, start: Int)
        case other([Character])
        case unplaced
        case silent
    }

    struct Ask {
        var screens: [[Character]]
        var start: Int?
        var fresh = false
        fileprivate var run = 0
        fileprivate var field = 0
        init(_ screens: [[Character]], start: Int? = nil) {
            self.screens = screens
            self.start = start
        }
    }

    enum Step: Equatable { case none, seen, adopt([Character]) }

    private(set) var on = false
    private(set) var known = false
    private var echoed: [Character]?
    private var field = 0
    private var misses = 0
    private var run = -1
    private(set) var start: Int?
    private var shown: [(text: [Character], loose: Int)] = []
    private(set) var loose = 0
    private(set) var lost = 0
    private var changedAt: TimeInterval = -1000
    private var lateAt: TimeInterval?
    private var holdOff: TimeInterval = -1000
    private var other: (text: [Character], model: [Character])?
    private var behind = false
    private(set) var waitsFresh = false
    var count: (String) -> Void = { _ in }

    @discardableResult
    func reset(on want: Bool) -> Bool {
        let held = on && known && max(loose, lost) > 0
        on = want
        known = false
        echoed = nil
        field += 1
        misses = 0
        run = -1
        newRun()
        return held
    }

    private func newRun() {
        start = nil
        shown = []
        loose = 0
        lost = 0
        lateAt = nil
        other = nil
        behind = false
        waitsFresh = false
        if misses < Self.tries { holdOff = -1000 }
    }

    func note(_ s: [Character], run r: Int, now: TimeInterval) {
        guard on else { return }
        if r != run || s.isEmpty {
            run = r
            newRun()
        }
        guard !s.isEmpty, shown.last?.text != s else { return }
        let old = shown.last?.text ?? []
        let new = Self.loosened(0, old, s)
        loose = Self.loosened(loose, old, s)
        for i in shown.indices { shown[i].loose = Self.loosened(shown[i].loose, old, s) }
        lost = min(lost, s.count)
        shown.append((s, 0))
        if shown.count > Self.kept { shown.removeFirst() }
        if new > 0 { lateAt = now + Self.late }
        changedAt = now
        behind = false
        if misses < Self.tries { holdOff = -1000 }
    }

    func unseen(run r: Int) -> Int { on && known && r == run ? max(loose, lost) : 0 }

    func due(now: TimeInterval) -> TimeInterval? {
        guard on, !shown.isEmpty else { return nil }
        if start == nil || !known || loose > 0 || waitsFresh || other != nil || behind { return max(0, holdOff - now) }
        return lateAt.map { max(0, $0 - now) }
    }

    func wantFresh() -> Bool {
        guard on, known, !shown.isEmpty else { return false }
        waitsFresh = true
        holdOff = -1000
        return true
    }

    func freshOver() { waitsFresh = false }

    func ask() -> Ask? {
        guard on, !shown.isEmpty else { return nil }
        var a = Ask(shown.reversed().map(\.text), start: start)
        a.fresh = waitsFresh
        a.run = run
        a.field = field
        return a
    }

    func answered(_ s: Seen, _ a: Ask, now: TimeInterval) -> Step {
        guard on, a.field == field, a.run == run, let newest = shown.last?.text else { return .none }
        let still = a.screens.first == newest
        switch s {
        case .silent, .unplaced:
            count(s == .silent ? "line-look-silent" : "line-look-unplaced")
            misses += 1
            holdOff = now + min(Self.slowest, Self.slower * pow(2, Double(min(misses, 20) - 1)))
            guard misses >= Self.tries else { return .none }
            guard known, s == .unplaced else {
                let was = unseen(run: run)
                if known || misses == Self.tries { count("line-field-silent") }
                known = false
                echoed = nil
                other = nil
                behind = false
                waitsFresh = false
                return was > 0 ? .seen : .none
            }
            misses = 0
            holdOff = now + Self.slower
            lose(newest)
            return .none
        case let .shows(i, at):
            let text = a.screens[i]
            let was = unseen(run: run)
            misses = 0
            if !known {
                if let e = echoed, e != text { known = true } else { echoed = text }
            }
            start = at
            lost = 0
            other = nil
            holdOff = now + Self.again
            guard let k = shown.lastIndex(where: { $0.text == text }) else { return .none }
            loose = min(loose, shown[k].loose)
            if k == shown.count - 1 {
                count("line-look-same")
                behind = false
                if a.fresh { waitsFresh = false }
                if let l = lateAt, now >= l { lateAt = nil }
            } else {
                count("line-look-behind")
                if still && behind && now - changedAt >= Self.patience && known {
                    behind = false
                    return take(text, newest)
                }
                behind = still
            }
            return unseen(run: run) < was ? .seen : .none
        case let .other(f):
            count("line-look-other")
            misses = 0
            holdOff = now + Self.again
            guard known, still else { return .none }
            loose = max(loose, newest.count - Self.shared(newest, f).end)
            if let o = other, newest.starts(with: o.model), f.starts(with: o.text),
               Self.alike(f[o.text.count...], newest[o.model.count...]) {
                guard now - changedAt >= Self.steady else { return .none }
                other = nil
                return take(f, newest)
            }
            other = (f, newest)
            return .none
        }
    }

    private func take(_ f: [Character], _ newest: [Character]) -> Step {
        let (p, q) = Self.shared(newest, f)
        guard f.isEmpty || p + q > 0 && f.count - p - q <= Self.most else {
            lose(newest)
            return .none
        }
        return .adopt(f)
    }

    private func lose(_ newest: [Character]) {
        count("line-lost")
        lost = newest.count
        loose = 0
        other = nil
        behind = false
        lateAt = nil
        waitsFresh = false
    }

    func adopted(_ s: [Character], run r: Int, now: TimeInterval) {
        let at = start
        run = r
        newRun()
        guard !s.isEmpty else { return }
        start = at
        shown = [(s, 0)]
        changedAt = now
        lateAt = now + Self.late
    }

    func tookIn(_ s: [Character], run r: Int, now: TimeInterval) {
        guard on else { return }
        field += 1
        run = r
        newRun()
        note(s, run: r, now: now)
    }

    static func loosened(_ l: Int, _ old: [Character], _ new: [Character]) -> Int {
        var p = 0
        while p < old.count && p < new.count && old[p] == new[p] { p += 1 }
        var l = min(l, p)
        for i in p..<new.count {
            if isMark(new, i) {
                l = i + 1
            } else if i > 0 && new[i - 1] != " " && isMark(new, i - 1) {
                l = max(l, i)
            }
        }
        return l
    }

    static func isMark(_ s: [Character], _ i: Int) -> Bool {
        if s[i].isLetter || s[i].isNumber { return false }
        return !(i > 0 && s[i - 1].isLetter && unmarked(s[i]) == "'")
    }

    static func unmarked(_ c: Character) -> Character {
        switch c {
        case "\u{00A0}", "\u{202F}", "\u{2009}": return " "
        case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{02BC}", "\u{2039}", "\u{203A}": return "'"
        case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{00AB}", "\u{00BB}": return "\""
        default: return c
        }
    }

    static func alike(_ a: Character, _ b: Character) -> Bool {
        if a == b { return true }
        let x = unmarked(a), y = unmarked(b)
        return x == y || String(x).lowercased() == String(y).lowercased()
    }

    static func alike(_ a: ArraySlice<Character>, _ b: ArraySlice<Character>) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { alike($0, $1) }
    }

    static func shared(_ a: [Character], _ b: [Character]) -> (start: Int, end: Int) {
        let n = min(a.count, b.count)
        var p = 0
        while p < n && alike(a[p], b[p]) { p += 1 }
        var q = 0
        while q < n - p && alike(a[a.count - 1 - q], b[b.count - 1 - q]) { q += 1 }
        return (p, q)
    }

    static func ends(_ text: [Character], with s: [Character]) -> Int? {
        var i = text.count, units = 0
        for c in s.reversed() {
            while i > 0 && text[i - 1].isNewline {
                i -= 1
                units += text[i].utf16.count
            }
            guard i > 0, alike(text[i - 1], c) else { return nil }
            i -= 1
            units += text[i].utf16.count
        }
        return units
    }

    static func look(_ n: AboveNode, _ a: Ask, wait: TimeInterval = askWait) -> (seen: Seen, timedOut: Bool) {
        var timedOut = false
        guard let newest = a.screens.first, let c = n.caret(wait: wait, timedOut: &timedOut) else { return (.silent, timedOut) }
        let reads = a.screens.map { String($0).utf16.count }.max()! + 16
        var from = max(0, c.location - min(reads, longest))
        if let s = a.start, s < from, c.location - s <= longest { from = max(0, s) }
        var string = ""
        if c.location > from {
            guard let s = n.string(NSRange(location: from, length: c.location - from), wait: wait, timedOut: &timedOut)
            else { return (.silent, timedOut) }
            string = s
        }
        let text = Array(string)
        for (i, s) in a.screens.enumerated() {
            guard let units = ends(text, with: s) else { continue }
            if i > 0 && (a.start.map { $0 != c.location - units } ?? (ends(newest, with: s) != nil)) { continue }
            return (.shows(index: i, start: c.location - units), timedOut)
        }
        guard c.length == 0 else { return (.silent, timedOut) }
        guard let s = a.start, s >= from, s <= c.location else { return (.unplaced, timedOut) }
        let f = Array(AboveText.slice(string, s - from, c.location - from))
        if f.contains(where: { $0 == "\u{FFFC}" || $0.isNewline }) { return (.unplaced, timedOut) }
        if f.count > newest.count, alike(f[..<newest.count], newest[...]), f[newest.count...].allSatisfy(\.isLetter) {
            return (.shows(index: 0, start: s), timedOut)
        }
        return (.other(f), timedOut)
    }
}

enum FieldKey: Equatable {
    case types
    case deletes
    case pastes
    case undoes
    case selects
    case moves
    case ends
    case keeps
    case other

    static let caretKeys: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]

    static func of(keyCode: UInt16, modifiers m: Modifiers, character: Character?) -> FieldKey {
        let command = m.contains(.command), control = m.contains(.control), option = m.contains(.option)
        let shift = m.contains(.shift)
        if keyCode == Keys.returnKey || keyCode == Keys.keypadEnter { return command || control ? .other : .ends }
        if caretKeys.contains(keyCode) { return control ? .other : shift ? .selects : .moves }
        if keyCode == Keys.backspace || keyCode == Keys.forwardDelete { return command && control ? .other : .deletes }
        if keyCode == Keys.escape { return .moves }
        if command && !control {
            switch keyCode {
            case 0: return shift || option ? .other : .selects
            case 8: return shift || option ? .other : .keeps
            case 9: return .pastes
            case 7: return shift || option ? .other : .deletes
            case 6: return option ? .other : .undoes
            default: return .other
            }
        }
        if control && !command && !option {
            switch keyCode {
            case 0, 14, 11, 3, 45, 35: return .moves
            case 4, 2, 40: return .deletes
            case 16, 17, 31: return .pastes
            default: return .other
            }
        }
        if command || control || keyCode == 48 { return .other }
        return character != nil ? .types : .other
    }
}

final class FieldLine {
    static let quiet: TimeInterval = 0.06
    static let most = AboveText.limit

    enum Selection: Equatable { case none, maybe, seen }

    struct Step: Equatable {
        var drop = false
        var read = false
        var finish = false
        var box = false
    }

    private(set) var on = false
    private(set) var readable = false
    private var known: [Character]?
    private var since: [Character] = []
    private(set) var selection: Selection = .none
    private(set) var moment = 0
    private var boxHeld = false
    private var ending = false
    private var skipEnd = false
    private var deleted = false
    private var clicked = false

    var before: [Character]? {
        if let k = known { return k + since }
        return since.isEmpty ? nil : since
    }

    var forRequest: (before: [Character], after: [Character])? {
        guard on else { return nil }
        return (Array((before ?? []).suffix(Self.most)), [])
    }

    static func applies(bar: Bool, termBox: Bool, terminal: Bool) -> Bool { !bar && !termBox && !terminal }

    static func hears(byShifts: Bool, composing: Bool) -> Bool { !byShifts || composing }

    func reset(on: Bool, readable: Bool, box: Bool = false) {
        self.on = on
        self.readable = on && readable
        known = on ? [] : nil
        since = []
        selection = .none
        moment += 1
        boxHeld = on && box
        ending = false
        skipEnd = false
        deleted = false
        clicked = false
    }

    func landed(box: Bool) { if on { boxHeld = box } }

    private func unknown(_ s: inout Step, composing: Bool) {
        known = nil
        since = []
        skipEnd = composing
        s.read = readable
        if boxHeld {
            s.box = true
            boxHeld = false
        }
    }

    private func typedOver(_ s: inout Step) {
        s.drop = true
        if selection == .maybe { known = nil }
        since = []
        selection = .none
        if boxHeld {
            s.box = true
            boxHeld = false
        }
    }

    func key(_ k: FieldKey, composing: Bool) -> Step {
        guard on else { return Step() }
        moment += 1
        var s = Step()
        switch k {
        case .types:
            if selection != .none { typedOver(&s) }
        case .deletes:
            if selection != .none {
                typedOver(&s)
            } else if !composing {
                unknown(&s, composing: false)
                deleted = true
            }
        case .pastes:
            if selection != .none { typedOver(&s) }
            unknown(&s, composing: composing)
        case .undoes, .other:
            if k == .undoes { selection = .none }
            unknown(&s, composing: composing)
        case .selects:
            unknown(&s, composing: composing)
            selection = .maybe
        case .moves:
            unknown(&s, composing: composing)
            selection = .none
        case .ends:
            selection = .none
            if composing {
                ending = true
            } else {
                s.finish = true
                known = []
                since = []
            }
        case .keeps:
            break
        }
        return s
    }

    func passed(_ c: Character?) -> Step {
        guard on else { return Step() }
        var s = Step()
        if let c { since = Array((since + [c]).suffix(Self.most)) } else { unknown(&s, composing: false) }
        return s
    }

    func tookIn(_ c: [Character]) {
        guard on else { return }
        if since.suffix(c.count).elementsEqual(c) {
            since.removeLast(c.count)
        } else if since.isEmpty, let k = known, k.suffix(c.count).elementsEqual(c) {
            known = Array(k.dropLast(c.count))
        } else {
            known = nil
            since = []
        }
    }

    func lost() -> Step {
        guard on else { return Step() }
        moment += 1
        var s = Step()
        unknown(&s, composing: false)
        return s
    }

    func click(selecting: Bool) -> Step {
        guard on else { return Step() }
        moment += 1
        var s = Step()
        unknown(&s, composing: false)
        selection = selecting ? .maybe : .none
        clicked = true
        return s
    }

    func ended(_ screen: [Character]) -> Step {
        guard on else { return Step() }
        if ending {
            ending = false
            skipEnd = false
            known = []
            since = []
            return Step()
        }
        if skipEnd {
            skipEnd = false
            return Step()
        }
        since = Array((since + screen).suffix(Self.most))
        return known == nil && readable ? Step(read: true) : Step()
    }

    func found(at: Int, before b: [Character], after a: [Character], selected: Bool?, count: Int?) -> Step {
        guard on, readable, at == moment else { return Step() }
        var s = Step()
        known = Array(b.suffix(Self.most))
        since = []
        if let selected { selection = selected ? .seen : .none }
        if count == 0 && selected != true {
            if deleted { s.drop = true } else if clicked { s.finish = true }
        }
        deleted = false
        clicked = false
        return s
    }

    func unread(at: Int) {
        guard on, readable, at == moment else { return }
        readable = false
    }
}
