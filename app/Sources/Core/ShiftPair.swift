// Both Shift keys pressed one after the other: left then right for the last word, right then left for the whole line.
import Foundation

struct ShiftPair {
    enum Gesture: Equatable { case leftFirst, rightFirst, typed, hold }
    var holdTime: TimeInterval = 0.2
    private(set) var down: Set<UInt16> = []
    private var downAt: [UInt16: TimeInterval] = [:]
    private var clean = false
    private var bothSince: TimeInterval?
    private var gap: TimeInterval = 0
    private(set) var leftFirst = true
    private var keyDuring = false
    private(set) var noCapital = false
    private(set) var lastBoth: TimeInterval?
    private(set) var lastGap: TimeInterval?
    var backTime: TimeInterval = 0.25
    private var lastStep: (press: TimeInterval, leftFirst: Bool, back: Bool)?
    private(set) var back = false
    private(set) var stepGap: TimeInterval?
    private(set) var spaceShift: UInt16?

    mutating func shift(_ code: UInt16, down isDown: Bool, at time: TimeInterval) -> Gesture? {
        guard code == Keys.leftShift || code == Keys.rightShift else { return nil }
        if isDown {
            if down.isEmpty { clean = true }
            guard down.insert(code).inserted else { return nil }
            downAt[code] = time
            if down.count == 2 && clean {
                let other = code == Keys.leftShift ? Keys.rightShift : Keys.leftShift
                bothSince = time
                gap = max(0, time - (downAt[other] ?? time))
                leftFirst = other == Keys.leftShift || spaceShift != nil
                keyDuring = false
                noCapital = true
            }
            return nil
        }
        guard down.remove(code) != nil else { return nil }
        downAt[code] = nil
        defer {
            if down.isEmpty {
                noCapital = false
                clean = false
                lastStep = nil
            }
        }
        guard let since = bothSince else { return nil }
        bothSince = nil
        clean = true
        lastBoth = time - since
        lastGap = gap
        back = false
        stepGap = nil
        if keyDuring {
            lastStep = nil
            return .typed
        }
        if time - since + 1e-6 >= holdTime {
            lastStep = nil
            return .hold
        }
        if let s = lastStep {
            stepGap = since - s.press
            back = s.leftFirst == leftFirst && !s.back && since - s.press <= backTime + 1e-6
        }
        lastStep = (since, leftFirst, back)
        return leftFirst ? .leftFirst : .rightFirst
    }

    var gesture: Bool { bothSince != nil }

    func spaceFor(at time: TimeInterval) -> UInt16? {
        guard spaceShift == nil, down.count == 1, let held = down.first, clean, let at = downAt[held],
              time - at + 1e-6 >= holdTime else { return nil }
        return held == Keys.leftShift ? Keys.rightShift : Keys.leftShift
    }

    mutating func spaceDown(at time: TimeInterval) -> UInt16? {
        guard let other = spaceFor(at: time) else { return nil }
        spaceShift = other
        return other
    }

    mutating func spaceUp() -> UInt16? {
        defer { spaceShift = nil }
        return spaceShift
    }

    mutating func key() {
        clean = false
        lastStep = nil
        if bothSince != nil { keyDuring = true }
    }

    static func isDown(_ code: UInt16, flags: UInt64) -> Bool {
        code == Keys.leftShift ? flags & Keys.leftShiftBit != 0 : flags & Keys.rightShiftBit != 0
    }

    mutating func reset() {
        down = []
        downAt = [:]
        clean = false
        bothSince = nil
        gap = 0
        keyDuring = false
        noCapital = false
        lastBoth = nil
        lastGap = nil
        lastStep = nil
        back = false
        stepGap = nil
        spaceShift = nil
    }

    static func bin(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        guard ms < 1000 else { return "both-shift-ms-1000-plus" }
        let lo = max(0, Int(ms / 50)) * 50
        return "both-shift-ms-\(lo)-\(lo + 50)"
    }

    static func stepBin(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        var lo = 0
        for edge in [100, 150, 200, 225, 250, 275, 300, 350, 400, 500, 700, 1000] {
            if ms < Double(edge) { return "\(lo)-\(edge)" }
            lo = edge
        }
        return "1000-plus"
    }

    static func gapBin(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        for (edge, name) in [(10.0, "0-10"), (20, "10-20"), (30, "20-30"), (40, "30-40"), (60, "40-60"), (80, "60-80"),
                             (120, "80-120"), (200, "120-200")] where ms < edge {
            return name
        }
        return "200-plus"
    }
}
