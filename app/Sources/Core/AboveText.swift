// The text shown above the field you type in, read through Accessibility for the decoder, kept in memory only.
// Never in password fields, password managers or sign-in prompts (the lists below).
import Foundation
import ApplicationServices

public enum AboveText {
    public static let limit = 1500
    public static let little = 200
    static let wholeMax = 200_000
    public static let budget: TimeInterval = 0.15
    public static let perAsk: TimeInterval = 0.05
    static let maxDepth = 64

    public static let hardNever: Set<String> = [
        "com.1password.1password", "com.1password.1password-launcher", "com.1password.browser-support",
        "com.1password.safari", "com.agilebits.onepassword", "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx", "com.agilebits.onepassword4", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.apple.Passwords.MenuBarExtra", "com.bitwarden.desktop", "com.bitwarden.desktop.helper",
        "me.proton.pass.electron", "me.proton.pass.catalyst", "com.keepersecurity.passwordmanager",
        "com.callpod.keepermac.lite", "com.keepersecurity.safari.keeperfill", "com.nordsec.nordpass",
        "com.nordpass.safari.app.password.manager", "com.sibersystems.RoboFormMac", "com.SiberSystems.RoboForm",
        "in.sinew.Enpass-Desktop", "com.markmcguill.strongbox", "org.keepassxc.keepassxc", "com.keepassium.ios",
        "com.keepassium.ios.pro", "com.hicknhacksoftware.MacPass", "com.lastpass.lastpassmacdesktop",
        "com.lastpass.LastPass", "com.lastpass.lastpassforsafari", "com.dashlane.Dashlane", "com.dashlane.dashlanephonefinal",
        "com.outercorner.Secrets", "pw.buttercup.desktop", "com.safeincloud.Safe-In-Cloud.OSX", "com.passbolt.safari",
        "com.zoho.vault.mac", "com.keepsolid.passwarden", "com.app77.pwsafemac",
        "io.ente.auth.mac", "com.yubico.yubioath", "com.zoho.iamlogin",
        "com.ledger.live", "com.ledger.live.helper", "io.trezor.TrezorSuite", "Electrum", "com.sparrowwallet.sparrow",
        "zksnacks.wasabiwallet", "org.bitcoinfoundation.Bitcoin-Qt", "io.atomicwallet",
        "com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.ScreenSaver.Engine",
        "com.apple.LocalAuthentication.UIAgent", "com.apple.CoreAuthentication.UIAgent", "com.jacknaimer.naimer-keyboard"]
    static let neverPrefixes = ["com.1password.", "com.agilebits.", "com.apple.passwords.", "me.proton.pass.",
                                "com.keepassium.", "com.lastpass.", "com.sibersystems.roboform"]
    public static let defaultNever: [String] = hardNever.sorted()

    public static func allowed(_ bundle: String?, never: Set<String>) -> Bool {
        guard let b = bundle, !b.isEmpty else { return false }
        if hardNever.contains(b) || never.contains(b) { return false }
        let l = b.lowercased()
        return !neverPrefixes.contains { l.hasPrefix($0) }
    }

    public static func secure(role: String?, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    static let skipped: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuItem", "AXToolbar",
        "AXTabGroup", "AXRadioButton", "AXRadioGroup", "AXCheckBox", "AXSlider", "AXScrollBar", "AXImage",
        "AXIncrementor", "AXDisclosureTriangle", "AXProgressIndicator", "AXBusyIndicator", "AXColorWell", "AXSplitter",
        "AXGrowArea", "AXRuler", "AXRulerMarker", "AXHandle", "AXSecureTextField", "AXComboBox", "AXDateField",
        "AXTimeField", "AXValueIndicator", "AXLevelIndicator", "AXRelevanceIndicator"]
    static let leaves: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea"]
    static let skippedParts: Set<String> = [
        "AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkContentInfo", "AXLandmarkSearch",
        "AXLandmarkComplementary", "AXApplicationStatus", "AXApplicationAlert", "AXApplicationTimer",
        "AXApplicationMarquee", "AXApplicationDialog", "AXApplicationAlertDialog", "AXUserInterfaceTooltip"]
    static let bounding: Set<String> = ["AXApplicationDialog", "AXApplicationAlertDialog", "AXLandmarkComplementary"]
    static let nameClasses: Set<String> = ["c-message__sender_button"]
    public static let nameApps: Set<String> = ["com.tinyspeck.slackmacgap"]
    static let nameRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton"]
    static let headerClass = "p-view_header"
    static let headerName: Set<String> = ["p-view_header__big_button"]
    static let headerTopic: Set<String> = ["p-view_header__topic"]
    static let headerEmpty: Set<String> = ["p-classic_nav__model__title__info__topic--empty"]
    static let headerLimit = 300
    static let headerDepth = 3

    static func hidden(_ f: CGRect) -> Bool {
        f.width <= 1 && f.height <= 1 && (f.width > 0 || f.height > 0)
    }

    static func inline(_ i: AboveInfo) -> Bool {
        i.role == "AXLink" || i.role == "AXGroup" && (i.subrole?.hasSuffix("StyleGroup") ?? false)
    }

    public static func idleField(electron: Bool, guarded: Bool, text: Bool?, role: String?, foundAbove: Bool) -> Bool? {
        if electron { return text }
        guard foundAbove, !guarded, text != false else { return false }
        return text == true || idleRoles.contains(role ?? "")
    }
    static let idleRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea"]

    public static func scrollField(electron: Bool, guarded: Bool, text: Bool?, role: String?, foundAbove: Bool) -> Bool {
        if electron { return text != false }
        return idleField(electron: false, guarded: guarded, text: text, role: role, foundAbove: foundAbove) == true
    }

