// The document the typist writes into: the app's text field, or a stand-in.
import Foundation

protocol TextClient: AnyObject {
    func setMarkedText(_ text: String, chosen: [Range<Int>])
    func insertText(_ text: String)
    var bundleID: String? { get }
}

enum KeyResult: Equatable { case handled, passThrough }

struct ComposerSettings {
    var maxWords = 12
    var keepWords = 4
    var contextChars = 80
    var maxChars = 400
    var decodeWait: TimeInterval = 0.05
    var commitWait: TimeInterval = 0.15
    var alternativesWait: TimeInterval = 0.4
    var alternativesCount = 6
    var nextAlternativeKey: UInt16 = Keys.forwardDelete
    var enterAlsoReachesApp = false
    var wordBackspaceDeletesOneCharacter = true
}

final class Composer {
    var client: TextClient?
    let decoder: DecoderClient
    var settings: ComposerSettings
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var onLatency: ((Double, Bool) -> Void)?
    var onCount: ((StaticString) -> Void)?

    private(set) var typed: [Character] = []
    private(set) var shown: [Character] = []
    private var literal: [Int: String] = [:]
    private var chosen: [Chosen] = []
    private var ctxTyped: [Character] = []
    private var ctxText: [Character] = []
    private var generation = 0
    private var decodedGeneration = 0
    private var keyTime: TimeInterval = 0
    private var cycle: Cycle?

    struct Chosen { var range: Range<Int>; var text: [Character] }
    struct Cycle { var range: Range<Int>; var keys: [Character]; var options: [[Character]]; var index: Int }

    init(decoder: DecoderClient, settings: ComposerSettings = ComposerSettings()) {
        self.decoder = decoder
        self.settings = settings
    }

    var isComposing: Bool { !typed.isEmpty }
    var shownText: String { String(shown) }

    func handle(_ key: KeyInput) -> KeyResult {
        keyTime = now()
        let m = key.modifiers
        let shortcut = m.intersection(.shortcut)
        if !shortcut.isEmpty {
            if isComposing && isBackspace(key, shortcut) {
                if settings.wordBackspaceDeletesOneCharacter { deleteLast() } else { deleteWord() }
                return .handled
            }
            return passThrough()
        }
        switch key.keyCode {
        case Keys.backspace:
            guard isComposing else { return passThrough() }
            deleteLast()
            return .handled
        case settings.nextAlternativeKey:
            guard isComposing else { return passThrough() }
            nextAlternative()
            return .handled
        case Keys.returnKey, Keys.keypadEnter:
            guard isComposing else { return passThrough() }
            commitAll(keepContext: false)
            return settings.enterAlsoReachesApp ? .passThrough : .handled
        case Keys.space:
            guard isComposing else { return passThrough() }
            add(" ", allowed: nil)
            return .handled
        default:
            break
        }
        if m.contains(.function) { return passThrough() }
        if let k = Keys.map.home[key.keyCode] {
            add(k, allowed: m.contains(.shift) ? Keys.map.shiftedColumns[k] : nil)
            return .handled
        }
        guard let c = key.character else { return passThrough() }
        if !isComposing && !c.isLetter { return passThrough() }
        if let k = Keys.map.keyOf[c] { add(k, allowed: String(c)) } else { add(c, allowed: nil) }
        return .handled
    }

    func modifiersChanged(_ m: Modifiers) {
        guard isComposing else { return }
        if m.contains(.command) || (m.contains(.control) && client?.bundleID != "com.apple.Terminal") {
            keyTime = now()
            commitAll(keepContext: false)
        }
    }

    private func isBackspace(_ key: KeyInput, _ shortcut: Modifiers) -> Bool {
        if key.keyCode == Keys.backspace { return shortcut.isEmpty || shortcut == .option }
        return key.keyCode == Keys.w && shortcut == .control && client?.bundleID == "com.apple.Terminal"
    }

    private func passThrough() -> KeyResult {
        commitAll(keepContext: false)
        return .passThrough
    }

    private func add(_ c: Character, allowed: String?) {
        if typed.count >= settings.maxChars { commitAll(keepContext: true) }
        typed.append(c)
        shown.append(allowed?.first ?? c)
        if let a = allowed, !a.isEmpty { literal[typed.count - 1] = a }
        changed()
    }

    private func deleteLast() {
        let p = typed.count - 1
        typed.removeLast()
        shown.removeLast()
        literal[p] = nil
        chosen.removeAll { $0.range.contains(p) }
        if let c = cycle, c.range.upperBound > p { cycle = nil }
        if typed.isEmpty { endComposition() } else { changed() }
    }

    private func deleteWord() {
        var i = typed.count
        while i > 0 && typed[i - 1] == " " { i -= 1 }
        while i > 0 && typed[i - 1] != " " { i -= 1 }
        typed.removeSubrange(i...)
        shown.removeSubrange(i...)
        literal = literal.filter { $0.key < i }
        chosen.removeAll { $0.range.upperBound > i }
        if let c = cycle, c.range.upperBound > i { cycle = nil }
        if typed.isEmpty { endComposition() } else { changed() }
    }

    static func words(_ s: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < s.count {
            if s[i] == " " { i += 1; continue }
            var j = i
            while j < s.count && s[j] != " " { j += 1 }
            out.append(i..<j)
            i = j
        }
        return out
    }

