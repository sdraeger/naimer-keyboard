// A double-tap of the configured modifier key switches the keyboard on or off; a third quick tap changes between 10 and 26 keys.
import Cocoa
import CoreGraphics

enum ToggleKey: String, CaseIterable {
    case auto
    case rightOption
    case leftOption
    case capsLock
    case fn

    static var current: ToggleKey {
        ToggleKey(rawValue: UserDefaults.standard.string(forKey: "toggleKey") ?? "") ?? .auto
    }

    static func save(_ key: ToggleKey) {
        if key == .auto {
            UserDefaults.standard.removeObject(forKey: "toggleKey")
        } else {
            UserDefaults.standard.set(key.rawValue, forKey: "toggleKey")
        }
        UserDefaults.standard.synchronize()
    }

    var resolvedKeyCode: UInt16 {
        switch self {
        case .auto: return Keys.onOffOption(Keys.handSet)
        case .rightOption: return Keys.rightOption
        case .leftOption: return Keys.leftOption
        case .capsLock: return 57
        case .fn: return 63
        }
    }

    var menuTitle: String {
        switch self {
        case .auto: return "Auto (Right ⌥, Left ⌥ for Left Hand)"
        case .rightOption: return "Right Option (⌥)"
        case .leftOption: return "Left Option (⌥)"
        case .capsLock: return "Caps Lock (⇪)"
        case .fn: return "Fn (Globe)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return Keys.handSet == .left ? "Left ⌥" : "Right ⌥"
        case .rightOption: return "Right ⌥"
        case .leftOption: return "Left ⌥"
        case .capsLock: return "Caps Lock"
        case .fn: return "Fn"
        }
    }
}

struct Taps {
    static let window: TimeInterval = 0.4
    private var last: TimeInterval = 0
    private(set) var two = false

    mutating func other() {
        last = 0
        two = false
    }

    mutating func press(at t: TimeInterval) -> Int {
        let quick = last > 0 && t - last <= Self.window
        if quick && two {
            other()
            return 3
        }
        last = t
        two = quick
        return quick ? 2 : 1
    }
}

final class DoubleTap {
    static var key: UInt16 { ToggleKey.current.resolvedKeyCode }
    private var tapPort: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var waiting: Timer?
    private var taps = Taps()
    private var down = false
    private var lastCapsOn: Bool?
    private var lastCapsAt: TimeInterval = 0
    private let twice: () -> Void
    private let thrice: () -> Void

    init(_ twice: @escaping () -> Void, thrice: @escaping () -> Void) {
        self.twice = twice
        self.thrice = thrice
    }

    deinit { stop() }

    func resetState() {
        down = false
        lastCapsOn = nil
        lastCapsAt = 0
        taps.other()
    }

    func start() {
        stop()
        // A listen-only CGEventTap on .commonModes still fires while the menu bar NSMenu is open (NSEventTrackingRunLoopMode).
        if AXIsProcessTrusted(), startEventTap() {
            return
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in
            self?.seen(e)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in
            self?.seen(e)
            return e
        }
        if !AXIsProcessTrusted() {
            waiting = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                self?.waiting = nil
                self?.start()
            }
        }
    }

    func stop() {
        if let port = tapPort {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let src = tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        tapPort = nil
        tapSource = nil
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        localMonitor = nil
        waiting?.invalidate()
        waiting = nil
        resetState()
    }

    private func startEventTap() -> Bool {
        let mask: CGEventMask = (CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue))
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: doubleTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tapPort = port
        tapSource = src
        return true
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = tapPort, AXIsProcessTrusted() {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return
        case .keyDown:
            if taps.two, event.getIntegerValueField(.eventSourceUserData) == KeyTap.ownTag { return }
            taps.other()
        case .flagsChanged:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            handleModifier(keyCode: code, flags: event.flags, timestamp: Double(event.timestamp) / 1e9)
        default:
            break
        }
    }

    private func seen(_ e: NSEvent) {
        if e.type == .keyDown {
            if taps.two, e.cgEvent?.getIntegerValueField(.eventSourceUserData) == KeyTap.ownTag { return }
            taps.other()
            return
        }
        var flags: CGEventFlags = []
        if e.modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
        if e.modifierFlags.contains(.capsLock) { flags.insert(.maskAlphaShift) }
        if e.modifierFlags.contains(.function) { flags.insert(.maskSecondaryFn) }
        handleModifier(keyCode: e.keyCode, flags: flags, timestamp: e.timestamp)
    }

    private func handleModifier(keyCode: UInt16, flags: CGEventFlags, timestamp: TimeInterval) {
        let target = Self.key
        guard keyCode == target else { taps.other(); return }
        if target == 57 {
            let capsOn = flags.contains(.maskAlphaShift)
            if let prev = lastCapsOn, prev == capsOn { return }
            if timestamp - lastCapsAt < 0.03 { return }
            lastCapsOn = capsOn
            lastCapsAt = timestamp
            fireTap(at: timestamp)
            return
        }
        let active: Bool
        switch target {
        case 63: active = flags.contains(.maskSecondaryFn)
        default: active = flags.contains(.maskAlternate)
        }
        guard active, !down else { down = active; return }
        down = true
        fireTap(at: timestamp)
    }

    private func fireTap(at timestamp: TimeInterval) {
        switch taps.press(at: timestamp) {
        case 2: twice()
        case 3: thrice()
        default: break
        }
    }
}

private func doubleTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<DoubleTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
