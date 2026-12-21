// The text standing in a browser's address bar or search box, with the caret's place, for the decoder, in memory only.
import Foundation

public enum BarField {
    public static let apps: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
                                           "org.mozilla.nightly"]
    public static let roles: Set<String> = ["AXTextField", "AXComboBox"]
    public static let suggestions: Set<String> = ["AXStaticText", "AXMenuItem", "AXRow", "AXCell"]
    static let addressId = "urlbar-input"

    public enum Kind: String {
        case address, search, line
    }

    public static func kind(role: String, subrole: String?, id: String?) -> Kind {
        if id == addressId { return .address }
        return role == "AXComboBox" || subrole == "AXSearchField" ? .search : .line
    }

    static let wholeMost = 4000
    static let around = 2000

    public static func read(_ n: AboveNode, wait: TimeInterval, timedOut: inout Bool) -> BarRead? {
        guard let o = n.ownText(most: wholeMost, wait: wait, timedOut: &timedOut) else { return nil }
        if o.count == 0 { return BarRead(before: [], after: [], whole: true) }
        guard let c = o.caret, c.count == o.count, c.location >= 0, c.length >= 0, c.location + c.length <= c.count
        else { return nil }
        let end = c.location + c.length
        if let t = o.text {
            guard t.utf16.count == c.count else { return nil }
            return BarRead(before: Array(AboveText.slice(t, 0, c.location)), after: Array(AboveText.slice(t, end, c.count)),
                           whole: true)
        }
        let from = max(0, c.location - around)
        var before = "", after = ""
        if c.location > from {
            guard let s = n.string(NSRange(location: from, length: c.location - from), wait: wait, timedOut: &timedOut),
                  s.utf16.count == c.location - from else { return nil }
            before = s
        }
        if c.count > end {
            let to = min(c.count, end + around)
            guard let s = n.string(NSRange(location: end, length: to - end), wait: wait, timedOut: &timedOut),
                  s.utf16.count == to - end else { return nil }
            after = s
        }
        guard n.caret(wait: wait, timedOut: &timedOut) == c else { return nil }
        return BarRead(before: Array(before), after: Array(after), whole: from == 0)
    }
}

public struct BarRead: Equatable {
    public var before: [Character]
    public var after: [Character]
    public var whole: Bool

    public init(before: [Character], after: [Character], whole: Bool = true) {
        self.before = before
        self.after = after
        self.whole = whole
    }
}

public final class BarText {
    public enum Seen: String {
        case found
        case same
        case folded
        case behind
        case placed
        case differs
        case replaced
        case taken
        case lost
        case stale
        case unread
    }

    static let settle: TimeInterval = 0.05
    static let looks: [TimeInterval] = [settle, 0.15, 0.3, last]
    static let last: TimeInterval = 1
    static let again: TimeInterval = 0.1
    static let agains = 3
    static let pastKept = 16
    static let screensKept = 4
    static let beforeMost = 400
    static let afterMost = 200
    static let pieceMost = 120

    private typealias Text = (text: [Character], whole: Bool)

    public private(set) var on = false
    private var left: Text? { didSet { sent = nil } }
    private var right: [Character]? { didSet { sent = nil } }
    private var unsure = false
    private var doubt: Text?
    private var screens: [[Character]] = []
    private var run = -1
    private var past: [(left: Text, screen: [Character], until: TimeInterval)] = []
    private var was: (before: [(left: Text, screen: [Character], until: TimeInterval)], after: [Character])?
    private var changedAt: TimeInterval = 0
    private var lookUntil: TimeInterval = 0
    public private(set) var stamp = 0
    private var dues: [TimeInterval] = []
    private var tries = 0
    private var sent: (before: [Character], after: [Character])?

    public init() {}

    public var known: Bool { on && left != nil && !unsure }

    public func since(_ now: TimeInterval) -> TimeInterval { now - changedAt }

    public var knownBefore: [Character]? {
        guard known, let l = left, l.whole else { return nil }
        return l.text
    }

