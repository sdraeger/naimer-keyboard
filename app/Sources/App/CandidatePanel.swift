// Non-activating floating HUD bar near the text caret showing decoded word or line alternatives.
import ApplicationServices
import Cocoa

final class CandidatePanel: NSObject {
    private var panel: NSPanel?
    private var onPick: ((Int) -> Void)?

    var isEnabled: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "candidateBar") == nil || d.bool(forKey: "candidateBar")
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        onPick = nil
    }

    func update(items: [String], selected: Int, frontPid: pid_t, onPick: @escaping (Int) -> Void) {
        guard isEnabled, items.count > 1 else {
            hide()
            return
        }
        self.onPick = onPick
        let shown = Array(items.prefix(5))
        let padX: CGFloat = 10
        let padY: CGFloat = 7
        let gap: CGFloat = 6
        let chipH: CGFloat = 26

        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let wordFont = NSFont.systemFont(ofSize: 13, weight: .medium)

        var chips: [(title: NSAttributedString, width: CGFloat)] = []
        var totalW: CGFloat = padX * 2
        for (i, word) in shown.enumerated() {
            let truncated = word.count > 28 ? String(word.prefix(27)) + "…" : word
            let isSelected = i == selected
            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: "\(i + 1) ", attributes: [
                .font: numFont,
                .foregroundColor: isSelected ? NSColor.white.withAlphaComponent(0.85) : NSColor.secondaryLabelColor,
            ]))
            attr.append(NSAttributedString(string: truncated, attributes: [
                .font: wordFont,
                .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor,
            ]))
            let size = attr.size()
            let w = ceil(size.width) + 16
            chips.append((attr, w))
            totalW += w + (i > 0 ? gap : 0)
        }
        let totalH = chipH + padY * 2
        let origin = Self.anchorOrigin(size: NSSize(width: totalW, height: totalH), frontPid: frontPid)
        let frame = NSRect(origin: origin, size: NSSize(width: totalW, height: totalH))

        let p: NSPanel
        if let existing = panel {
            p = existing
            p.setFrame(frame, display: true)
        } else {
            p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.ignoresMouseEvents = false
            panel = p
        }

        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor

        var x = padX
        for (i, chip) in chips.enumerated() {
            let btn = NSButton(frame: NSRect(x: x, y: padY, width: chip.width, height: chipH))
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 6
            btn.layer?.backgroundColor = i == selected
                ? NSColor.controlAccentColor.cgColor
                : NSColor.labelColor.withAlphaComponent(0.07).cgColor
            btn.attributedTitle = chip.title
            btn.tag = i
            btn.target = self
            btn.action = #selector(chipClicked(_:))
            root.addSubview(btn)
            x += chip.width + gap
        }

        p.contentView = root
        p.orderFrontRegardless()
    }

    @objc private func chipClicked(_ sender: NSButton) {
        let idx = sender.tag
        let cb = onPick
        hide()
        cb?(idx)
    }

    private static func anchorOrigin(size: NSSize, frontPid: pid_t) -> NSPoint {
        let screens = NSScreen.screens
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        if let caretAX = caretRect(pid: frontPid), primaryMaxY > 0 {
            let caretCocoa = NSRect(
                x: caretAX.origin.x,
                y: primaryMaxY - caretAX.origin.y - caretAX.height,
                width: max(1, caretAX.width),
                height: max(1, caretAX.height)
            )
            let screen = screens.first { $0.frame.intersects(caretCocoa) } ?? NSScreen.main
            let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            var x = caretCocoa.minX - 8
            var y = caretCocoa.minY - size.height - 8
            if y < vis.minY + 8 {
                y = caretCocoa.maxY + 8
            }
            x = min(max(x, vis.minX + 8), vis.maxX - size.width - 8)
            y = min(max(y, vis.minY + 8), vis.maxY - size.height - 8)
            return NSPoint(x: x, y: y)
        }
        let mouse = NSEvent.mouseLocation
        let screen = screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSPoint(x: vis.midX - size.width / 2, y: vis.minY + 96)
    }

    private static func caretRect(pid: pid_t) -> CGRect? {
        guard pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.04)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let el = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.04)
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeVal = rangeRef else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            el, kAXBoundsForRangeParameterizedAttribute as CFString, rangeVal, &boundsRef
        ) == .success, let boundsVal = boundsRef, CFGetTypeID(boundsVal) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsVal as! AXValue, .cgRect, &rect),
              rect.width.isFinite, rect.height.isFinite, rect.origin.x.isFinite, rect.origin.y.isFinite,
              (rect.origin.x != 0 || rect.origin.y != 0 || rect.height > 0) else { return nil }
        return rect
    }
}
