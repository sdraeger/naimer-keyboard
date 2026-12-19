// A double-tap of the right Option key switches the keyboard on or off; a third quick tap changes between ten keys and 26.
import Cocoa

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
    static var key: UInt16 { Keys.onOffOption(Keys.handSet) }
    private var monitor: Any?
    private var waiting: Timer?
    private var taps = Taps()
    private var down = false
    private let twice: () -> Void
    private let thrice: () -> Void

    init(_ twice: @escaping () -> Void, thrice: @escaping () -> Void) {
        self.twice = twice
        self.thrice = thrice
    }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in self?.seen(e) }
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
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        waiting?.invalidate()
        waiting = nil
    }

    private func seen(_ e: NSEvent) {
        if e.type == .keyDown {
            if taps.two, e.cgEvent?.getIntegerValueField(.eventSourceUserData) == KeyTap.ownTag { return }
            taps.other()
            return
        }
        guard e.keyCode == Self.key else { taps.other(); return }
        let pressed = e.modifierFlags.contains(.option)
        guard pressed, !down else { down = pressed; return }
        down = true
        switch taps.press(at: e.timestamp) {
        case 2: twice()
        case 3: thrice()
        default: break
        }
    }
}
