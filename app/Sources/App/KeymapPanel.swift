// Lightweight floating cheat-sheet HUD showing the ten home-row columns and shortcuts.
import Cocoa

final class KeymapPanel {
    private var panel: NSPanel?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    func show() {
        hide()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }

        let norman = Keys.layoutName == "norman"
        let columns: [(home: String, chars: String)] = norman
            ? [("A", "q a z"), ("S", "w s x"), ("E", "d e c"), ("T", "f t v"), ("G", "k g b"),
               ("Y", "j y p"), ("N", "u n m"), ("I", "r i ,"), ("O", "l o ."), ("H", "; h / '")]
            : [("A", "q a z"), ("S", "w s x"), ("D", "e d c"), ("F", "r f v"), ("G", "t g b"),
               ("H", "y h n"), ("J", "u j m"), ("K", "i k ,"), ("L", "o l ."), (";", "p ; / '")]

        let width: CGFloat = 680
        let height: CGFloat = 212
        let frame = NSRect(
            x: screen.visibleFrame.midX - width / 2,
            y: screen.visibleFrame.minY + 80,
            width: width,
            height: height
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.titled, .closable, .nonactivatingPanel, .hudWindow, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        p.title = "Naimer Keyboard — \(norman ? "Norman" : "QWERTY") Home Row"
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true

        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height - 24))
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active

        let padX: CGFloat = 18
        let gap: CGFloat = 8
        let cardW = (width - padX * 2 - gap * 9) / 10
        let cardH: CGFloat = 94
        let cardY: CGFloat = 78

        for (i, col) in columns.enumerated() {
            let x = padX + CGFloat(i) * (cardW + gap)
            let card = NSView(frame: NSRect(x: x, y: cardY, width: cardW, height: cardH))
            card.wantsLayer = true
            card.layer?.cornerRadius = 8
            card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            card.layer?.borderWidth = 1
            card.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

            let keyLabel = NSTextField(labelWithString: col.home)
            keyLabel.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
            keyLabel.alignment = .center
            keyLabel.frame = NSRect(x: 0, y: cardH - 34, width: cardW, height: 26)
            card.addSubview(keyLabel)

            let charsLabel = NSTextField(labelWithString: col.chars.replacingOccurrences(of: " ", with: "\n"))
            charsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            charsLabel.textColor = .secondaryLabelColor
            charsLabel.alignment = .center
            charsLabel.maximumNumberOfLines = 4
            charsLabel.frame = NSRect(x: 2, y: 4, width: cardW - 4, height: 56)
            card.addSubview(charsLabel)

            root.addSubview(card)
        }

        let tips = [
            "Right ⌥ ×2: Toggle On/Off",
            "Left+Right ⇧: Next Word",
            "Right+Left ⇧: Next Line",
            "Hold Key: Exact Letter",
        ].joined(separator: "   •   ")
        let footer = NSTextField(labelWithString: tips)
        footer.font = .systemFont(ofSize: 12, weight: .medium)
        footer.textColor = .secondaryLabelColor
        footer.alignment = .center
        footer.frame = NSRect(x: 16, y: 20, width: width - 32, height: 40)
        root.addSubview(footer)

        p.contentView = root
        p.orderFrontRegardless()
        panel = p
    }
}