    public static func appName(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "none" }
        return "app"
    }

    public static func roleName(_ role: String?) -> String {
        guard let r = role else { return "none" }
        return !r.isEmpty && r.count <= 40 && r.allSatisfy({ $0.isASCII && $0.isLetter }) ? r : "other"
    }

    public static func read(_ focused: AboveNode, limit: Int = AboveText.limit, budget: TimeInterval = AboveText.budget,
                            box: AboveBox = .none, pageBox: Bool = false, ownOnly: Bool = false,
                            typed: (AboveNode) -> Bool = { _ in false },
                            across: Bool = false, names: Bool = false, pageKind: Bool = false, chat: Bool = false,
                            replaces: ((AboveCaret) -> Bool)? = nil,
                            clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                            wanted: () -> Bool = { true }) -> AboveRead {
        let t0 = clock()
        let deadline = t0 + budget
        var r = AboveRead()
        r.keepBox = box == .keep
        var timedOut = false
        var over = false
        var asks = 0
        func finish() -> AboveRead {
            r.timedOut = timedOut
            r.asks = asks
            r.ms = (clock() - t0) * 1000
            return r
        }
        func wait() -> TimeInterval? {
            if over { return nil }
            if !wanted() { r.cancelled = true; over = true; return nil }
            let left = deadline - clock()
            if left < 0.002 { timedOut = true; over = true; return nil }
            asks += 1
            return min(perAsk, left)
        }
        func ask(_ n: AboveNode) -> AboveInfo? {
            guard let w = wait() else { return nil }
            return n.info(wait: w, timedOut: &timedOut)
        }
        func askValue(_ n: AboveNode) -> String? {
            guard let w = wait() else { return nil }
            return n.value(wait: w, timedOut: &timedOut)
        }
        func askShown(_ n: AboveNode) -> String? {
            guard let w = wait() else { return nil }
            return n.shown(wait: w, timedOut: &timedOut)
        }
        func askClasses(_ n: AboveNode) -> [String]? {
            guard let w = wait() else { return nil }
            r.classAsks += 1
            let got = n.classes(wait: w, timedOut: &timedOut)
            if got == nil { r.classUnanswered += 1 }
            return got
        }
        func askTitle(_ n: AboveNode) -> String? {
            guard let w = wait() else { return nil }
            return n.title(wait: w, timedOut: &timedOut)
        }
        func askCaret(_ n: AboveNode) -> AboveCaret? {
            guard let w = wait() else { return nil }
            return n.caret(wait: w, timedOut: &timedOut)
        }
        func askString(_ n: AboveNode, _ range: NSRange) -> String? {
            guard let w = wait() else { return nil }
            return n.string(range, wait: w, timedOut: &timedOut)
        }
        func askWhole(_ n: AboveNode) -> String? {
            guard let w = wait() else { return nil }
            return n.whole(max: wholeMax, wait: w, timedOut: &timedOut)
        }
        func askCaretFrame(_ n: AboveNode) -> CGRect? {
            guard let w = wait(), let m = n.selection(wait: w, timedOut: &timedOut), let w2 = wait() else { return nil }
            return n.bounds(of: m, wait: w2, timedOut: &timedOut)
        }
        guard let me = ask(focused) else { return finish() }
        r.fieldRole = me.role
        if secure(role: me.role, subrole: me.subrole) { r.secure = true; return finish() }
        let page = me.role == "AXWebArea"
        var chain: [(node: AboveNode, info: AboveInfo)] = []
        var up = ownOnly ? nil : me.parent
        while let p = up, chain.count < maxDepth, let pi = ask(p) {
            if pi.role == "AXApplication" { break }
            chain.append((p, pi))
            if pi.role == "AXWindow" { break }
            up = pi.parent
        }
        let top = chain.lastIndex { $0.info.role == "AXWebArea" }
        r.web = top != nil
        let labeling = chat && !r.web
        if labeling, let w = chain.last, w.info.role == "AXWindow", let t = askTitle(w.node) {
            let one = plain(t).replacingOccurrences(of: "\n", with: " ")
            if !one.isEmpty && one.count <= chatLimit { r.chat = one }
        }
        if page && !pageBox && top == nil { return finish() }
        if box == .read && (!page || pageBox) {
            var before = "", after = "", tree = page
            r.boxPath = page ? "tree" : "nocaret"
            if let caret = askCaret(focused) {
                r.caret = caret
                let got = rangeText(caret, limit: limit, string: { askString(focused, $0) }, whole: { askWhole(focused) })
                r.boxPath = got.path
                before = got.before
                after = got.after
                let none = got.path == "unread" || caret.count > 0 && plain(before).isEmpty && plain(after).isEmpty
                tree = (none || (before + after).contains("\u{FFFC}")) && !me.children.isEmpty
            }
            if tree && !over {
                let caretFrame = askCaretFrame(focused)
                let got = treeText(me.children, caret: caretFrame, limit: limit, ask: ask, askValue: askValue,
                                   stop: { over })
                if r.boxPath == "tree"
                    || plain(got.before).count + plain(got.after).count > plain(before).count + plain(after).count {
                    r.boxPath = "tree"
                    r.caretKnown = caretFrame != nil
                    before = got.before
                    after = got.after
                }
            }
            before = tail(plain(before), limit)
            after = before.count < little ? head(plain(after), limit - before.count) : ""
            r.before = before.isEmpty ? nil : before
            r.after = after.isEmpty ? nil : after
            if before.count + after.count >= limit - little { return finish() }
        }
        if box == .keep, let replaces, let caret = askCaret(focused), replaces(caret) {
            r.keepBox = false
            r.boxPath = "selected"
        }
        if ownOnly { return finish() }
        let placed = me.frame.map { $0.width > 0 && $0.height > 0 } ?? false
        var c = Collected(limit: limit, web: r.web, field: me.frame, across: across && r.web && placed)
        r.across = c.across
        var header: (node: AboveNode, info: AboveInfo)?
        var seen: [(name: String, frame: CGRect?)] = []
        func collect(_ n: AboveNode, _ depth: Int, _ who: (desc: String, who: String)? = nil) {
            guard !over, !c.full, depth < maxDepth, let i = ask(n) else { return }
            if secure(role: i.role, subrole: i.subrole) { return }
            let maybeName = names && c.across && nameRoles.contains(i.role)
            let maybeHeader = names && c.across && i.role == "AXToolbar"
            if skipped.contains(i.role) && !maybeName && !maybeHeader { return }
            if let s = i.subrole, skippedParts.contains(s) { r.partsSkipped.insert(s); return }
            if c.web, let f = i.frame, hidden(f) { r.hiddenSkipped += 1; return }
            if !c.web || c.across, let f = i.frame, let field = c.field, !(c.web && f.width == 0 && f.height == 0),
               !Collected.mayHoldAbove(f, field) {
                if c.across { r.besideSkipped += 1 }
                return
            }
            if maybeHeader {
                if header == nil && c.places(i.frame), let cl = askClasses(n), cl.contains(headerClass) { header = (n, i) }
                return
            }
            if maybeName {
                if !c.places(i.frame) { r.besideSkipped += 1; return }
                guard let cl = askClasses(n), cl.contains(where: { nameClasses.contains($0) }) else { return }
                let had = c.total
                c.lineBreak()
                if i.children.isEmpty {
                    if let v = askTitle(n) { c.add(v, frame: i.frame) }
                } else {
                    for k in i.children.reversed() {
                        collect(k, depth + 1)
                        if over || c.full { break }
                    }
                }
                c.lineBreak()
                if c.total > had { r.names += 1 }
                return
            }
            if leaves.contains(i.role) {
                if c.across && !c.places(i.frame) { r.besideSkipped += 1; return }
                if i.role != "AXStaticText" && typed(n) { return }
                let v = !c.web && i.role == "AXStaticText" ? askShown(n) : askValue(n)
                let field = i.role != "AXStaticText"
                if var v {
                    if let w = who, let l = label(w.who, of: v, in: w.desc) {
                        v = l + ": " + v
                        r.labels += 1
                        if l != AboveText.me {
                            if let k = seen.firstIndex(where: { $0.name == l }) {
                                if let f = i.frame, seen[k].frame.map({ f.minY < $0.minY }) ?? true { seen[k].frame = f }
                            } else {
                                seen.append((l, i.frame))
                            }
                        }
                    }
                    if field { c.lineBreak() }
                    c.add(v, frame: i.frame)
                    if field { c.lineBreak() }
                }
                return
            }
            var inner = who
            if labeling && i.role == "AXGroup", let d = askTitle(n) {
                r.groupAsks += 1
                let parts = d.components(separatedBy: ", ")
                if parts.count >= 3, let w = parts.first?.trimmingCharacters(in: .whitespaces), !w.isEmpty,
                   w.count <= chatLimit, !w.contains("\n") {
                    inner = (d, w)
                }
            }
            let block = !inline(i)
            if block { c.lineBreak() }
            for k in i.children.reversed() {
                collect(k, depth + 1, inner)
                if over || c.full { break }
            }
            if block { c.lineBreak() }
        }
        let bound = top.flatMap { t in chain[...t].firstIndex { bounding.contains($0.info.subrole ?? "") } }
        r.bounded = bound != nil
        var below: AboveNode = focused
        var left: (level: Int, parts: Int)?
        for (n, level) in chain.enumerated() {
            if let top, n > top { break }
            let kids = level.info.children
            if let k = kids.firstIndex(where: { $0.same(as: below) }) {
                for j in stride(from: k - 1, through: 0, by: -1) {
                    collect(kids[j], 0)
                    if over || c.full { left = (n, j); break }
                }
                if !c.web && !over && !c.full {
                    for s in kids[(k + 1)...] {
                        collect(s, 0)
                        if over || c.full { break }
                    }
                }
            }
            if over || c.full { break }
            if let bound, n >= bound { break }
            if !inline(level.info) { c.lineBreak() }
            below = level.node
        }
        var text = c.text()
        func seek(_ n: AboveNode, _ depth: Int) {
            guard !over, header == nil, let i = ask(n) else { return }
            if secure(role: i.role, subrole: i.subrole) { return }
            if let s = i.subrole, skippedParts.contains(s) { return }
            if let f = i.frame, hidden(f) { return }
            if let f = i.frame, let field = c.field, !(f.width == 0 && f.height == 0), !Collected.mayHoldAbove(f, field) {
                return
            }
            if i.role == "AXToolbar" {
                if c.places(i.frame), let cl = askClasses(n), cl.contains(headerClass) { header = (n, i) }
                return
            }
            if depth >= headerDepth || skipped.contains(i.role) || leaves.contains(i.role) { return }
            for k in i.children {
                seek(k, depth + 1)
                if over || header != nil { return }
            }
        }
        func line(_ kids: [AboveNode], _ depth: Int) -> String {
            let outer = c
            c = Collected(limit: headerLimit, web: true, field: outer.field, across: outer.across)
            for k in kids.reversed() {
                collect(k, depth)
                if over || c.full { break }
            }
            let t = c.text() ?? ""
            c = outer
            return t
        }
        func readHeader(_ h: AboveInfo) -> String? {
            var lines: [String] = []
            func part(_ n: AboveNode, _ depth: Int) {
                guard !over, depth < maxDepth, let i = ask(n) else { return }
                if secure(role: i.role, subrole: i.subrole) { return }
                if let s = i.subrole, skippedParts.contains(s) { return }
                if let f = i.frame, hidden(f) { return }
                if let f = i.frame, let field = c.field, !(f.width == 0 && f.height == 0),
                   !Collected.mayHoldAbove(f, field) {
                    return
                }
                if nameRoles.contains(i.role) {
                    guard c.places(i.frame), let cl = askClasses(n) else { return }
                    let name = cl.contains { headerName.contains($0) }
                    let topic = cl.contains { headerTopic.contains($0) } && !cl.contains { headerEmpty.contains($0) }
                    guard name || topic else { return }
                    let got = i.children.isEmpty ? askTitle(n) ?? "" : line(i.children, depth + 1)
                    let p = plain(got).replacingOccurrences(of: "\n", with: " ")
                    if !p.isEmpty {
                        lines.append(p)
                        if name && i.children.isEmpty { r.headerLabel = true }
                    }
                    return
                }
                if skipped.contains(i.role) || leaves.contains(i.role) { return }
                for k in i.children {
                    part(k, depth + 1)
                    if over { break }
                }
            }
            for k in h.children {
                part(k, 1)
                if over { break }
            }
            let t = head(lines.joined(separator: "\n"), headerLimit)
            return t.isEmpty ? nil : t
        }
        if names && c.across && bound == nil {
            r.headerSought = true
            if header == nil, !over, let top, var at = left {
                while header == nil && !over && at.level <= top {
                    let kids = chain[at.level].info.children
                    for s in kids[..<min(at.parts, kids.count)] {
                        seek(s, 0)
                        if over || header != nil { break }
                    }
                    let next = at.level + 1
                    guard next < chain.count else { break }
                    at = (next, chain[next].info.children.firstIndex { $0.same(as: chain[next - 1].node) } ?? 0)
                }
            }
            if let h = header, let t = readHeader(h.info) {
                r.headerChars = t.count
                let rest = text.map { tail($0, limit - t.count - 1) } ?? ""
                text = rest.isEmpty ? t : t + "\n" + rest
            }
        }
        r.text = text
        if labeling {
            r.senders = Array(seen.sorted { a, b in
                guard let fa = a.frame, let fb = b.frame else { return a.frame != nil }
                return fa.minY != fb.minY ? fa.minY < fb.minY : fa.minX < fb.minX
            }.map(\.name).prefix(chatSenders))
        }
        return finish()
    }

    public static let chatLimit = 60
    public static let chatSenders = 12
    public static let me = "Me"

    public static func label(_ who: String, of text: String, in desc: String) -> String? {
        func norm<S: StringProtocol>(_ x: S) -> String { x.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        let t = norm(text)
        guard !t.isEmpty, t != who, desc.hasPrefix(who + ", ") else { return nil }
        let rest = norm(desc.dropFirst(who.count + 2))
        guard rest == t || rest.hasPrefix(t + ",") else { return nil }
        return who == "You" || who.hasPrefix("Your ") ? me : who
    }

    static func tail(_ s: String, _ n: Int) -> String {
        guard s.count > n else { return s }
        guard n > 0 else { return "" }
        let cut = s.index(s.endIndex, offsetBy: -n)
        var t = s[cut...]
        if !s[s.index(before: cut)].isWhitespace {
            guard let sp = t.firstIndex(where: { $0.isWhitespace }) else { return "" }
            t = t[sp...]
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func head(_ s: String, _ n: Int) -> String {
        guard s.count > n else { return s }
        guard n > 0 else { return "" }
        let cut = s.index(s.startIndex, offsetBy: n)
        var t = s[..<cut]
        if !s[cut].isWhitespace {
            guard let sp = t.lastIndex(where: { $0.isWhitespace }) else { return "" }
            t = t[..<sp]
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n")
        for (a, b) in [("\r", "\n"), ("\u{2028}", "\n"), ("\u{2029}", "\n"), ("\t", " "), ("\u{FFFC}", ""),
                       ("\u{200B}", "")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        t = t.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        return t.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func slice(_ s: String, _ from: Int, _ to: Int) -> String {
        let u = Array(s.utf16)
        let a = min(max(0, from), u.count), b = min(max(a, to), u.count)
        return String(decoding: u[a..<b], as: UTF16.self)
    }

    public static func caret(range: (location: Int, length: Int)?, count: Int?, alone: () -> Int?) -> AboveCaret? {
        guard let r = range, r.location >= 0, r.length >= 0, let n = count ?? alone(), r.location + r.length <= n
        else { return nil }
        return AboveCaret(location: r.location, length: r.length, count: n)
    }

    public static func touches(_ c: AboveCaret, landed l: AboveCaret?) -> Bool {
        guard c.length > 0 else { return false }
        guard let l else { return true }
        return c.location < l.location || c.count - c.location - c.length < l.count - l.location - l.length
    }

    static func rangeText(_ c: AboveCaret, limit: Int, string: (NSRange) -> String?, whole: () -> String?)
        -> (before: String, after: String, path: String) {
        guard c.count > 0 else { return ("", "", "empty") }
        let span = limit + 200
        var w: String?
        var path = "range"
        func part(_ from: Int, _ to: Int) -> String? {
            guard to > from else { return "" }
            if w == nil, let s = string(NSRange(location: from, length: to - from)) { return s }
            if w == nil { w = whole(); path = "value" }
            return w.map { slice($0, from, to) }
        }
        guard let before = part(max(0, c.location - span), c.location) else { return ("", "", "unread") }
        let end = c.location + c.length
        let after = plain(before).count < little ? part(end, min(c.count, end + span)) ?? "" : ""
        return (before, after, path)
    }

    static func beforeCaret(_ f: CGRect, _ c: CGRect) -> Bool {
        if f.maxY <= c.midY { return true }
        if f.minY >= c.midY { return false }
        if f.maxX <= c.minX + 1 { return true }
        if f.minX >= c.maxX - 1 { return false }
        return true
    }

    static func treeText(_ kids: [AboveNode], caret: CGRect?, limit: Int, ask: (AboveNode) -> AboveInfo?,
                         askValue: (AboveNode) -> String?, stop: () -> Bool) -> (before: String, after: String) {
        var before = ""
        if let c = caret {
            var bc = Collected(limit: limit, web: true, field: nil)
            func back(_ n: AboveNode, _ depth: Int) {
                guard !stop(), !bc.full, depth < maxDepth, let i = ask(n) else { return }
                if skipped.contains(i.role) || secure(role: i.role, subrole: i.subrole) { return }
                if let f = i.frame, f.minY >= c.midY { return }
                if leaves.contains(i.role) {
                    if let f = i.frame, !beforeCaret(f, c) { return }
                    if let v = askValue(n) { bc.add(v, frame: nil) }
                    return
                }
                let block = !inline(i)
                if block { bc.lineBreak() }
                for k in i.children.reversed() {
                    back(k, depth + 1)
                    if stop() || bc.full { break }
                }
                if block { bc.lineBreak() }
            }
            for k in kids.reversed() {
                back(k, 0)
                if stop() || bc.full { break }
            }
            before = bc.text() ?? ""
        }
        guard plain(before).count < little else { return (before, "") }
        var ac = Ahead(limit: limit)
        func fwd(_ n: AboveNode, _ depth: Int) {
            guard !stop(), !ac.full, depth < maxDepth, let i = ask(n) else { return }
            if skipped.contains(i.role) || secure(role: i.role, subrole: i.subrole) { return }
            if let c = caret, let f = i.frame, f.maxY <= c.midY { return }
            if leaves.contains(i.role) {
                if let c = caret, let f = i.frame, beforeCaret(f, c) { return }
                if let v = askValue(n) { ac.add(v) }
                return
            }
            let block = !inline(i)
            if block { ac.lineBreak() }
            for k in i.children {
                fwd(k, depth + 1)
                if stop() || ac.full { break }
            }
            if block { ac.lineBreak() }
        }
        for k in kids {
            fwd(k, 0)
            if stop() || ac.full { break }
        }
        return (before, ac.text())
    }

    public static func send(_ r: AboveRead, again: Bool, typedDuring: Bool) -> AboveSend? {
        var s = AboveSend(text: r.text ?? "", before: r.before ?? "", after: r.after ?? "", keepBox: r.keepBox,
                          chat: r.chat ?? "", members: r.chat == nil ? [] : r.senders)
        if typedDuring && (!s.before.isEmpty || !s.after.isEmpty) {
            s.before = ""
            s.after = ""
            s.keepBox = true
        }
        let read = !s.text.isEmpty || !s.before.isEmpty || !s.after.isEmpty
        if !read && (r.timedOut || r.cancelled) { return nil }
        if read || s.keepBox { return s }
        return again ? .drop : nil
    }
}

public enum AboveBox: Equatable {
    case none, read, keep, typedBefore
}

public struct AboveSend: Equatable {
    public var text: String
    public var before: String
    public var after: String
    public var keepBox: Bool
    public var chat: String
    public var members: [String]
    public var files: [String]

    public init(text: String = "", before: String = "", after: String = "", keepBox: Bool = false, chat: String = "",
                members: [String] = [], files: [String] = []) {
        self.text = text
        self.before = before
        self.after = after
        self.keepBox = keepBox
        self.chat = chat
        self.members = members
        self.files = files
    }

    public static let drop = AboveSend()
    public var isDrop: Bool { text.isEmpty && before.isEmpty && after.isEmpty && !keepBox && files.isEmpty }
}

public struct AboveCaret: Equatable {
    public var location: Int
    public var length: Int
    public var count: Int

    public init(location: Int, length: Int, count: Int) {
        self.location = location
        self.length = length
        self.count = count
    }
}

public struct AboveInfo {
    public var role: String
    public var subrole: String?
    public var frame: CGRect?
    public var children: [AboveNode]
    public var parent: AboveNode?

    public init(role: String, subrole: String? = nil, frame: CGRect? = nil, children: [AboveNode] = [],
                parent: AboveNode? = nil) {
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.children = children
        self.parent = parent
    }
}

public protocol AboveNode: AnyObject {
    func info(wait: TimeInterval, timedOut: inout Bool) -> AboveInfo?
    func value(wait: TimeInterval, timedOut: inout Bool) -> String?
    func shown(wait: TimeInterval, timedOut: inout Bool) -> String?
    func classes(wait: TimeInterval, timedOut: inout Bool) -> [String]?
    func title(wait: TimeInterval, timedOut: inout Bool) -> String?
    func address(wait: TimeInterval, timedOut: inout Bool) -> String?
    func filename(wait: TimeInterval, timedOut: inout Bool) -> String?
    func same(as other: AboveNode) -> Bool
    func caret(wait: TimeInterval, timedOut: inout Bool) -> AboveCaret?
    func string(_ range: NSRange, wait: TimeInterval, timedOut: inout Bool) -> String?
    func whole(max: Int, wait: TimeInterval, timedOut: inout Bool) -> String?
    func ownText(most: Int, wait: TimeInterval, timedOut: inout Bool) -> AboveOwn?
    func selection(wait: TimeInterval, timedOut: inout Bool) -> AnyObject?
    func bounds(of selection: AnyObject, wait: TimeInterval, timedOut: inout Bool) -> CGRect?
    func window(wait: TimeInterval, timedOut: inout Bool) -> AboveNode?
    func visibleItems(role: String, wait: TimeInterval, timedOut: inout Bool) -> [AboveNode]?
}

public extension AboveNode {
    func window(wait: TimeInterval, timedOut: inout Bool) -> AboveNode? { nil }
    func visibleItems(role: String, wait: TimeInterval, timedOut: inout Bool) -> [AboveNode]? { nil }
}

public struct AboveOwn {
    public var count: Int
    public var caret: AboveCaret?
    public var text: String?

    public init(count: Int, caret: AboveCaret?, text: String?) {
        self.count = count
        self.caret = caret
        self.text = text
    }
}

extension AboveNode {
    public func address(wait: TimeInterval, timedOut: inout Bool) -> String? { nil }
    public func filename(wait: TimeInterval, timedOut: inout Bool) -> String? { nil }
    public func ownText(most: Int, wait: TimeInterval, timedOut: inout Bool) -> AboveOwn? {
        guard let c = caret(wait: wait, timedOut: &timedOut) else { return nil }
        guard c.count > 0, c.count <= most else { return AboveOwn(count: c.count, caret: c, text: nil) }
        guard let t = whole(max: most, wait: wait, timedOut: &timedOut), caret(wait: wait, timedOut: &timedOut) == c
        else { return nil }
        return AboveOwn(count: c.count, caret: c, text: t)
    }
}

public struct AboveRead {
    public var text: String?
    public var before: String?
    public var after: String?
    public var keepBox = false
    public var boxPath = "none"
    public var caret: AboveCaret?
    public var caretKnown: Bool?
    public var secure = false
    public var timedOut = false
    public var cancelled = false
    public var web = false
    public var pageKind: String?
    public var bounded = false
    public var across = false
    public var partsSkipped: Set<String> = []
    public var hiddenSkipped = 0
    public var besideSkipped = 0
    public var names = 0
    public var classAsks = 0
    public var classUnanswered = 0
    public var headerSought = false
    public var headerChars = 0
    public var headerLabel = false
    public var chat: String?
    public var senders: [String] = []
    public var labels = 0
    public var groupAsks = 0
    public var fieldRole: String?
    public var asks = 0
    public var ms: Double = 0
    public init() {}
}

struct Collected {
    let limit: Int
    let web: Bool
    let field: CGRect?
    let across: Bool
    private var parts: [String] = []
    private var items: [(frame: CGRect, text: Substring)] = []
    private(set) var total = 0

    init(limit: Int, web: Bool, field: CGRect?, across: Bool = false) {
        self.limit = limit
        self.web = web
        self.field = field
        self.across = across
    }

    var full: Bool { total >= (web ? limit + 64 : 4 * limit) }

    static func mayHoldAbove(_ f: CGRect, _ field: CGRect) -> Bool {
        f.minY < field.minY && min(f.maxX, field.maxX) - max(f.minX, field.minX) > 0
    }

    static func above(_ f: CGRect, _ field: CGRect) -> Bool {
        f.maxY <= field.minY + 2 && min(f.maxX, field.maxX) - max(f.minX, field.minX) > 0
    }

    func places(_ frame: CGRect?) -> Bool {
        guard let f = frame, let field else { return false }
        return Collected.above(f, field)
    }

    mutating func add(_ v: String, frame: CGRect?) {
        let t = v.count > limit + 200 ? v.suffix(limit + 200) : Substring(v)
        guard t.contains(where: { !$0.isWhitespace }) else { return }
        if web {
            if across && !places(frame) { return }
            parts.append(String(t))
        } else {
            guard let f = frame, let field, Collected.above(f, field) else { return }
            items.append((f, t))
        }
        total += t.count
    }

    mutating func lineBreak() {
        if web, let last = parts.last, last != "\n" { parts.append("\n") }
    }

    func text() -> String? {
        let all: String
        if web {
            all = parts.reversed().joined()
        } else {
            all = items.sorted { $0.frame.minY != $1.frame.minY ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
                .map { String($0.text) }.joined(separator: "\n")
        }
        let lines = all.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let t = AboveText.tail(lines.joined(separator: "\n"), limit)
        return t.isEmpty ? nil : t
    }
}

struct Ahead {
    let limit: Int
    private var parts: [String] = []
    private var total = 0

    init(limit: Int) { self.limit = limit }

    var full: Bool { total >= limit + 64 }

    mutating func add(_ v: String) {
        let t = v.count > limit + 200 ? String(v.prefix(limit + 200)) : v
        guard t.contains(where: { !$0.isWhitespace }) else { return }
        parts.append(t)
        total += t.count
    }

    mutating func lineBreak() {
        if let last = parts.last, last != "\n" { parts.append("\n") }
    }

    func text() -> String {
        AboveText.head(AboveText.plain(parts.joined()), limit)
    }
}

public final class AXAboveNode: AboveNode {
    let element: AXUIElement
    public init(_ element: AXUIElement) { self.element = element }

    private static let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute, kAXPositionAttribute,
                                kAXSizeAttribute, kAXParentAttribute] as CFArray

    public func info(wait: TimeInterval, timedOut: inout Bool) -> AboveInfo? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var out: CFArray?
        let e = AXUIElementCopyMultipleAttributeValues(element, Self.names, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                       &out)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = out as? [AnyObject], a.count == 6, let role = a[0] as? String else { return nil }
        var info = AboveInfo(role: role, subrole: a[1] as? String)
        if let kids = a[2] as? [AnyObject] {
            info.children = kids.compactMap { k in
                CFGetTypeID(k as CFTypeRef) == AXUIElementGetTypeID() ? AXAboveNode(k as! AXUIElement) : nil
            }
        }
        if let p = Self.point(a[3]), let s = Self.size(a[4]) { info.frame = CGRect(origin: p, size: s) }
        if CFGetTypeID(a[5] as CFTypeRef) == AXUIElementGetTypeID() { info.parent = AXAboveNode(a[5] as! AXUIElement) }
        return info
    }

    public func value(wait: TimeInterval, timedOut: inout Bool) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let s = v as? String else { return nil }
        return s
    }

    private static let shownNames = [kAXValueAttribute, kAXDescriptionAttribute] as CFArray

    public func shown(wait: TimeInterval, timedOut: inout Bool) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var out: CFArray?
        let e = AXUIElementCopyMultipleAttributeValues(element, Self.shownNames, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                       &out)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = out as? [AnyObject], a.count == 2 else { return nil }
        if let v = a[0] as? String, v.contains(where: { !$0.isWhitespace }) { return v }
        if let d = a[1] as? String, d.contains(where: { !$0.isWhitespace }) { return d }
        return nil
    }

    public func classes(wait: TimeInterval, timedOut: inout Bool) -> [String]? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, "AXDOMClassList" as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = v as? [AnyObject] else { return nil }
        return a.compactMap { $0 as? String }
    }

    private static let titleNames = [kAXTitleAttribute, kAXDescriptionAttribute] as CFArray

    public func title(wait: TimeInterval, timedOut: inout Bool) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var out: CFArray?
        let e = AXUIElementCopyMultipleAttributeValues(element, Self.titleNames, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                       &out)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = out as? [AnyObject], a.count == 2 else { return nil }
        if let v = a[0] as? String, v.contains(where: { !$0.isWhitespace }) { return v }
        if let d = a[1] as? String, d.contains(where: { !$0.isWhitespace }) { return d }
        return nil
    }

    public func filename(wait: TimeInterval, timedOut: inout Bool) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, kAXFilenameAttribute as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success else { return nil }
        return v as? String
    }

    public func window(wait: TimeInterval, timedOut: inout Bool) -> AboveNode? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXAboveNode(v as! AXUIElement)
    }

    public func visibleItems(role: String, wait: TimeInterval, timedOut: inout Bool) -> [AboveNode]? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        let name = role == "AXTable" || role == "AXOutline" ? kAXVisibleRowsAttribute : kAXVisibleChildrenAttribute
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, name as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = v as? [AnyObject] else { return nil }
        return a.compactMap { k in
            CFGetTypeID(k as CFTypeRef) == AXUIElementGetTypeID() ? AXAboveNode(k as! AXUIElement) : nil
        }
    }

    public func caret(wait: TimeInterval, timedOut: inout Bool) -> AboveCaret? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var out: CFArray?
        let names = [kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute] as CFArray
        let e = AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let a = out as? [AnyObject], a.count == 2 else { return nil }
        var range: (location: Int, length: Int)?
        if CFGetTypeID(a[0] as CFTypeRef) == AXValueGetTypeID() {
            let x = a[0] as! AXValue
            var r = CFRange()
            if AXValueGetType(x) == .cfRange, AXValueGetValue(x, .cfRange, &r) { range = (r.location, r.length) }
        }
        var late = false
        let got = AboveText.caret(range: range, count: (a[1] as? NSNumber)?.intValue, alone: {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &v)
            if e == .cannotComplete { late = true }
            return e == .success ? (v as? NSNumber)?.intValue : nil
        })
        if late { timedOut = true }
        return got
    }

    public func string(_ range: NSRange, wait: TimeInterval, timedOut: inout Bool) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var r = CFRange(location: range.location, length: range.length)
        guard let p = AXValueCreate(.cfRange, &r) else { return nil }
        var v: CFTypeRef?
        let e = AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                           p, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let v else { return nil }
        if let s = v as? String { return s }
        if CFGetTypeID(v) == CFAttributedStringGetTypeID() { return CFAttributedStringGetString((v as! CFAttributedString)) as String }
        return nil
    }

    public func whole(max: Int, wait: TimeInterval, timedOut: inout Bool) -> String? {
        guard let s = value(wait: wait, timedOut: &timedOut), s.utf16.count <= max else { return nil }
        return s
    }

    private static let ownNames = [kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute, kAXValueAttribute]

    public func ownText(most: Int, wait: TimeInterval, timedOut: inout Bool) -> AboveOwn? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        let element = self.element
        var late = false
        func ask(_ n: Int) -> [AnyObject]? {
            var out: CFArray?
            let e = AXUIElementCopyMultipleAttributeValues(element, Array(Self.ownNames[..<n]) as CFArray,
                                                           AXCopyMultipleAttributeOptions(rawValue: 0), &out)
            if e == .cannotComplete { late = true }
            guard e == .success, let a = out as? [AnyObject], a.count == n else { return nil }
            return a
        }
        func count(_ a: [AnyObject]) -> Int? {
            if let n = (a[1] as? NSNumber)?.intValue { return n }
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &v)
            if e == .cannotComplete { late = true }
            return e == .success ? (v as? NSNumber)?.intValue : nil
        }
        func caret(_ a: [AnyObject], _ count: Int) -> AboveCaret? {
            guard CFGetTypeID(a[0] as CFTypeRef) == AXValueGetTypeID() else { return nil }
            let x = a[0] as! AXValue
            var r = CFRange()
            guard AXValueGetType(x) == .cfRange, AXValueGetValue(x, .cfRange, &r), r.location >= 0, r.length >= 0,
                  r.location + r.length <= count else { return nil }
            return AboveCaret(location: r.location, length: r.length, count: count)
        }
        defer { if late { timedOut = true } }
        guard let a = ask(2), let n = count(a), n >= 0 else { return nil }
        if n == 0 || n > most { return AboveOwn(count: n, caret: caret(a, n), text: nil) }
        guard let b = ask(3), let m = count(b), let t = b[2] as? String else { return nil }
        return AboveOwn(count: m, caret: caret(b, m), text: t)
    }

    public func selection(wait: TimeInterval, timedOut: inout Bool) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let v else { return nil }
        return v as AnyObject
    }

    public func bounds(of selection: AnyObject, wait: TimeInterval, timedOut: inout Bool) -> CGRect? {
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var v: CFTypeRef?
        let e = AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForTextMarkerRange" as CFString,
                                                           selection as CFTypeRef, &v)
        if e == .cannotComplete { timedOut = true }
        guard e == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        let x = v as! AXValue
        var r = CGRect.zero
        guard AXValueGetType(x) == .cgRect, AXValueGetValue(x, .cgRect, &r), r.height > 0 else { return nil }
        return r
    }

    static func windowSeen(_ element: AXUIElement, wait: TimeInterval) -> FrontGate.WindowSeen {
        let until = ProcessInfo.processInfo.systemUptime + wait
        AXUIElementSetMessagingTimeout(element, Float(wait))
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &w) == .success, let w,
              CFGetTypeID(w) == AXUIElementGetTypeID() else { return .unknown }
        return FrontGate.WindowSeen(id: documentId(ofWindow: w as! AXUIElement, until: until))
    }

    public static func documentId(ofWindow window: AXUIElement, until: TimeInterval) -> String? {
        func left() -> Float? {
            let s = until - ProcessInfo.processInfo.systemUptime
            return s >= 0.001 ? Float(s) : nil
        }
        guard let t = left() else { return nil }
        AXUIElementSetMessagingTimeout(window, t)
        var kids: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &kids)
        if e == .cannotComplete { return nil }
        var children: [AnyObject] = []
        if e == .success, let all = kids as? [AnyObject] {
            children = all.prefix(FrontGate.childrenAsked).filter { CFGetTypeID($0) == AXUIElementGetTypeID() }
        }
        return FrontGate.documentId(of: children) { kid in
            guard let t = left() else { return .late }
            let child = kid as! AXUIElement
            AXUIElementSetMessagingTimeout(child, t)
            var id: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(child, "AXDOMIdentifier" as CFString, &id)
            if e == .cannotComplete { return .late }
            guard e == .success, let s = id as? String else { return .without }
            return .id(s)
        }
    }

    public func same(as other: AboveNode) -> Bool {
        guard let o = other as? AXAboveNode else { return false }
        return CFEqual(element, o.element)
    }

    private static func point(_ v: AnyObject) -> CGPoint? {
        guard CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() else { return nil }
        let x = v as! AXValue
        var p = CGPoint.zero
        return AXValueGetType(x) == .cgPoint && AXValueGetValue(x, .cgPoint, &p) ? p : nil
    }

    private static func size(_ v: AnyObject) -> CGSize? {
        guard CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() else { return nil }
        let x = v as! AXValue
        var s = CGSize.zero
        return AXValueGetType(x) == .cgSize && AXValueGetValue(x, .cgSize, &s) ? s : nil
    }

    public static func focused(pid p: pid_t, expected: AXUIElement, wait: TimeInterval) -> AXAboveNode? {
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, Float(wait))
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success, let f,
              CFGetTypeID(f) == AXUIElementGetTypeID(), CFEqual(f, expected) else { return nil }
        return AXAboveNode(f as! AXUIElement)
    }
}

