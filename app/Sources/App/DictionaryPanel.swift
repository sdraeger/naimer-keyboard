// Lightweight window for editing pinned custom words, names, and exact casing.
import Cocoa

final class DictionaryPanel: NSObject, NSWindowDelegate {
    static let filePath = StatusMenu.supportDir + "/custom-words.txt"

    private var window: NSWindow?
    private var textView: NSTextView?
    private var onSaved: (() -> Void)?

    static func loadWords() -> [String] {
        guard let content = try? String(contentsOfFile: filePath, encoding: .utf8) else { return [] }
        return content.split(separator: "\n").compactMap { raw in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!t.isEmpty && !t.hasPrefix("#")) ? t : nil
        }
    }

    static func wordCount() -> Int {
        loadWords().count
    }

    static func appendWord(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let existing = loadWords()
        if existing.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return false
        }
        try? FileManager.default.createDirectory(atPath: StatusMenu.supportDir, withIntermediateDirectories: true)
        var current = (try? String(contentsOfFile: filePath, encoding: .utf8)) ?? "# Custom words, names, or technical terms (one per line)\n"
        if !current.isEmpty && !current.hasSuffix("\n") { current.append("\n") }
        current.append(trimmed + "\n")
        try? current.write(toFile: filePath, atomically: true, encoding: .utf8)
        return true
    }

    func show(onSaved: @escaping () -> Void) {
        self.onSaved = onSaved
        if let w = window {
            loadFile()
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }

        let width: CGFloat = 420
        let height: CGFloat = 340
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        w.title = "Custom Dictionary"
        w.minSize = NSSize(width: 340, height: 260)
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let help = NSTextField(wrappingLabelWithString:
            "Add one word, name, or phrase per line. Exact capitalization is preserved. Lines starting with # are ignored.")
        help.font = .systemFont(ofSize: 12)
        help.textColor = .secondaryLabelColor
        help.frame = NSRect(x: 16, y: height - 48, width: width - 32, height: 34)
        help.autoresizingMask = [.width, .minYMargin]
        content.addSubview(help)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 54, width: width - 32, height: height - 110))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.autoresizingMask = [.width, .height]

        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width - 32, height: height - 110))
        tv.isEditable = true
        tv.isSelectable = true
        tv.allowsUndo = true
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        content.addSubview(scroll)
        textView = tv

        let saveBtn = NSButton(title: "Save & Reload Decoder", target: self, action: #selector(onSave))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"
        saveBtn.sizeToFit()
        saveBtn.frame = NSRect(x: width - 16 - saveBtn.frame.width, y: 14, width: saveBtn.frame.width, height: 28)
        saveBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(saveBtn)

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(onCancel))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.sizeToFit()
        cancelBtn.frame = NSRect(x: saveBtn.frame.minX - 8 - cancelBtn.frame.width, y: 14, width: cancelBtn.frame.width, height: 28)
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(cancelBtn)

        w.contentView = content
        window = w
        loadFile()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
    }

    private func loadFile() {
        if let existing = try? String(contentsOfFile: Self.filePath, encoding: .utf8) {
            textView?.string = existing
        } else {
            textView?.string = "# Custom words, names, or technical terms (one per line)\n"
        }
    }

    @objc private func onSave() {
        let text = textView?.string ?? ""
        try? FileManager.default.createDirectory(atPath: StatusMenu.supportDir, withIntermediateDirectories: true)
        let normalized = text.hasSuffix("\n") || text.isEmpty ? text : text + "\n"
        try? normalized.write(toFile: Self.filePath, atomically: true, encoding: .utf8)
        window?.orderOut(nil)
        onSaved?()
    }

    @objc private func onCancel() {
        window?.orderOut(nil)
    }
}
