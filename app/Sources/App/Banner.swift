// A short banner in the middle of the screen: the keys in use after three taps, or that the keyboard turned itself off.
import Cocoa

enum Banner {
    private static var panel: NSPanel?

    static func show(_ title: String, _ subtitle: String, seconds: Double = 2.5) {
        panel?.orderOut(nil)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        let size = NSSize(width: 420, height: 150)
        let p = NSPanel(contentRect: NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                                            width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 24
        view.layer?.masksToBounds = true
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 44, weight: .bold)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.frame = NSRect(x: 0, y: 60, width: size.width, height: 56)
        let sub = NSTextField(labelWithString: subtitle)
        sub.font = .systemFont(ofSize: 18, weight: .medium)
        sub.textColor = .secondaryLabelColor
        sub.alignment = .center
        sub.frame = NSRect(x: 0, y: 26, width: size.width, height: 26)
        view.addSubview(label)
        view.addSubview(sub)
        p.contentView = view
        p.orderFrontRegardless()
        panel = p
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            guard panel === p else { return }
            NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.25; p.animator().alphaValue = 0 },
                                                 completionHandler: { p.orderOut(nil); if panel === p { panel = nil } })
        }
    }
}