public final class AboveFocus<E> {
    public enum Step: Equatable {
        case none, drop, read(Int), dropAndRead(Int)
    }

    public static var remembered: Int { 16 }

    private let lock = NSLock()
    private var gen = 0
    private var element: E?
    private var heldTyped = false
    private var keys = 0
    private var genKeys = 0
    private var textKeyAt: TimeInterval = -1000
    private var typedIn: [E] = []
    private var landedAt: TimeInterval = 0
    private let same: (E, E) -> Bool

    public init(same: @escaping (E, E) -> Bool) { self.same = same }

    public func focused(_ e: E?, field: Bool?, again: Bool = false,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Step {
        lock.lock()
        defer { lock.unlock() }
        guard let field else { return .none }
        let held = element != nil
        if field, let e {
            if let h = element, same(h, e) {
                guard again else { return .none }
                gen += 1
                genKeys = keys
                return .read(gen)
            }
            leave()
            gen += 1
            genKeys = keys
            element = e
            landedAt = now
            return held ? .dropAndRead(gen) : .read(gen)
        }
        guard held else { return .none }
        leave()
        gen += 1
        element = nil
        return .drop
    }

    private func leave() {
        if let h = element, heldTyped {
            typedIn.removeAll { same($0, h) }
            typedIn.append(h)
            if typedIn.count > Self.remembered { typedIn.removeFirst(typedIn.count - Self.remembered) }
        }
        heldTyped = false
    }

    public func typed(text: Bool = true, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        keys &+= 1
        if element != nil { heldTyped = true }
        if text { textKeyAt = now }
        lock.unlock()
    }

    public func sinceTextKey(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return now - textKeyAt
    }

    public var held: (since: TimeInterval, typed: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        return element == nil ? nil : (landedAt, heldTyped)
    }

    public func box(_ g: Int) -> AboveBox {
        lock.lock()
        defer { lock.unlock() }
        guard let h = element else { return .none }
        if heldTyped { return .keep }
        return typedIn.contains { same($0, h) } ? .typedBefore : .read
    }

    public func wasTyped(_ e: E) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if heldTyped, let h = element, same(h, e) { return true }
        return typedIn.contains { same($0, e) }
    }

    public func typedSince(_ g: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return g == gen && keys != genKeys
    }

    public func current(_ g: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return g == gen
    }

    @discardableResult public func clear() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        leave()
        gen += 1
        let held = element != nil
        element = nil
        return held
    }
}