    public func enter(now: TimeInterval) {
        on = true
        forget()
        was = nil
        changed(now)
        dues = [now] + dues
        lookUntil = now + Self.last
    }

    public func leave() {
        guard on || left != nil || right != nil || !screens.isEmpty else { return }
        on = false
        forget()
        was = nil
        screens = []
        run = -1
        stamp += 1
        dues = []
    }

    public func moved(now: TimeInterval) {
        guard on else { return }
        if let l = left, !unsure {
            keep(l, screens.last ?? [], now)
            was = (past, right ?? [])
        }
        forget()
        changed(now)
        lookUntil = now + Self.last
    }

    public func check(now: TimeInterval) {
        guard on, dues.isEmpty else { return }
        dues = [now]
    }

    public func key(_ character: Character?, emptied: Bool, now: TimeInterval) {
        if emptied { return }
        if let c = character { passed(c, now: now) } else { moved(now: now) }
    }

    public func passed(_ c: Character, now: TimeInterval) {
        guard on else { return }
        guard let l = left, !unsure else {
            moved(now: now)
            return
        }
        keep(l, [], now)
        left = (l.text + [c], l.whole)
        changed(now, sure: now >= lookUntil)
    }

    public func typed(run r: Int, _ screen: [Character], now: TimeInterval) {
        guard on else { return }
        if r != run {
            screens = []
            run = r
            doubt = nil
        }
        guard screens.last != screen else { return }
        if let l = left { keep(l, screens.last ?? [], now) }
        screens.append(screen)
        if screens.count > Self.screensKept { screens.removeFirst() }
        changed(now)
    }

    public func tookIn(_ c: [Character], now: TimeInterval) {
        guard on else { return }
        if let l = left, !unsure, l.text.suffix(c.count).elementsEqual(c) {
            keep(l, screens.last ?? [], now)
            left = (Array(l.text.dropLast(c.count)), l.whole)
            screens = []
            changed(now, sure: now >= lookUntil)
        } else {
            screens = []
            moved(now: now)
        }
    }

    public func ended(_ screen: [Character], now: TimeInterval) {
        guard on else { return }
        if let l = left {
            if unsure {
                forget()
            } else {
                keep(l, screens.last ?? [], now)
                if !screen.isEmpty { left = (l.text + screen, l.whole) }
            }
        }
        doubt = nil
        screens = []
        run = -1
        changed(now, sure: now >= lookUntil)
    }

    private func changed(_ now: TimeInterval, sure: Bool = true) {
        stamp += 1
        tries = 0
        changedAt = now
        lookUntil = sure ? 0 : now + Self.last
        dues = Self.looks.map { now + $0 }
    }

    private func forget() {
        left = nil
        right = nil
        doubt = nil
        unsure = false
        past = []
    }

    private func keep(_ l: Text, _ screen: [Character], _ now: TimeInterval) {
        past.removeAll { $0.until < now - Self.last }
        past.append((l, screen, now))
        if past.count > Self.pastKept { past.removeFirst() }
    }

    public var nextLook: TimeInterval? { on ? dues.first : nil }

    public func begins(now: TimeInterval) -> Int {
        dues.removeAll { $0 <= now + 0.005 }
        return stamp
    }

    public func putOff(until t: TimeInterval) {
        dues.removeAll { $0 <= t }
        dues.insert(t, at: 0)
    }

