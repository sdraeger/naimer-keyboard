// Lightweight floating cheat-sheet HUD adapting to layout (QWERTY/Norman/Colemak/Dvorak/QWERTZ) and typing mode (10-key, 26-key, one-handed).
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

    func refreshIfVisible() {
        if isVisible { show() }
    }

    func show() {
        hide()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }

        let layout = Keys.layoutName
        let layoutTitle = Keys.layoutDisplayName(layout)
        let rows = (KeyMap.grids[layout] ?? KeyMap.grids["qwerty"]!).map(Array.init)
        let hand = Keys.map.hand
        let extraCol9 = layout == "dvorak" ? "/" : "'"

        let width: CGFloat
        let height: CGFloat
        let title: String

        switch hand {
        case .left?, .right?:
            width = 430
            height = 280
            let side = hand == .left ? "Left Hand" : "Right Hand"
            title = "Naimer Keyboard — \(layoutTitle) (\(side), 15 Mirrored Keys)"
        case .all?:
            width = 680
            height = 264
            title = "Naimer Keyboard — \(layoutTitle) (26 Keys, Typo Correction)"
        case nil:
            width = 680
            height = 212
            title = "Naimer Keyboard — \(layoutTitle) Home Row (10 Keys)"
        }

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
        p.title = title
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true

        let contentH = height - 24
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: contentH))
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active

        switch hand {
        case .left?, .right?:
            let cols = hand == .left ? Array(0..<5) : Array(5..<10)
            let padX: CGFloat = 18
            let gap: CGFloat = 8
            let cardW = (width - padX * 2 - gap * 4) / 5
            let cardH: CGFloat = 56
            let topY: CGFloat = contentH - 18 - cardH
            for r in 0..<3 {
                let y = topY - CGFloat(r) * (cardH + gap)
                for (ci, j) in cols.enumerated() {
                    let x = padX + CGFloat(ci) * (cardW + gap)
                    let primary = String(rows[r][j]).uppercased()
                    let mirror = String(rows[r][9 - j]).uppercased()
                    let card = makeCard(frame: NSRect(x: x, y: y, width: cardW, height: cardH), highlight: r == 1)
                    let mainLbl = NSTextField(labelWithString: primary)
                    mainLbl.font = .monospacedSystemFont(ofSize: 18, weight: .bold)
                    mainLbl.alignment = .center
                    mainLbl.frame = NSRect(x: 0, y: cardH - 28, width: cardW, height: 22)
                    card.addSubview(mainLbl)

                    let subLbl = NSTextField(labelWithString: "↔ \(mirror)")
                    subLbl.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                    subLbl.textColor = .secondaryLabelColor
                    subLbl.alignment = .center
                    subLbl.frame = NSRect(x: 0, y: 6, width: cardW, height: 16)
                    card.addSubview(subLbl)
                    root.addSubview(card)
                }
            }
        case .all?:
            let padX: CGFloat = 18
            let gap: CGFloat = 6
            let cardW = (width - padX * 2 - gap * 9) / 10
            let cardH: CGFloat = 46
            let topY: CGFloat = contentH - 22 - cardH
            for r in 0..<3 {
                let y = topY - CGFloat(r) * (cardH + gap)
                for j in 0..<10 {
                    let x = padX + CGFloat(j) * (cardW + gap)
                    let ch = String(rows[r][j]).uppercased()
                    let card = makeCard(frame: NSRect(x: x, y: y, width: cardW, height: cardH), highlight: r == 1)
                    let mainLbl = NSTextField(labelWithString: ch)
                    mainLbl.font = .monospacedSystemFont(ofSize: 16, weight: .semibold)
                    mainLbl.alignment = .center
                    mainLbl.frame = NSRect(x: 0, y: (cardH - 20) / 2, width: cardW, height: 20)
                    card.addSubview(mainLbl)
                    root.addSubview(card)
                }
            }
        case nil:
            let padX: CGFloat = 18
            let gap: CGFloat = 8
            let cardW = (width - padX * 2 - gap * 9) / 10
            let cardH: CGFloat = 96
            let cardY: CGFloat = 76
            for j in 0..<10 {
                let x = padX + CGFloat(j) * (cardW + gap)
                let home = String(rows[1][j]).uppercased()
                var colChars = [String(rows[0][j]), String(rows[1][j]), String(rows[2][j])]
                if j == 9 { colChars.append(extraCol9) }
                let card = makeCard(frame: NSRect(x: x, y: cardY, width: cardW, height: cardH), highlight: false)

                let keyLabel = NSTextField(labelWithString: home)
                keyLabel.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
                keyLabel.alignment = .center
                keyLabel.frame = NSRect(x: 0, y: cardH - 34, width: cardW, height: 26)
                card.addSubview(keyLabel)

                let charsLabel = NSTextField(labelWithString: colChars.joined(separator: "\n"))
                charsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                charsLabel.textColor = .secondaryLabelColor
                charsLabel.alignment = .center
                charsLabel.maximumNumberOfLines = 4
                charsLabel.frame = NSRect(x: 2, y: 4, width: cardW - 4, height: 56)
                card.addSubview(charsLabel)

                root.addSubview(card)
            }
        }

        let toggleTip = "\(ToggleKey.current.shortLabel) ×2: On/Off"
        let tips: String
        if hand == .left || hand == .right {
            tips = "\(toggleTip)   •   ⇧+Space: Next Word   •   1–5: Pick Candidate"
        } else if hand == .all {
            tips = "\(toggleTip)   •   Every letter types itself with typo correction   •   Left+Right ⇧: Alternatives"
        } else {
            tips = "\(toggleTip)   •   Left+Right ⇧: Next Word   •   1–5: Pick Candidate   •   Hold Key: Exact Letter"
        }
        let footer = NSTextField(labelWithString: tips)
        footer.font = .systemFont(ofSize: 11.5, weight: .medium)
        footer.textColor = .secondaryLabelColor
        footer.alignment = .center
        footer.frame = NSRect(x: 14, y: 18, width: width - 28, height: 34)
        root.addSubview(footer)

        p.contentView = root
        p.orderFrontRegardless()
        panel = p
    }

    private func makeCard(frame: NSRect, highlight: Bool) -> NSView {
        let card = NSView(frame: frame)
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(highlight ? 0.13 : 0.08).cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.labelColor.withAlphaComponent(highlight ? 0.24 : 0.14).cgColor
        return card
    }
}
