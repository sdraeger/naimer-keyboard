// What has focus in the app in front, and the text shown above it, read when focus changes, never on the key path.
import Cocoa
import ApplicationServices
import Carbon

final class FocusKind {
    private(set) var kind: String?
    var onFocus: ((_ pid: pid_t, _ text: Bool?, _ role: String?, _ moved: Bool, _ newField: Bool,
                   _ bar: BarFocus.Reading?, _ holds: Bool?, _ began: TimeInterval?) -> Void)?
    var onWindow: ((_ pid: pid_t, _ frame: CGRect?) -> Void)?
    var onHeard: ((_ pid: pid_t, _ frame: CGRect?) -> Void)?
    var onCount: ((String) -> Void)?
    var gecko = true
    var electronApps = Set(ElectronFocus.defaultApps)
    var onAbove: ((_ pid: pid_t, _ send: AboveSend?, _ box: PlaceKind.Box?) -> Void)?
    var onAboveRead: ((_ pid: pid_t, _ inPage: Bool, _ timedOut: Bool, _ began: TimeInterval) -> Void)?
    var onLineRead: ((_ pid: pid_t, _ at: Int, _ found: LineFound?) -> Void)?
    struct LineFound {
        var before: String
        var after: String
        var selected: Bool?
        var count: Int?
        var typedDuring: Bool
        var box: PlaceKind.Box? = nil
    }
    private(set) var page = HeldPage()
    var readPageKind = false
    var readChatNames = false
    var readFileNames = true
    var readAbove = true
    var neverRead = Set(AboveText.defaultNever)
    var barApps: Set<String> = []
    private var pid: pid_t = 0
    private let above = AboveFocus<AXUIElement>(same: { CFEqual($0, $1) })
    var aboveHeld: (since: TimeInterval, typed: Bool)? { above.held }
    private let aboveQueue = DispatchQueue(label: "homerow.read-above", qos: .utility)
    private var aboveOn = false
    private var worker: Thread?
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)
    private var observer: AXObserver?
    private var observed: AXUIElement?
    private var observedPid: pid_t = 0
    private var observedApp: AXUIElement?
    private var observedGecko = false
    private var observedElectron = false
    private var observedOffice = false
    private let officeStrikes = OfficeAbove.Strikes<AXUIElement>(same: { CFEqual($0, $1) })
    private var officeLast: (element: AXUIElement, document: Bool)?
    private var officeTries = 0
    private var officeTriedAt: TimeInterval = 0
    private var readAgain = false
    private var roleAsked: [pid_t: (at: CFAbsoluteTime, asks: Int)] = [:]
    private var keyReached: [AXUIElement] = []
    private var keyReachedSince: CFAbsoluteTime = 0
    private static let keyReachedMost = 8
    private var frontSince: CFAbsoluteTime = 0
    private var observedId = ""
    private var lastElement: AXUIElement?
    private var lastTextElement: AXUIElement?
    private var lastBar: AXUIElement?
    private var lastBarRead: Reading?
    private var engines: [String: Engine] = [:]
    private var wakes: [pid_t: GeckoWake] = [:]

    private typealias Engine = ElectronFocus.Engine

    func start(front app: NSRunningApplication?) {
        guard worker == nil else { return }
        let t = Thread { [weak self] in
            guard let self else { return }
            self.runLoop = CFRunLoopGetCurrent()
            var ctx = CFRunLoopSourceContext()
            let keep = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), keep, .defaultMode)
            self.ready.signal()
            CFRunLoopRun()
            self.forget()
        }
        t.name = "homerow.focus-kind"
        t.qualityOfService = .utility
        worker = t
        t.start()
        ready.wait()
        activated(app)
    }

    func stop() {
        noteRun(nil)
        guard let rl = runLoop else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(rl)
        runLoop = nil
        worker = nil
        kind = nil
        secureField = false
        page = HeldPage()
        pid = 0
        hear(nil)
        above.clear()
    }

    func noteRun(_ text: [Character]?) {
        guard text != nil || hasRun else { return }
        hasRun = text != nil
        sharedLock.lock()
        runText = text
        sharedLock.unlock()
    }
    private var hasRun = false
    private let sharedLock = NSLock()
    private var runText: [Character]?
    private var goesOn: Bool { sharedLock.lock(); defer { sharedLock.unlock() }; return runText != nil }
    private var hearing: (pid: pid_t, how: Hearing)?

    func lookForMark(_ on: Bool) {
        sharedLock.lock()
        looksForMark = on ? Self.markLooks : 0
        if !on { markedBar = nil }
        sharedLock.unlock()
    }
    private static let markLooks = 10
    private var looksForMark = 0
    private var markedBar: AXUIElement?

    func takeMark(at m: Int, was: Range<Int>) -> Bool {
        sharedLock.lock()
        let e = markedBar
        markedBar = nil
        sharedLock.unlock()
        guard let e else { return false }
        AXUIElementSetMessagingTimeout(e, 0.05)
        defer { AXUIElementSetMessagingTimeout(e, 0.25) }
        return BarFocus.takeMark(AXMarkBar(element: e), at: m, was: was, until: ProcessInfo.processInfo.systemUptime + 0.08,
                                 now: { ProcessInfo.processInfo.systemUptime }, pause: { Thread.sleep(forTimeInterval: $0) })
    }

    func windows(_ p: pid_t) -> (told: Int?, asked: Bool) {
        sharedLock.lock(); defer { sharedLock.unlock() }
        guard let h = hearing, h.pid == p else { return (nil, false) }
        return (h.how.told, h.how.asked)
    }

    private func hear(_ p: pid_t?) {
        sharedLock.lock(); defer { sharedLock.unlock() }
        hearing = p.map { ($0, Hearing()) }
    }

    @discardableResult
    private func hears<T>(_ p: pid_t, _ f: (inout Hearing) -> T) -> T? {
        sharedLock.lock(); defer { sharedLock.unlock() }
        guard var h = hearing, h.pid == p else { return nil }
        defer { hearing = h }
        return f(&h.how)
    }

    private(set) var native = false
    private(set) var secureField = false

    func activated(_ app: NSRunningApplication?) {
        kind = nil
        secureField = false
        windowOrdinary = nil
        native = false
        page = HeldPage()
        if above.clear() { onAbove?(pid, nil, nil) }
        guard let rl = runLoop, let app else { pid = 0; hear(nil); return }
        let p = app.processIdentifier, id = app.bundleIdentifier ?? "", path = app.bundleURL?.path ?? ""
        pid = p
        hear(p)
        let g = gecko
        let e = electronApps
        let a = readAbove && AboveText.allowed(id, never: neverRead)
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.observe(p, id: id, path: path, gecko: g, electron: e, above: a)
        }
        CFRunLoopWakeUp(rl)
    }

    func typed(text: Bool = true) { above.typed(text: text) }

    private let moveLock = NSLock()
    private var movedByKeyAt: CFAbsoluteTime = -1000
    private var clickedAt: CFAbsoluteTime = -1000

    func navigated() {
        moveLock.lock()
        movedByKeyAt = CFAbsoluteTimeGetCurrent()
        moveLock.unlock()
    }

    func kindUnknown() {
        kind = nil
        page.focus(same: nil)
        kindFrom = ProcessInfo.processInfo.systemUptime
    }
    private var kindFrom: TimeInterval = 0

    func clicked() {
        moveLock.lock()
        clickedAt = CFAbsoluteTimeGetCurrent()
        moveLock.unlock()
    }

    func refresh(after: TimeInterval, again: Bool = false, scroll: Bool = false, click: CGPoint? = nil, line: Int? = nil) {
        guard runLoop != nil else { return }
        let p = pid
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, let rl = self.runLoop, self.pid == p, p > 0 else {
                if let line { self?.onLineRead?(p, line, nil) }
                return
            }
            CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
                self?.reread(p, again: again, scroll: scroll, click: click, line: line)
            }
            CFRunLoopWakeUp(rl)
        }
    }

    func aboveAgain(after: TimeInterval) {
        guard runLoop != nil else { return }
        let p = pid
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, let rl = self.runLoop, self.pid == p, p > 0 else { return }
            CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
                guard let self, self.observedPid == p, let f = self.aboveField else { return }
                self.aboveStep(f.element, f.reading, again: true)
            }
            CFRunLoopWakeUp(rl)
        }
    }

    private func forget() {
        aboveField = nil
        if let o = observer {
            if let e = observed {
                AXObserverRemoveNotification(o, e, kAXFocusedUIElementChangedNotification as CFString)
                AXObserverRemoveNotification(o, e, kAXFocusedWindowChangedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(o), .defaultMode)
        }
        observer = nil
        observed = nil
        observedApp = nil
        observedPid = 0
        observedId = ""
        lastElement = nil
        lastTextElement = nil
        lastBar = nil
        lastBarRead = nil
        observedGecko = false
        observedElectron = false
        observedOffice = false
        officeStrikes.clear()
        officeLast = nil
        readAgain = false
        aboveOn = false
        if above.clear() { publishAbove(nil, for: 0) }
    }

    private func observe(_ p: pid_t, id: String, path: String, gecko: Bool, electron: Set<String>,
                         above readAbove: Bool) {
        forget()
        guard p > 0 else { return }
        if OfficeAbove.apps.contains(id) {
            hears(p) { $0.never() }
            if readAbove { observeOffice(p, id: id) }
            return
        }
        let terminal = FieldWatch.terminals.contains(id)
        let ask = ElectronFocus.ask(app: id, terminal: terminal, engine: terminal ? nil : askable(id: id, path: path),
                                    gecko: gecko, electron: electron)
        let native = ask == .native
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pid == p else { return }
            self.native = native
        }
        if ask == .terminal || ask == .never { hears(p) { $0.never() } }
        if ask == .terminal {
            publish(kind: nil, text: true, role: "terminal", moved: false, newField: false, same: false, secure: false,
                    for: p)
            return
        }
        guard ask != .never else { return }
        aboveOn = readAbove
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, 0.25)
        observedApp = app
        observedPid = p
        observedId = id
        observedGecko = ask == .gecko
        observedElectron = ask == .electron
        frontSince = CFAbsoluteTimeGetCurrent()
        if ElectronFocus.switchOn(ask, app: id) == .askRoleInFront {
            var w = wakes[p] ?? GeckoWake()
            w.front()
            wakes[p] = w
            wake(p)
        }
        register(app, p)
        reread(p)
    }

    private func wake(_ p: pid_t, silent: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let app = observedApp, var w = wakes[p], w.due(silent: silent, now: now) else { return }
        var role: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
        w.asked(answered: e == .success, now: ProcessInfo.processInfo.systemUptime)
        wakes[p] = w
        count(e == .success ? "gecko-role-asked" : "gecko-role-ask-error-\(-e.rawValue)")
        readAgainLater(e == .success ? GeckoWake.reads : w.keepsTrying ? [GeckoWake.again] : [])
    }

    private func readAgainLater(_ delays: [TimeInterval]) {
        guard !delays.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in delays.forEach { self?.refresh(after: $0) } }
    }

    private func register(_ app: AXUIElement, _ p: pid_t) {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if observer == nil {
            var new: AXObserver?
            guard AXObserverCreate(p, { _, element, name, refcon in
                guard let refcon else { return }
                let me = Unmanaged<FocusKind>.fromOpaque(refcon).takeUnretainedValue()
                if (name as String) == (kAXFocusedWindowChangedNotification as String) { me.windowChanged(element) } else { me.changed(element) }
            }, &new) == .success, let o = new else { hears(p) { $0.never() }; return }
            let e = AXObserverAddNotification(o, app, kAXFocusedUIElementChangedNotification as CFString, refcon)
            guard e == .success else {
                count("focus-no-notifications")
                refused(e, p)
                return
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(o), .defaultMode)
            observer = o
            observed = app
            if hears(p, { $0.late }) == true { count("focus-notifications-late") }
        }
        guard let o = observer else { return }
        let e = AXObserverAddNotification(o, app, kAXFocusedWindowChangedNotification as CFString, refcon)
        switch e {
        case .success, .notificationAlreadyRegistered:
            hears(p) { $0.heard() }
            guard goesOn else { return }
            var w: CFTypeRef?
            let has = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success
            let f = has ? w.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? frame(of: $0 as! AXUIElement) : nil } : nil
            DispatchQueue.main.async { [weak self] in if let self, self.pid == p { self.onHeard?(p, f) } }
        case .cannotComplete:
            count("window-no-notifications")
            refused(e, p)
        default:
            count("window-no-notifications")
            hears(p) { $0.never() }
        }
    }

    private func refused(_ e: AXError, _ p: pid_t) {
        count("notifications-error-\(-e.rawValue)")
        if let again = hears(p, { $0.refused(now: ProcessInfo.processInfo.systemUptime) }) ?? nil { readAgainLater([again]) }
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(window, 0.25)
        var at: CFTypeRef?, size: CFTypeRef?
        var f = CGRect.zero
        return AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &at) == .success
            && AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success
            && at.map { CFGetTypeID($0) == AXValueGetTypeID() && AXValueGetValue($0 as! AXValue, .cgPoint, &f.origin) } == true
            && size.map { CFGetTypeID($0) == AXValueGetTypeID() && AXValueGetValue($0 as! AXValue, .cgSize, &f.size) } == true ? f : nil
    }

    private func windowChanged(_ window: AXUIElement) {
        let p = observedPid, f = frame(of: window)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pid == p else { return }
            self.windowOrdinary = nil
            self.hears(p) { $0.window() }
            self.onWindow?(p, f)
        }
    }

    private func changed(_ notified: AXUIElement) {
        if observedOffice { officeStep(notified, landed: true, again: false); return }
        let p = observedPid
        let began = ProcessInfo.processInfo.systemUptime
        let now = AddressBar.browsers[observedId] == nil ? nil : focused()
        if let now, let b = lastBar, let l = lastElement, let r = lastBarRead, CFEqual(now, b), CFEqual(now, l), goesOn {
            count("focus-still-bar")
            publish(kind: r.kind, text: r.text, role: r.role, moved: false, newField: false, same: heldField(now, r),
                    secure: r.secure, began: began, for: p)
            return
        }
        publish(kind: nil, text: nil, role: nil, moved: false, newField: false, same: nil, for: p)
        var element = notified
        var r: Reading
        if let now, !CFEqual(now, notified) {
            r = read(now)
            element = now
            let n = r.says ? nil : read(notified)
            if let n, n.says {
                element = notified
                r = n
            }
            count(n?.says == true ? "focus-notice-kept" : r.isBar == true ? "focus-asked-bar" : "focus-asked-other")
        } else {
            r = read(notified)
        }
        if r.isBar == true { lastBarRead = r }
        let moved = lastElement.map { !CFEqual($0, element) } ?? true
        lastElement = element
        let new = newField(element, r.text)
        publish(kind: r.kind, text: r.text, role: r.role, moved: moved, newField: new, same: heldField(element, r),
                secure: r.secure, bar: bar(element, r, began: began), holds: new ? holdsRun(element, r) : nil, began: began,
                for: p)
        tellWindow(element, for: p)
        aboveStep(element, r, again: false)
    }

    private func focused() -> AXUIElement? {
        guard let app = observedApp else { return nil }
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success, let f,
              CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        return (f as! AXUIElement)
    }

    private func holdsRun(_ element: AXUIElement, _ r: Reading) -> Bool? {
        guard aboveOn, !r.secure, !IsSecureEventInputEnabled() else { return nil }
        sharedLock.lock()
        let run = runText
        sharedLock.unlock()
        guard let run, !run.isEmpty else { return nil }
        let l = RunHeld.look(AXAboveNode(element), run, wait: FieldWords.askWait)
        count(l.holds.map { $0 ? "run-held-yes" : "run-held-no" } ?? (l.timedOut ? "run-held-timeout" : "run-held-unknown"))
        return l.holds
    }

    private func reread(_ p: pid_t, again: Bool = false, scroll: Bool = false, click: CGPoint? = nil, line: Int? = nil) {
        var lineAsked = line != nil
        defer { if lineAsked, let line { lineFound(p, line, nil) } }
        guard p == observedPid, let app = observedApp else { return }
        ReadsOut.shared.begin(.focus)
        defer { ReadsOut.shared.end(.focus) }
        if observedOffice { officeStep(nil, landed: false, again: again, scroll: scroll); return }
        if observedGecko { wake(p) }
        if hears(p, { $0.due(now: ProcessInfo.processInfo.systemUptime) }) == true { register(app, p) }
        let t0 = CFAbsoluteTimeGetCurrent()
        var focused: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard e == .success, let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else {
            timing(t0, timedOut: e == .cannotComplete)
            if e == .cannotComplete { count("focus-read-timeout") } else { noSecureField(for: p) }
            if observedElectron && e != .cannotComplete {
                count("electron-read-no-focus")
                silent(p)
            }
            if observedGecko && e != .cannotComplete {
                count("gecko-read-no-focus")
                wake(p, silent: true)
            }
            return
        }
        let element = f as! AXUIElement
        let moved = lastElement.map { !CFEqual($0, element) } ?? false
        lastElement = element
        let began = ProcessInfo.processInfo.systemUptime
        var r = read(element)
        if r.isBar == true { lastBarRead = r }
        timing(t0, timedOut: r.timedOut)
        var bar = self.bar(element, r, began: began)
        if let click, r.text == nil, let b = bar, b.place != .bar, let under = barUnder(click, app) {
            r.kind = "address"
            bar = barReading(under, began: began)
            count("address-under-click")
        }
        let new = newField(element, r.text)
        publish(kind: r.kind, text: r.text, role: r.role, moved: moved, newField: new, same: heldField(element, r),
                secure: r.secure, bar: bar, holds: new ? holdsRun(element, r) : nil, began: began, for: p)
        tellWindow(element, for: p)
        lineAsked = false
        aboveStep(element, r, again: again, line: line)
        if observedGecko, let role = r.role {
            if role == "AXWindow" || role == "AXApplication" { wake(p, silent: true) } else { wakes[p]?.read() }
        }
        if observedElectron && r.role != nil {
            if r.outsidePage {
                silent(p)
            } else {
                roleAsked[p]?.asks = 0
            }
        }
    }

    private func silent(_ p: pid_t) {
        guard let app = observedApp else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let asked = roleAsked[p]
        switch ElectronFocus.silent(sinceAsked: asked.map { now - $0.at }, asks: asked?.asks ?? 0, readAgain: readAgain) {
        case .askRole:
            roleAsked[p] = (now, (asked?.asks ?? 0) + 1)
            readAgain = false
            var role: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
            count(e == .success ? "electron-role-asked" : "electron-role-ask-error-\(-e.rawValue)")
        case .readAgain:
            readAgain = true
            count("electron-read-again")
        case .nothing:
            return
        }
        DispatchQueue.main.async { [weak self] in self?.refresh(after: 1.0) }
    }

    private var secureElement: AXUIElement?

    private func stillSecure(_ element: AXUIElement) -> Bool { secureElement.map { CFEqual($0, element) } ?? false }

    private func noSecureField(for p: pid_t) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pid == p else { return }
            self.secureField = false
        }
    }

    private func read(_ element: AXUIElement) -> Reading {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &v)
        guard e == .success, let role = v as? String else {
            if e == .cannotComplete { count("focus-read-timeout") }
            if observedElectron { count("electron-read-failed") }
            return Reading(kind: nil, text: nil, role: nil, secure: stillSecure(element), timedOut: e == .cannotComplete)
        }
        var names: CFArray?
        let n = AXUIElementCopyAttributeNames(element, &names)
        var settable: DarwinBoolean = false
        _ = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
        var sub: CFTypeRef?
        let subRead = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &sub)
        let isBar = AddressBar.browsers[observedId] == nil ? nil : isBar(element, role: role)
        let kind = isBar == true ? "address" : (sub as? String) == (kAXSearchFieldSubrole as String) ? "search" : nil
        let list = n == .success ? (names as? [String] ?? []) : []
        let secure = AboveText.secure(role: role, subrole: sub as? String)
            || subRead == .cannotComplete && stillSecure(element)
        if secure { secureElement = element } else if stillSecure(element) { secureElement = nil }
        if observedElectron {
            guard n == .success else {
                count("electron-read-failed")
                return Reading(kind: kind, text: nil, role: role, secure: secure, timedOut: n == .cannotComplete, isBar: isBar)
            }
            let last = lastTextElement
            let r = ElectronFocus.focus(role: role, names: list, valueSettable: settable.boolValue, focusable: {
                var f: DarwinBoolean = false
                return AXUIElementIsAttributeSettable(element, kAXFocusedAttribute as CFString, &f) == .success
                    ? f.boolValue : nil
            }, fieldOwns: {
                guard let last, !CFEqual(last, element) else { return false }
                var owns: CFTypeRef?
                guard AXUIElementCopyAttributeValue(last, "AXOwns" as CFString, &owns) == .success else { return false }
                return !((owns as? [AnyObject]) ?? []).isEmpty
            }, byKeyboard: { self.reachedByKeyboard(element) })
            count(r.count)
            return Reading(kind: kind, text: r.text, role: role, secure: secure, timedOut: false,
                           settable: settable.boolValue, stands: r.stands, outsidePage: !r.page, isBar: isBar)
        }
        let text = n == .success ? FrontGate.isText(role: role, names: list, valueSettable: settable.boolValue,
                                                    gecko: observedGecko) : nil
        if observedGecko && role == "AXWindow" { count("gecko-read-window") }
        return Reading(kind: kind, text: text, role: role, secure: secure, timedOut: false, settable: settable.boolValue,
                       isBar: isBar)
    }

    private func isBar(_ element: AXUIElement, role: String) -> Bool? {
        guard let telling = AddressBar.browsers[observedId] else { return nil }
        if AddressBar.mayBe(role, telling), let b = lastBar, CFEqual(b, element) { return true }
        var at = element
        let bar = AddressBar.isBar(telling, role: role, id: {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(element, "AXDOMIdentifier" as CFString, &v)
            if e == .success { return v as? String ?? "" }
            return e == .noValue || e == .attributeUnsupported ? "" : nil
        }, up: {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(at, kAXParentAttribute as CFString, &v)
            guard e == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else {
                return e == .noValue || e == .attributeUnsupported ? .none : .noAnswer
            }
            at = v as! AXUIElement
            AXUIElementSetMessagingTimeout(at, 0.25)
            var r: CFTypeRef?
            guard AXUIElementCopyAttributeValue(at, kAXRoleAttribute as CFString, &r) == .success, let role = r as? String
            else { return .noAnswer }
            return .role(role)
        })
        if bar == true { lastBar = element }
        return bar
    }

    private func barReading(_ element: AXUIElement, began: TimeInterval) -> BarFocus.Reading {
        var reading = BarFocus.Reading(.bar, window: window(element), began: began)
        var n: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &n) == .success,
              let count = (n as? NSNumber)?.intValue else { return reading }
        if count == 0 {
            reading.after = 0
            reading.empty = true
            return reading
        }
        if let r = AXMarkBar(element: element).selected(), r.upperBound <= count {
            reading.after = count - r.upperBound
            reading.selected = r
        }
        reading.count = count
        reading.mark = markLeft(element, count)
        return reading
    }

    private func markLeft(_ element: AXUIElement, _ count: Int) -> Int? {
        sharedLock.lock()
        let look = looksForMark > 0 && runText == nil
        sharedLock.unlock()
        guard look, aboveOn, count <= RunHeld.longest, !IsSecureEventInputEnabled() else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v) == .success, let s = v as? String
        else { return nil }
        let units = s.utf16, mark = String(SuggestingField.mark(in: observedId)).utf16.first
        let m = units.firstIndex { $0 == mark }.map { units.distance(from: units.startIndex, to: $0) }
        sharedLock.lock()
        if m == nil { looksForMark -= 1 } else { markedBar = element }
        sharedLock.unlock()
        return m
    }

    private func window(_ element: AXUIElement) -> Int? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let w = v as! AXUIElement
        if let i = windows.firstIndex(where: { CFEqual($0.element, w) }) { return windows[i].id }
        windowsSeen += 1
        windows.append((windowsSeen, w))
        if windows.count > 32 { windows.removeFirst() }
        return windowsSeen
    }
    private var windows: [(id: Int, element: AXUIElement)] = []
    private var windowsSeen = 0

    private(set) var windowOrdinary: Bool?
    private var windowsTold: [Int: Bool] = [:]

    private func tellWindow(_ element: AXUIElement, for p: pid_t) {
        guard let b = PageBrowser.all[observedId], let w = window(element) else { return }
        var ordinary = windowsTold[w]
        if ordinary == nil, let e = windows.first(where: { $0.id == w })?.element {
            var t: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &t) == .success, let title = t as? String {
                var pages: [String] = [], at: AXUIElement? = element
                for _ in 0..<(b == .firefox ? 16 : 0) {
                    var v: CFArray?
                    guard let e = at, AXUIElementCopyMultipleAttributeValues(e, [kAXRoleAttribute, kAXDescriptionAttribute,
                          kAXParentAttribute] as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &v) == .success,
                          let a = v as? [AnyObject], a.count == 3, a[0] as? String != kAXWindowRole else { break }
                    if a[0] as? String == "AXWebArea", let n = a[1] as? String { pages.append(n) }
                    at = CFGetTypeID(a[2]) == AXUIElementGetTypeID() ? (a[2] as! AXUIElement) : nil
                }
                ordinary = PageBrowser.ordinary(b, title: title, pages: pages)
                windowsTold[w] = ordinary
            }
        }
        DispatchQueue.main.async { [weak self] in if self?.pid == p { self?.windowOrdinary = ordinary } }
    }

    private func bar(_ element: AXUIElement, _ r: Reading, began: TimeInterval) -> BarFocus.Reading? {
        guard AddressBar.browsers[observedId] != nil else { return nil }
        if r.isBar == true { return barReading(element, began: began) }
        if r.stands || Self.suggestion.contains(r.role ?? "") { return nil }
        let otherField = r.text == true && r.isBar == false
        guard otherField || r.text == false || r.role == "AXWebArea" else { return .init(.unknown, began: began) }
        return .init(.elsewhere, otherField: otherField, window: window(element), began: began)
    }

    private func barUnder(_ p: CGPoint, _ app: AXUIElement) -> AXUIElement? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success, var at = found else {
            return nil
        }
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(at, 0.25)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(at, kAXRoleAttribute as CFString, &v) == .success, let role = v as? String
            else { return nil }
            if let telling = AddressBar.browsers[observedId], AddressBar.mayBe(role, telling), isBar(at, role: role) == true {
                return at
            }
            if AddressBar.roles.contains(role) { return nil }
            var up: CFTypeRef?
            guard AXUIElementCopyAttributeValue(at, kAXParentAttribute as CFString, &up) == .success, let up,
                  CFGetTypeID(up) == AXUIElementGetTypeID() else { return nil }
            at = up as! AXUIElement
        }
        return nil
    }

    private func reachedByKeyboard(_ element: AXUIElement) -> Bool {
        moveLock.lock()
        let key = movedByKeyAt, click = clickedAt
        moveLock.unlock()
        let now = CFAbsoluteTimeGetCurrent()
        if click > keyReachedSince {
            keyReached.removeAll()
            keyReachedSince = now
        }
        let known = keyReached.contains { CFEqual($0, element) }
        guard ElectronFocus.byKeyboard(known: known, sinceKey: now - key, sinceClick: now - click,
                                       sinceFront: now - frontSince) else { return false }
        if !known {
            keyReached.append(element)
            if keyReached.count > Self.keyReachedMost { keyReached.removeFirst() }
        }
        return true
    }

    private struct Reading {
        var kind: String?
        var text: Bool?
        var role: String?
        var secure: Bool
        var timedOut: Bool
        var settable = false
        var stands = false
        var outsidePage = false
        var isBar: Bool?
        var says: Bool {
            guard let role else { return false }
            return isBar == true || text != nil || !["AXWindow", "AXApplication", "AXGroup"].contains(role)
        }
    }

    private static let maybeField: Set<String> = ["AXWebArea", "AXTextArea", "AXTextField", "AXComboBox", "AXGroup"]
    private static let suggestion: Set<String> = ["AXStaticText", "AXMenuItem", "AXRow", "AXCell"]

    private func aboveStep(_ element: AXUIElement, _ r: Reading, again: Bool, line: Int? = nil) {
        guard aboveOn else {
            if let line { lineFound(observedPid, line, nil) }
            return
        }
        defer { if above.held == nil { aboveField = nil } }
        let field: Bool?
        if r.secure || IsSecureEventInputEnabled() {
            field = false
            count(r.secure ? "above-skipped-secure-field" : "above-skipped-secure-input")
        } else if r.stands {
            field = nil
        } else if let t = r.text {
            field = t
        } else if let role = r.role {
            field = Self.maybeField.contains(role) ? true : Self.suggestion.contains(role) ? nil : false
        } else {
            field = nil
        }
        let pageBox = r.text == true || r.settable
        let ownText = r.isBar != true
        switch above.focused(element, field: field, again: again) {
        case .none:
            if let line { lineFound(observedPid, line, nil) }
        case .drop:
            publishAbove(nil, for: observedPid)
            if let line { lineFound(observedPid, line, nil) }
        case .read(let g):
            aboveField = (element, r)
            startReading(element, gen: g, again: again, pageBox: pageBox, ownText: ownText, role: r.role,
                         search: r.kind == "search", line: line, text: r.text == true)
        case .dropAndRead(let g):
            aboveField = (element, r)
            publishAbove(nil, for: observedPid)
            startReading(element, gen: g, again: false, pageBox: pageBox, ownText: ownText, role: r.role,
                         search: r.kind == "search", line: line, text: r.text == true)
        }
    }
    private var aboveField: (element: AXUIElement, reading: Reading)?

    private func heldField(_ element: AXUIElement, _ r: Reading) -> Bool? {
        guard let role = r.role else { return nil }
        return r.stands || r.text == nil && Self.suggestion.contains(role)
            || aboveField.map { CFEqual($0.element, element) } ?? false
    }

    private var landed: AboveCaret?

    private func startReading(_ element: AXUIElement, gen g: Int, again: Bool, pageBox: Bool, ownText: Bool, role: String?,
                              search: Bool = false, line: Int? = nil, text: Bool = false) {
        let p = observedPid
        let files = search && readFileNames && FileNames.apps.contains(observedId)
        let guarded = FrontGate.isGuarded(observedId)
        let electron = observedElectron
        let names = electron && AboveText.nameApps.contains(observedId)
        let bar = barApps.contains(observedId) && BarField.roles.contains(role ?? "")
        aboveQueue.async { [weak self] in
            guard let self else { return }
            var lineAsked = line != nil
            defer { if lineAsked, let line { self.lineFound(p, line, nil) } }
            guard self.above.current(g) else { self.count("above-stale"); return }
            guard !IsSecureEventInputEnabled() else { self.count("above-skipped-secure-input"); return }
            ReadsOut.shared.begin(.above)
            defer { ReadsOut.shared.end(.above) }
            guard let node = AXAboveNode.focused(pid: p, expected: element, wait: AboveText.perAsk) else {
                self.count("above-focus-moved")
                return
            }
            var pageBox = pageBox
            var ownOnly = false
            var seen = FrontGate.WindowSeen.unknown
            if guarded {
                seen = AXAboveNode.windowSeen(node.element, wait: AboveText.perAsk)
                if seen == .writing {
                    pageBox = true
                } else {
                    self.count(seen == .other ? "above-skipped-not-writing" : "above-skipped-window-unknown")
                    guard text, role != "AXWebArea" else { return }
                    ownOnly = true
                    self.count("above-own-text-only")
                }
            }
            let boxKind: PlaceKind.Box? = ownOnly ? PlaceKind.Box(search: search, window: seen) : nil
            let box = ownText && !bar ? (line != nil ? .read : self.above.box(g)) : .none
            let began = ProcessInfo.processInfo.systemUptime
            let r = AboveText.read(node, box: box, pageBox: pageBox, ownOnly: ownOnly,
                                   typed: { [weak self] n in
                                       guard let self, let a = n as? AXAboveNode else { return false }
                                       return self.above.wasTyped(a.element)
                                   },
                                   across: true,
                                   names: names,
                                   pageKind: self.readPageKind && !guarded,
                                   chat: self.readChatNames && !ownOnly,
                                   replaces: again ? { [weak self] in AboveText.touches($0, landed: self?.landed) } : nil,
                                   wanted: { [weak self] in self?.above.current(g) ?? false })
            if box == .read { self.landed = r.caret }
            let typedDuring = box == .read && self.above.typedSince(g)
            var names = ["above-read", r.web ? "above-in-page" : "above-in-window",
                         "above-field-\(AboveText.roleName(r.fieldRole))", Self.charsBucket(r.text?.count ?? 0),
                         Self.msBucket(r.ms)]
            if r.secure { names.append("above-skipped-secure-field") }
            if r.bounded { names.append("above-in-dialog") }
            if r.across { names.append("above-across") }
            for s in r.partsSkipped.sorted() { names.append("above-part-\(AboveText.roleName(s))") }
            if r.hiddenSkipped > 0 { names.append("above-hidden-skipped") }
            if r.besideSkipped > 0 { names.append("above-beside-skipped") }
            if r.names > 0 { names.append("above-names-read") }
            if r.classAsks > 0 && r.classUnanswered == r.classAsks { names.append("above-names-no-classes") }
            if r.headerSought {
                if r.headerChars > 0 {
                    names.append("above-header-read")
                    names.append(Self.headerBucket(r.headerChars))
                    if r.headerLabel { names.append("above-header-label") }
                } else {
                    names.append("above-header-missing")
                }
            }
            if self.readChatNames && !r.web {
                if r.chat != nil { names.append("above-chat-title") }
                if r.labels > 0 { names.append("above-chat-labels") }
                if !r.senders.isEmpty { names.append("above-chat-senders") }
            }
            if r.timedOut { names.append("above-timeout") }
            if r.cancelled { names.append("above-cancelled") }
            if !ownText { names.append("above-box-address") }
            if pageBox && r.fieldRole == "AXWebArea" { names.append(guarded ? "above-page-box-writing" : "above-page-box") }
            switch box {
            case .none: break
            case .keep: names.append(r.keepBox ? "above-box-keep" : "above-box-selected")
            case .typedBefore: names.append("above-box-typed-before")
            case .read:
                names.append("above-box-\(r.boxPath)")
                names.append(Self.charsBucket((r.before?.count ?? 0) + (r.after?.count ?? 0), "above-box-chars"))
                if r.after != nil { names.append("above-box-after") }
                if let k = r.caretKnown { names.append(k ? "above-box-caret-known" : "above-box-caret-unknown") }
                if typedDuring { names.append("above-box-typed-during-read") }
            }
            if electron { names += names.map { "electron-" + $0 } }
            names.append("above")
            names.append(Self.charsBucket(r.text?.count ?? 0, "above-chars"))
            if r.ms >= 100 { names.append("above-ms-100-plus") }
            if box == .read {
                names.append(Self.charsBucket((r.before?.count ?? 0) + (r.after?.count ?? 0), "above-box-chars"))
            }
            var send = AboveText.send(r, again: again, typedDuring: typedDuring)
            if let line, box == .read {
                if var s = send, !typedDuring {
                    s.before = ""
                    send = s
                }
                lineAsked = false
                let found = r.caret.map { c in
                    LineFound(before: r.before ?? "", after: r.after ?? "", selected: c.length > 0, count: c.count,
                              typedDuring: typedDuring, box: boxKind)
                } ?? (r.boxPath == "empty" ? LineFound(before: "", after: "", selected: false, count: 0, typedDuring: typedDuring,
                                                       box: boxKind)
                      : nil)
                names.append(found == nil ? "line-read-unread" : typedDuring ? "line-read-typed-during"
                             : found?.selected == true ? "line-read-selected" : "line-read")
                self.lineFound(p, line, found)
            }
            if files && self.above.current(g) {
                var late = false
                if let w = node.window(wait: AboveText.perAsk, timedOut: &late) {
                    let f = FileNames.read(w, clock: { ProcessInfo.processInfo.systemUptime })
                    let n = f.names.count
                    names.append(n == 0 ? "above-files-none" : "above-files-sent")
                    names.append(n == 0 ? "above-files-count-0" : n < 10 ? "above-files-count-1-9"
                                 : n < 50 ? "above-files-count-10-49" : n < 100 ? "above-files-count-50-99"
                                 : "above-files-count-100")
                    if f.fromRows > 0 { names.append("above-files-from-rows") }
                    if f.fromImages > 0 { names.append("above-files-from-images") }
                    if f.fromLists > 0 { names.append("above-files-from-lists") }
                    if let why = f.stopped { names.append("above-files-stopped-\(why)") }
                    if f.timedOut { names.append("above-files-timeout") }
                    names.append(f.ms < 50 ? "above-files-ms-under-50" : f.ms < 150 ? "above-files-ms-50-149"
                                 : "above-files-ms-150-plus")
                    names.append("above-files")
                    if n > 0 {
                        var withFiles = send ?? AboveSend()
                        withFiles.files = f.names
                        send = withFiles
                    }
                } else {
                    names.append(late ? "above-files-window-timeout" : "above-files-no-window")
                }
            }
            let toSend = send
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for n in names { self.onCount?(n) }
                let counts = self.above.current(g) && self.pid == p
                if counts {
                    self.page.read(r.pageKind)
                    self.onAboveRead?(p, r.web, r.timedOut, began)
                }
                guard let send = toSend else { return }
                guard counts else { self.onCount?("above-stale"); return }
                self.onAbove?(p, send, boxKind)
            }
        }
    }

    private func observeOffice(_ p: pid_t, id: String) {
        aboveOn = true
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, Float(OfficeAbove.budget))
        observedApp = app
        observedPid = p
        observedId = id
        observedOffice = true
        frontSince = CFAbsoluteTimeGetCurrent()
        officeTries = 0
        registerOffice(app, p)
        officeStep(nil, landed: true, again: false)
    }

    private func registerOffice(_ app: AXUIElement, _ p: pid_t) {
        officeTries += 1
        officeTriedAt = ProcessInfo.processInfo.systemUptime
        var o: AXObserver?
        guard AXObserverCreate(p, { _, element, _, refcon in
            guard let refcon else { return }
            Unmanaged<FocusKind>.fromOpaque(refcon).takeUnretainedValue().changed(element)
        }, &o) == .success, let o else {
            count("above-office-no-observer")
            return
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXUIElementSetMessagingTimeout(app, Float(OfficeAbove.registerWait))
        let e = AXObserverAddNotification(o, app, kAXFocusedUIElementChangedNotification as CFString, refcon)
        AXUIElementSetMessagingTimeout(app, Float(OfficeAbove.budget))
        guard e == .success else {
            count("above-office-no-notifications-\(-e.rawValue)")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(o), .defaultMode)
        observer = o
        observed = app
        count(officeTries == 1 ? "above-office-notifications" : "above-office-notifications-late")
    }

    private func officeStep(_ notified: AXUIElement?, landed: Bool, again: Bool, scroll: Bool = false) {
        guard aboveOn, let app = observedApp else { return }
        let p = observedPid
        if let e = notified { officeStrikes.focus(e) }
        var blocked: String?
        if let why = OfficeAbove.plan(landed: landed, again: again, scroll: scroll, stopped: officeStrikes.stopped,
                                      inFront: { blocked = Self.frontBlocker(p); return blocked == nil }(),
                                      secureInput: IsSecureEventInputEnabled()) {
            if why == "secure-input", above.focused(nil, field: false) == .drop { publishAbove(nil, for: p) }
            if why != "not-asked" { count("above-office-\(why)") }
            return
        }
        if observer == nil,
           OfficeAbove.registerAgain(tries: officeTries, since: ProcessInfo.processInfo.systemUptime - officeTriedAt) {
            registerOffice(app, p)
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        let deadline = t0 + OfficeAbove.budget
        func left() -> Float { Float(max(0.002, deadline - ProcessInfo.processInfo.systemUptime)) }
        var asks = 0
        let element: AXUIElement
        if let e = notified {
            element = e
        } else {
            asks += 1
            AXUIElementSetMessagingTimeout(app, left())
            var f: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f)
            guard e == .success, let f, CFGetTypeID(f) == AXUIElementGetTypeID() else {
                officeEnded(nil, t0: t0, asks: asks, timedOut: e == .cannotComplete, names: ["above-office-no-focus"])
                return
            }
            element = f as! AXUIElement
        }
        var names: [String] = []
        let document: Bool
        if let last = officeLast, CFEqual(last.element, element) {
            document = last.document
        } else {
            asks += 1
            AXUIElementSetMessagingTimeout(element, left())
            var out: CFArray?
            let e = AXUIElementCopyMultipleAttributeValues(element, [kAXRoleAttribute, kAXSubroleAttribute] as CFArray,
                                                           AXCopyMultipleAttributeOptions(rawValue: 0), &out)
            let a = e == .success ? (out as? [AnyObject] ?? []) : []
            guard a.count == 2, let role = a[0] as? String else {
                officeEnded(element, t0: t0, asks: asks, timedOut: e == .cannotComplete, names: ["above-office-no-role"])
                return
            }
            let sub = a[1] as? String
            var list: [String] = []
            if role == "AXTextArea" {
                asks += 1
                AXUIElementSetMessagingTimeout(element, left())
                var n: CFArray?
                let e2 = AXUIElementCopyAttributeNames(element, &n)
                guard e2 == .success else {
                    officeEnded(element, t0: t0, asks: asks, timedOut: e2 == .cannotComplete,
                                names: ["above-office-no-names"])
                    return
                }
                list = n as? [String] ?? []
            }
            document = OfficeAbove.document(role: role, subrole: sub, names: list)
            officeLast = (element, document)
            names.append("above-office-focus-\(AboveText.roleName(role))")
            if list.contains(where: { OfficeAbove.webMarks.contains($0) }) { names.append("above-office-focus-in-page") }
            if !document { names.append("above-office-not-document") }
        }
        switch above.focused(element, field: document, again: again) {
        case .none:
            officeEnded(element, t0: t0, asks: asks, timedOut: false, names: names)
        case .drop:
            publishAbove(nil, for: p)
            officeEnded(element, t0: t0, asks: asks, timedOut: false, names: names)
        case .read(let g):
            readOffice(element, gen: g, again: again, t0: t0, deadline: deadline, asks: asks, names: names)
        case .dropAndRead(let g):
            publishAbove(nil, for: p)
            readOffice(element, gen: g, again: false, t0: t0, deadline: deadline, asks: asks, names: names)
        }
    }

    private func readOffice(_ element: AXUIElement, gen g: Int, again: Bool, t0: TimeInterval, deadline: TimeInterval,
                            asks: Int, names: [String]) {
        ReadsOut.shared.begin(.above)
        defer { ReadsOut.shared.end(.above) }
        let p = observedPid
        let held = above.box(g)
        let box = OfficeAbove.box(held, sinceTextKey: above.sinceTextKey())
        var r = OfficeAbove.read(AXAboveNode(element), box: box, deadline: deadline,
                                 clock: { ProcessInfo.processInfo.systemUptime },
                                 wanted: { [weak self] in self?.above.current(g) ?? false })
        r.ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        let abandoned = OfficeAbove.abandoned(ms: r.ms, timedOut: r.timedOut)
        let typedDuring = box == .read && above.typedSince(g)
        var n = names + ["above-read", "above-in-window", "above-field-AXTextArea", "above-office-read",
                         Self.msBucket(r.ms), "above"]
        let keyJustBefore = held == .read && box == .none
        if keyJustBefore { n.append("above-office-key-just-before") }
        switch box {
        case .none: break
        case .keep: n.append("above-box-keep")
        case .typedBefore: n.append("above-box-typed-before")
        case .read:
            n.append("above-box-\(r.boxPath)")
            n.append(Self.charsBucket(r.before?.count ?? 0, "above-box-chars"))
            n.append(Self.charsBucket(r.before?.count ?? 0, "above-box-chars"))
            if typedDuring { n.append("above-box-typed-during-read") }
        }
        if r.cancelled { n.append("above-cancelled") }
        let send = abandoned || keyJustBefore ? nil : AboveText.send(r, again: again, typedDuring: typedDuring)
        officeEnded(element, t0: t0, asks: asks + r.asks, timedOut: r.timedOut, names: n, ms: r.ms)
        guard let send else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.above.current(g), self.pid == p else { self.onCount?("above-stale"); return }
            self.onAbove?(p, send, nil)
        }
    }

    private func officeEnded(_ element: AXUIElement?, t0: TimeInterval, asks: Int, timedOut: Bool, names: [String],
                             ms given: Double? = nil) {
        var n = names
        if asks > 0 {
            let ms = given ?? (ProcessInfo.processInfo.systemUptime - t0) * 1000
            let over = OfficeAbove.abandoned(ms: ms, timedOut: timedOut)
            n.append(ms < 20 ? "above-office-ms-under-20" : ms < 50 ? "above-office-ms-20-49"
                     : ms <= 100 ? "above-office-ms-50-100" : "above-office-ms-over-100")
            if over {
                n.append("above-office-abandoned")
                n.append("above-office-abandoned")
            }
            if officeStrikes.record(element, over: over) { n.append("above-office-stop") }
        }
        guard !n.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in for x in n { self?.onCount?(x) } }
    }

    private static func frontBlocker(_ p: pid_t) -> String? {
        let hosts = Set(FieldWatch.spotlightHosts.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .map(\.processIdentifier))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var windows: [OfficeAbove.Window] = []
        for w in list {
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            windows.append(OfficeAbove.Window(layer: layer,
                                              owner: (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0,
                                              width: (b["Width"] as? NSNumber)?.doubleValue ?? 0,
                                              height: (b["Height"] as? NSNumber)?.doubleValue ?? 0,
                                              onScreen: (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
                                              alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0))
            if layer == 0 { break }
        }
        switch OfficeAbove.blocker(p, windows: windows, panelHosts: hosts) {
        case nil: return nil
        case .panel?: return "spotlight"
        case .noWindow?: return "none"
        case .window(let o)?:
            return AboveText.appName(NSRunningApplication(processIdentifier: o)?.bundleIdentifier ?? "process")
        }
    }

    static func charsBucket(_ n: Int, _ name: String = "above-chars") -> String {
        n == 0 ? "\(name)-0" : n < 300 ? "\(name)-1-299" : n < 1000 ? "\(name)-300-999" : "\(name)-1000-plus"
    }

    static func headerBucket(_ n: Int) -> String {
        n < 20 ? "above-header-chars-1-19" : n < 50 ? "above-header-chars-20-49" : n < 100 ? "above-header-chars-50-99"
            : n < 200 ? "above-header-chars-100-199" : "above-header-chars-200-plus"
    }

    static func msBucket(_ ms: Double) -> String {
        ms < 20 ? "above-ms-under-20" : ms < 50 ? "above-ms-20-49" : ms < 100 ? "above-ms-50-99" : "above-ms-100-plus"
    }

    private func lineFound(_ p: pid_t, _ at: Int, _ found: LineFound?) {
        DispatchQueue.main.async { [weak self] in self?.onLineRead?(p, at, found) }
    }

    private func publishAbove(_ send: AboveSend?, for p: pid_t) {
        DispatchQueue.main.async { [weak self] in
            if send == nil { self?.page.dropped() }
            self?.onAbove?(p, send, nil)
        }
    }

    private func timing(_ t0: CFAbsoluteTime, timedOut: Bool) {
        guard observedGecko || observedElectron else { return }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let app = observedGecko ? "gecko" : "electron"
        count(timedOut ? "\(app)-read-timeout" : ms < 5 ? "\(app)-read-under-5ms" : ms < 50 ? "\(app)-read-5-50ms"
              : "\(app)-read-over-50ms")
    }

    private func newField(_ element: AXUIElement, _ text: Bool?) -> Bool {
        guard text == true else { return false }
        defer { lastTextElement = element }
        return lastTextElement.map { !CFEqual($0, element) } ?? false
    }

    private func publish(kind k: String?, text: Bool?, role: String?, moved: Bool, newField: Bool, same: Bool?,
                         secure: Bool? = nil, bar: BarFocus.Reading? = nil, holds: Bool? = nil, began: TimeInterval? = nil,
                         for p: pid_t) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pid == p else { return }
            let late = (began ?? self.kindFrom) < self.kindFrom
            self.kind = late ? nil : k
            if let secure, !late { self.secureField = secure }
            self.page.focus(same: late ? nil : same)
            self.onFocus?(p, text, role, moved, newField, bar, holds, began)
        }
    }

    private func count(_ name: String) {
        DispatchQueue.main.async { [weak self] in self?.onCount?(name) }
    }

    private func askable(id: String, path: String) -> Engine? {
        if id.hasPrefix("com.microsoft.") || path.isEmpty || Self.never.contains(id) { return nil }
        if let e = engines[path] { return e }
        let e = Self.engine(path)
        engines[path] = e
        return e
    }

    private static let never: Set<String> = AuthGuard.apps.union(["com.jacknaimer.naimer-keyboard"])

    private static func engine(_ path: String) -> Engine {
        let fm = FileManager.default
        if fm.fileExists(atPath: path + "/Contents/MacOS/XUL") { return .gecko }
        let frameworks = path + "/Contents/Frameworks"
        guard let names = try? fm.contentsOfDirectory(atPath: frameworks) else { return .native }
        if names.contains(where: { $0.contains("XUL") }) { return .gecko }
        let marks = ["Electron", "Chromium", "Chrome", "CEF", "Edge", "Brave", "Opera", "Vivaldi"]
        if names.contains(where: { n in marks.contains { n.contains($0) } }) { return .chromium }
        if let e = fm.enumerator(atPath: frameworks) {
            while let p = e.nextObject() as? String {
                if p.hasSuffix("Helper (Renderer).app") { return .chromium }
                if e.level >= 4 { e.skipDescendants() }
            }
        }
        return .native
    }
}

private struct AXMarkBar: MarkBar {
    let element: AXUIElement

    func select(_ r: Range<Int>) -> Bool {
        var range = CFRange(location: r.lowerBound, length: r.count)
        guard let v = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, v) == .success
    }

    func selected() -> Range<Int>? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 else { return nil }
        return r.location..<(r.location + r.length)
    }

    func replaceSelected(with text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