    public func answered(_ r: BarRead?, stamp s: Int, other: Bool, now: TimeInterval) -> Seen {
        guard on, s == stamp else { return .stale }
        if other {
            forget()
            was = nil
        }
        guard let r else {
            lookAgain(now)
            return .unread
        }
        let late = now - changedAt >= Self.last - 0.01
        let screen = screens.last ?? []
        if let l = left {
            let there: Text = (r.before, r.whole)
            if Self.agree((l.text + screen, l.whole), there) {
                settled(now)
                right = r.after
                return .same
            }
            if r.before.count == l.text.count + screen.count || (!l.whole && !r.whole && r.before.count >= screen.count),
               zip(r.before.reversed(), (l.text + screen).reversed()).allSatisfy({ FieldWords.fold($0) == FieldWords.fold($1) }) {
                settled(now)
                left = (Array(r.before.dropLast(screen.count)), r.whole)
                right = r.after
                return .folded
            }
            if !late, past.contains(where: { $0.until >= now - Self.last && Self.agree(($0.left.text + $0.screen, $0.left.whole), there) })
                || onTheWay(r, l, screen, now) {
                lookAgain(now)
                return .behind
            }
            if screen.isEmpty {
                take(there, r.after)
                lookAgain(now)
                return .replaced
            }
        } else if screen.isEmpty {
            if let w = was, w.after == r.after, now - changedAt < Self.looks[1] - 0.01,
               w.before.contains(where: { Self.agree(($0.left.text + $0.screen, $0.left.whole), (r.before, r.whole)) }) {
                return .behind
            }
            was = nil
            take((r.before, r.whole), r.after)
            return .found
        }
        guard let f = place(r) else {
            unsure = true
            if late { forget() }
            lookAgain(now)
            return .lost
        }
        let first = left == nil
        if let d = doubt, Self.agree(d, f.left) {
            take(f.left, r.after)
            lookAgain(now)
            return f.taken ? .taken : first ? .placed : .replaced
        }
        if first && f.newest && !f.taken {
            take(f.left, r.after)
            lookAgain(now)
            return .placed
        }
        doubt = f.left
        unsure = !first
        lookAgain(now)
        return first ? .behind : .differs
    }

    public func nowhere(stamp s: Int, now: TimeInterval) {
        guard on, s == stamp else { return }
        forget()
        lookAgain(now)
    }

    private func take(_ l: Text, _ after: [Character]) {
        left = l
        right = after
        doubt = nil
        unsure = false
        past = []
        lookUntil = changedAt + Self.last
    }

    private func settled(_ now: TimeInterval) {
        doubt = nil
        unsure = false
        past = []
        was = nil
        tries = 0
        if now >= lookUntil { dues = [] }
    }

    private func lookAgain(_ now: TimeInterval) {
        guard dues.isEmpty else { return }
        if now < changedAt + Self.last - 0.01 {
            dues = [changedAt + Self.last]
        } else if tries < Self.agains {
            tries += 1
            dues = [now + Self.again]
        }
    }

    private func onTheWay(_ r: BarRead, _ l: Text, _ screen: [Character], _ now: TimeInterval) -> Bool {
        guard !past.isEmpty else { return false }
        func starts(_ a: Text, _ s: [Character]) -> Bool {
            let n = r.before.count
            guard a.whole, r.whole, n < a.text.count + s.count else { return false }
            return n <= a.text.count ? a.text.starts(with: r.before)
                : r.before.starts(with: a.text) && s.starts(with: r.before.dropFirst(a.text.count))
        }
        return starts(l, screen) || past.contains { $0.until >= now - Self.last && starts($0.left, $0.screen) }
    }

    private func place(_ r: BarRead) -> (left: Text, newest: Bool, taken: Bool)? {
        for (i, sc) in screens.reversed().enumerated() where !sc.isEmpty && Self.ends(r.before, with: sc) {
            return ((Array(r.before.dropLast(sc.count)), r.whole), i == 0, false)
        }
        guard let newest = screens.last, !newest.isEmpty else { return nil }
        if r.before.count >= newest.count,
           zip(r.before.suffix(newest.count), newest).allSatisfy({ FieldWords.fold($0) == FieldWords.fold($1) }) {
            return ((Array(r.before.dropLast(newest.count)), r.whole), true, false)
        }
        if r.whole, !r.before.isEmpty, r.before.count < newest.count, Self.ends(newest, with: r.before) {
            return (([], true), true, true)
        }
        return nil
    }

    private static func ends(_ a: [Character], with b: [Character]) -> Bool {
        a.count >= b.count && a.suffix(b.count).elementsEqual(b)
    }

