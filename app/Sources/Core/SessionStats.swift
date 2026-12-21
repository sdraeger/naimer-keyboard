// Daily typing session statistics persisted in UserDefaults (resets automatically each calendar day).
import Foundation

final class SessionStats {
    static let shared = SessionStats()

    private static let keyDate = "statsDate"
    private static let keyWords = "statsWords"
    private static let keyCorrections = "statsCorrections"
    private static let keyActiveSeconds = "statsActiveSeconds"
    private static let keyDecodeSum = "statsDecodeSumMs"
    private static let keyDecodeCount = "statsDecodeCount"

    private var dateKey: String
    private(set) var wordsTyped: Int
    private(set) var corrections: Int
    private(set) var activeSeconds: Double
    private var decodeSumMs: Double
    private var decodeCount: Int
    private var lastKeyAt: TimeInterval?

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {
        let d = UserDefaults.standard
        let today = Self.todayKey()
        if d.string(forKey: Self.keyDate) == today {
            dateKey = today
            wordsTyped = d.integer(forKey: Self.keyWords)
            corrections = d.integer(forKey: Self.keyCorrections)
            activeSeconds = d.double(forKey: Self.keyActiveSeconds)
            decodeSumMs = d.double(forKey: Self.keyDecodeSum)
            decodeCount = d.integer(forKey: Self.keyDecodeCount)
        } else {
            dateKey = today
            wordsTyped = 0
            corrections = 0
            activeSeconds = 0
            decodeSumMs = 0
            decodeCount = 0
            save()
        }
    }

    private static func todayKey() -> String { dayFormatter.string(from: Date()) }

    private func rolloverIfNeeded() {
        let today = Self.todayKey()
        guard today != dateKey else { return }
        dateKey = today
        wordsTyped = 0
        corrections = 0
        activeSeconds = 0
        decodeSumMs = 0
        decodeCount = 0
        lastKeyAt = nil
        save()
    }

    func noteKey(at uptime: TimeInterval) {
        rolloverIfNeeded()
        if let prev = lastKeyAt {
            let dt = uptime - prev
            if dt > 0 && dt <= 5.0 { activeSeconds += dt }
        }
        lastKeyAt = uptime
    }

    func noteRunEnded(screen: [Character]) {
        rolloverIfNeeded()
        let count = screen.split(whereSeparator: { $0.isWhitespace }).filter { w in
            w.contains(where: { $0.isLetter })
        }.count
        guard count > 0 else { return }
        wordsTyped += count
        save()
    }

    func noteCorrection() {
        rolloverIfNeeded()
        corrections += 1
        save()
    }

    func noteDecode(ms: Double) {
        guard ms > 0 && ms < 10_000 else { return }
        rolloverIfNeeded()
        decodeSumMs += ms
        decodeCount += 1
        if decodeCount % 10 == 0 { save() }
    }

    func reset() {
        dateKey = Self.todayKey()
        wordsTyped = 0
        corrections = 0
        activeSeconds = 0
        decodeSumMs = 0
        decodeCount = 0
        lastKeyAt = nil
        save()
    }

    var averageDecodeMs: Double? {
        rolloverIfNeeded()
        return decodeCount > 0 ? decodeSumMs / Double(decodeCount) : nil
    }

    var wpm: Int? {
        rolloverIfNeeded()
        guard wordsTyped >= 5, activeSeconds >= 5 else { return nil }
        return max(1, Int((Double(wordsTyped) / (activeSeconds / 60.0)).rounded()))
    }

    var correctionPercent: Int? {
        rolloverIfNeeded()
        guard wordsTyped > 0 else { return nil }
        return min(100, Int((Double(corrections) * 100.0 / Double(wordsTyped)).rounded()))
    }

    func summaryLine() -> String {
        rolloverIfNeeded()
        guard wordsTyped > 0 else { return "Today: 0 words typed" }
        var parts = ["Today: \(wordsTyped) \(wordsTyped == 1 ? "word" : "words")"]
        if let w = wpm { parts.append("\(w) WPM") }
        if let pct = correctionPercent { parts.append("\(pct)% fixed") }
        if let ms = averageDecodeMs { parts.append(String(format: "%.1f ms avg", ms)) }
        return parts.joined(separator: "  •  ")
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(dateKey, forKey: Self.keyDate)
        d.set(wordsTyped, forKey: Self.keyWords)
        d.set(corrections, forKey: Self.keyCorrections)
        d.set(activeSeconds, forKey: Self.keyActiveSeconds)
        d.set(decodeSumMs, forKey: Self.keyDecodeSum)
        d.set(decodeCount, forKey: Self.keyDecodeCount)
    }
}