    private func nextAlternative() {
        guard let r = Self.words(typed).last else { return }
        let keys = Array(typed[r])
        if var c = cycle, c.range == r, c.keys == keys {
            c.index = (c.index + 1) % c.options.count
            cycle = c
            choose(r, c.options[c.index])
            return
        }
        let before = chosen
        chosen.removeAll { $0.range.overlaps(r) }
        let req = request()
        let base = ctxTyped.count
        let found = decoder.alternatives(req, start: base + r.lowerBound, end: base + r.upperBound,
                                         n: settings.alternativesCount, wait: settings.alternativesWait) ?? []
        var options: [[Character]] = []
        for a in found {
            let o = enforce(Array(a), in: r)
            if o.count == r.count && !options.contains(o) { options.append(o) }
        }
        let current = Array(shown[r])
        if !options.contains(current) { options.insert(current, at: 0) }
        guard options.count > 1, let i = options.firstIndex(of: current) else {
            chosen = before
            onCount?("no-alternative")
            return
        }
        let next = (i + 1) % options.count
        cycle = Cycle(range: r, keys: keys, options: options, index: next)
        choose(r, options[next])
    }

    private func choose(_ r: Range<Int>, _ text: [Character]) {
        chosen.removeAll { $0.range.overlaps(r) }
        chosen.append(Chosen(range: r, text: text))
        shown.replaceSubrange(r, with: text)
        changed()
    }

    private func request() -> DecodeRequest {
        var fixed: [Int: String] = [:]
        for (i, c) in ctxText.enumerated() { fixed[i] = String(c) }
        let base = ctxTyped.count
        for (p, a) in literal { fixed[base + p] = a }
        for ch in chosen { for (k, c) in zip(ch.range, ch.text) { fixed[base + k] = String(c) } }
        return DecodeRequest(typed: ctxTyped + typed, fixed: fixed)
    }

    private func enforce(_ text: [Character], in r: Range<Int>) -> [Character] {
        guard text.count == r.count else { return Array(shown[r]) }
        var out = text
        for (i, p) in r.enumerated() {
            if let a = literal[p] {
                out[i] = Self.pick(out[i], from: a)
            } else if let set = Keys.map.candidates[typed[p]] {
                if !set.contains(out[i]) { out[i] = typed[p] }
            } else {
                out[i] = typed[p]
            }
        }
        for ch in chosen {
            for (k, c) in zip(ch.range, ch.text) where r.contains(k) { out[k - r.lowerBound] = c }
        }
        return out
    }

    static func pick(_ c: Character, from allowed: String) -> Character {
        if allowed.count == 1 { return allowed.first! }
        if allowed.contains(c) { return c }
        let s = Keys.shift(c)
        return allowed.contains(s) ? s : allowed.first!
    }

    private func changed() {
        generation += 1
        decode()
    }

    private func decode() {
        let gen = generation
        let text = decoder.decode(request(), wait: settings.decodeWait) { [weak self] late in
            self?.arrived(late, gen, late: true)
        }
        if let text { arrived(text, gen, late: false) } else { show() }
    }

    private func arrived(_ text: String, _ gen: Int, late: Bool) {
        guard gen == generation, isComposing else { return }
        let all = Array(text)
        guard all.count == ctxTyped.count + typed.count else {
            onCount?("bad-length")
            show()
            return
        }
        shown = enforce(Array(all[ctxTyped.count...]), in: 0..<typed.count)
        decodedGeneration = gen
        onLatency?((now() - keyTime) * 1000, late)
        commitOldWords()
        show()
    }

    func refresh() {
        if isComposing { changed() }
    }

    private func show() {
        client?.setMarkedText(String(shown), chosen: chosen.map(\.range))
    }

    private func commitOldWords() {
        let spans = Self.words(typed)
        guard spans.count > settings.maxWords, settings.keepWords > 0 else { return }
        let cut = spans[spans.count - settings.keepWords].lowerBound
        client?.insertText(String(shown[..<cut]))
        addContext(Array(typed[..<cut]), Array(shown[..<cut]))
        typed.removeFirst(cut)
        shown.removeFirst(cut)
        literal = Dictionary(uniqueKeysWithValues: literal.compactMap { $0.key >= cut ? ($0.key - cut, $0.value) : nil })
        chosen = chosen.compactMap {
            $0.range.lowerBound >= cut ? Chosen(range: ($0.range.lowerBound - cut)..<($0.range.upperBound - cut), text: $0.text) : nil
        }
        if let c = cycle, c.range.lowerBound >= cut {
            cycle = Cycle(range: (c.range.lowerBound - cut)..<(c.range.upperBound - cut), keys: c.keys, options: c.options, index: c.index)
        } else {
            cycle = nil
        }
        generation += 1
        decodedGeneration = generation
        onCount?("commit-old-words")
    }

    func commitAll(keepContext: Bool) {
        guard isComposing else {
            if !keepContext { clearContext() }
            return
        }
        if decodedGeneration != generation,
           let text = decoder.decode(request(), wait: settings.commitWait, late: nil),
           text.count == ctxTyped.count + typed.count {
            shown = enforce(Array(Array(text)[ctxTyped.count...]), in: 0..<typed.count)
            show()
        }
        client?.insertText(String(shown))
        if keepContext { addContext(typed, shown) } else { clearContext() }
        reset()
        onCount?("commit")
    }

    private func endComposition() {
        client?.setMarkedText("", chosen: [])
        reset()
    }

    private func reset() {
        typed = []
        shown = []
        literal = [:]
        chosen = []
        cycle = nil
        generation += 1
        decodedGeneration = generation
    }

    private func addContext(_ t: [Character], _ s: [Character]) {
        ctxTyped += t
        ctxText += s
        if ctxTyped.count > settings.contextChars {
            var cut = ctxTyped.count - settings.contextChars
            while cut < ctxTyped.count && ctxTyped[cut - 1] != " " { cut += 1 }
            ctxTyped.removeFirst(cut)
            ctxText.removeFirst(cut)
        }
    }

    private func clearContext() {
        ctxTyped = []
        ctxText = []
    }
}