    private static func agree(_ a: Text, _ b: Text) -> Bool {
        if a.whole && b.whole { return a.text == b.text }
        if a.whole && a.text.count < b.text.count || b.whole && b.text.count < a.text.count { return false }
        let n = min(a.text.count, b.text.count)
        return a.text.suffix(n).elementsEqual(b.text.suffix(n))
    }

    public var forRequest: (before: [Character], after: [Character])? {
        guard known, let l = left else { return nil }
        if let s = sent { return s }
        let s = (before: Self.nearestBefore(Self.plain(Array(l.text.suffix(3 * Self.beforeMost)))),
                 after: Self.nearestAfter(Self.plain(Array((right ?? []).prefix(3 * Self.afterMost)))))
        sent = s
        return s
    }

    static func plain(_ s: [Character]) -> [Character] {
        if s.allSatisfy({ isPlain($0) }) { return s }
        var out: [Character] = []
        var gap = false
        for c in s {
            if let p = plain(c) {
                if gap && p == [" "] { continue }
                out += p
                gap = false
            } else if !gap {
                if out.last != " " { out.append(" ") }
                gap = true
            }
        }
        return out
    }

    private static func isPlain(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && (c == "\n" || (c.unicodeScalars.first!.value >= 32 && c.unicodeScalars.first!.value < 127))
    }

    static func plain(_ c: Character) -> [Character]? {
        if isPlain(c) { return [c] }
        switch c {
        case "\r\n", "\r", "\u{2028}", "\u{2029}": return ["\n"]
        case "\t", "\u{00A0}", "\u{202F}", "\u{3000}", "\u{2000}"..."\u{200A}": return [" "]
        case "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}": return []
        case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{02BC}", "\u{00B4}", "\u{2032}": return ["'"]
        case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{00AB}", "\u{00BB}", "\u{2033}": return ["\""]
        case "\u{2010}"..."\u{2015}", "\u{2212}": return ["-"]
        case "\u{2026}": return [".", ".", "."]
        case "\u{00DF}": return ["s", "s"]
        case "\u{00E6}": return ["a", "e"]
        case "\u{00C6}": return ["A", "E"]
        case "\u{0153}": return ["o", "e"]
        case "\u{0152}": return ["O", "E"]
        case "\u{00F8}": return ["o"]
        case "\u{00D8}": return ["O"]
        case "\u{0142}": return ["l"]
        case "\u{0141}": return ["L"]
        case "\u{0111}": return ["d"]
        case "\u{0131}": return ["i"]
        default: break
        }
        let f = Array(String(c).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil))
        return !f.isEmpty && f.allSatisfy(isPlain) ? f : nil
    }

    static func nearestBefore(_ s: [Character]) -> [Character] {
        var from = s.count
        var i = s.count
        while i > 0 {
            var a = i
            while a > 0 && !s[a - 1].isWhitespace { a -= 1 }
            if i - a > pieceMost {
                if from == s.count {
                    let lo = i - pieceMost
                    let marks = "/?&=#+_.-%"
                    var cut = (lo..<i).first { marks.contains(s[$0]) }.map { $0 + 1 } ?? lo
                    while cut < i && marks.contains(s[cut]) { cut += 1 }
                    from = cut < i ? cut : lo
                }
                break
            }
            if s.count - a > beforeMost { break }
            from = a
            while a > 0 && s[a - 1].isWhitespace { a -= 1 }
            i = a
        }
        while from < s.count && s[from].isWhitespace { from += 1 }
        return Array(s[from...])
    }

    static func nearestAfter(_ s: [Character]) -> [Character] {
        var t = s
        if t.count > afterMost {
            var n = afterMost
            while n > 0 && !t[n].isWhitespace { n -= 1 }
            t = Array(t[..<(n > 0 ? n : afterMost)])
        }
        while let l = t.last, l.isWhitespace { t.removeLast() }
        return t
    }
}
