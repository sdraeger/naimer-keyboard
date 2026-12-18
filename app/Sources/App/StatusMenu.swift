// Native macOS menu bar item and clickable menu: status, toggles, models, login item, updates, and memory control.
import Cocoa

final class StatusMenu: NSObject, NSMenuDelegate {
    enum VisualState {
        case off
        case loading
        case active
        case needsPermission
    }

    struct Snapshot {
        var isOn: Bool
        var isLoading: Bool
        var trusted: Bool
        var decoderRunning: Bool
        var decoderMemoryMB: Double?
        var lastDecodeMs: Double?
        var activeModelName: String
        var keymapOpen: Bool
    }

    struct Actions {
        var snapshot: () -> Snapshot
        var toggleKeyboard: () -> Void
        var requestAccessibility: () -> Void
        var toggleKeymap: () -> Void
        var selectModel: (String?) -> Void
        var selectLayout: (String) -> Void
        var setLearning: (Bool) -> Void
        var clearLearnedData: () -> Void
        var setReadAbove: (Bool) -> Void
        var setSlips: (Bool) -> Void
        var setAutoUnload: (Bool) -> Void
        var setAutoUpdates: (Bool) -> Void
        var setStartAtLogin: (Bool) -> Void
        var unloadModel: () -> Void
        var restartDecoder: () -> Void
        var checkForUpdates: () -> Void
        var openLogs: () -> Void
        var openSupportFolder: () -> Void
        var quit: () -> Void
    }

    static let supportDir = ("~/Library/Application Support/Naimer Keyboard" as NSString).expandingTildeInPath
    static let logsDir = ("~/Library/Logs/Naimer Keyboard" as NSString).expandingTildeInPath
    static let launchAgentPath = ("~/Library/LaunchAgents/com.jacknaimer.naimer-keyboard.plist" as NSString).expandingTildeInPath
    static let updateAgentPath = ("~/Library/LaunchAgents/com.jacknaimer.naimer-keyboard.update.plist" as NSString).expandingTildeInPath

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let actions: Actions
    private var lastVisual: VisualState?

    init(actions: Actions) {
        self.actions = actions
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon(for: actions.snapshot())
    }

    func updateIcon(for snap: Snapshot) {
        let state: VisualState
        if !snap.trusted && snap.isOn {
            state = .needsPermission
        } else if snap.isOn && snap.isLoading {
            state = .loading
        } else if snap.isOn {
            state = .active
        } else {
            state = .off
        }
        guard state != lastVisual else { return }
        lastVisual = state
        guard let button = statusItem.button else { return }
        button.image = Self.icon(for: state)
        button.imagePosition = .imageOnly
        switch state {
        case .active:
            button.toolTip = "Naimer Keyboard is On — Click for options or double-tap Right ⌥"
        case .loading:
            button.toolTip = "Naimer Keyboard — Loading language model…"
        case .off:
            button.toolTip = "Naimer Keyboard is Off — Click for options or double-tap Right ⌥"
        case .needsPermission:
            button.toolTip = "Naimer Keyboard needs Accessibility permission"
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        let snap = actions.snapshot()
        updateIcon(for: snap)
        rebuild(menu, snap: snap)
    }

    private func rebuild(_ menu: NSMenu, snap: Snapshot) {
        menu.removeAllItems()

        // 1. Live status summary line
        let statusText: String
        if !snap.trusted {
            statusText = "Accessibility Permission Required"
        } else if snap.isOn && snap.isLoading {
            statusText = "Loading \(snap.activeModelName)…"
        } else if snap.isOn {
            var parts = ["Active", snap.activeModelName]
            if let ms = snap.lastDecodeMs { parts.append(String(format: "%.1f ms", ms)) }
            if let mb = snap.decoderMemoryMB { parts.append(Self.formatMB(mb)) }
            statusText = parts.joined(separator: "  •  ")
        } else if snap.decoderRunning {
            let mem = snap.decoderMemoryMB.map { " (\(Self.formatMB($0)))" } ?? ""
            statusText = "Off  •  Model Warm\(mem)"
        } else {
            statusText = "Off  •  Model Unloaded"
        }
        let header = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        // 2. Primary toggle
        let toggleTitle = snap.isOn ? "Turn Keyboard Off" : "Turn Keyboard On"
        let toggleItem = makeItem(toggleTitle, action: #selector(onToggle))
        toggleItem.toolTip = "Or double-tap the right Option key"
        menu.addItem(toggleItem)

        if !snap.trusted {
            let permItem = makeItem("Grant Accessibility Permission…", action: #selector(onRequestAccessibility))
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        // 3. Keymap Cheat Sheet
        let keymapItem = makeItem(snap.keymapOpen ? "Hide Keymap Cheat Sheet" : "Show Keymap Cheat Sheet",
                                  action: #selector(onToggleKeymap), key: "k")
        menu.addItem(keymapItem)

        menu.addItem(.separator())

        // 4. Model submenu
        let modelRoot = NSMenuItem(title: "Model: \(snap.activeModelName)", action: nil, keyEquivalent: "")
        modelRoot.submenu = buildModelMenu()
        menu.addItem(modelRoot)

        // 5. Layout submenu
        let layoutName = Keys.layoutName == "norman" ? "Norman" : "QWERTY"
        let layoutRoot = NSMenuItem(title: "Layout: \(layoutName)", action: nil, keyEquivalent: "")
        layoutRoot.submenu = buildLayoutMenu()
        menu.addItem(layoutRoot)

        // 6. Preferences submenu
        let prefsRoot = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
        prefsRoot.submenu = buildPreferencesMenu()
        menu.addItem(prefsRoot)

        // 7. Memory & Diagnostics submenu
        let diagRoot = NSMenuItem(title: "Decoder & Logs", action: nil, keyEquivalent: "")
        diagRoot.submenu = buildDecoderMenu(snap: snap)
        menu.addItem(diagRoot)

        menu.addItem(.separator())

        // 8. Start at Login + Check for Updates
        let loginItem = makeItem("Start at Login", action: #selector(onToggleStartAtLogin))
        loginItem.state = Self.isStartAtLoginEnabled() ? .on : .off
        menu.addItem(loginItem)

        let version = Self.currentVersion()
        let updateItem = makeItem("Check for Updates… (v\(version))", action: #selector(onCheckForUpdates))
        menu.addItem(updateItem)

        menu.addItem(.separator())

        // 9. Quit
        let quitItem = makeItem("Quit Naimer Keyboard", action: #selector(onQuit), key: "q")
        menu.addItem(quitItem)
    }

    private func buildModelMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let selected = UserDefaults.standard.string(forKey: "model") ?? ""
        let defaultItem = makeItem("Default (Release Model)", action: #selector(onSelectModel(_:)))
        defaultItem.representedObject = "" as NSString
        defaultItem.state = selected.isEmpty ? .on : .off
        sub.addItem(defaultItem)

        let models = Self.installedModels()
        if !models.isEmpty {
            sub.addItem(.separator())
            for m in models {
                let item = makeItem("\(m.name)  (\(Self.formatMB(m.sizeMB)))", action: #selector(onSelectModel(_:)))
                item.representedObject = m.name as NSString
                item.state = selected == m.name ? .on : .off
                sub.addItem(item)
            }
        }
        return sub
    }

    private func buildLayoutMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let current = Keys.layoutName
        for (id, title) in [("qwerty", "QWERTY"), ("norman", "Norman")] {
            let item = makeItem(title, action: #selector(onSelectLayout(_:)))
            item.representedObject = id as NSString
            item.state = current == id ? .on : .off
            sub.addItem(item)
        }
        return sub
    }

    private func buildPreferencesMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let d = UserDefaults.standard

        let learningOn = !FileManager.default.fileExists(atPath: Self.supportDir + "/learning-off")
        let learnItem = makeItem("Learn from Typing", action: #selector(onToggleLearning))
        learnItem.state = learningOn ? .on : .off
        sub.addItem(learnItem)

        let readAbove = d.object(forKey: "readAbove") == nil || d.bool(forKey: "readAbove")
        let aboveItem = makeItem("Read Screen Context Above Cursor", action: #selector(onToggleReadAbove))
        aboveItem.state = readAbove ? .on : .off
        sub.addItem(aboveItem)

        let slipsOn = d.object(forKey: "slips") == nil || d.bool(forKey: "slips")
        let slipsItem = makeItem("Correct Typing Slips", action: #selector(onToggleSlips))
        slipsItem.state = slipsOn ? .on : .off
        sub.addItem(slipsItem)

        let autoUnload = d.object(forKey: "autoUnloadIdle") == nil || d.bool(forKey: "autoUnloadIdle")
        let unloadIdleItem = makeItem("Auto-Unload Model After 5 min Off", action: #selector(onToggleAutoUnload))
        unloadIdleItem.state = autoUnload ? .on : .off
        sub.addItem(unloadIdleItem)

        sub.addItem(.separator())

        let updatesOn = !FileManager.default.fileExists(atPath: Self.supportDir + "/updates-off")
        let updatesItem = makeItem("Automatic Daily Updates", action: #selector(onToggleAutoUpdates))
        updatesItem.state = updatesOn ? .on : .off
        sub.addItem(updatesItem)

        sub.addItem(.separator())

        let lines = Self.learnedLineCount()
        let clearItem = makeItem("Clear Learned Data (\(lines) lines)…", action: #selector(onClearLearned))
        clearItem.isEnabled = lines > 0 || FileManager.default.fileExists(atPath: Self.supportDir + "/slips.json")
        sub.addItem(clearItem)

        return sub
    }

    private func buildDecoderMenu(snap: Snapshot) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let unloadItem = makeItem("Unload Model (Free RAM)", action: #selector(onUnloadModel))
        unloadItem.isEnabled = snap.decoderRunning
        sub.addItem(unloadItem)

        let restartItem = makeItem("Restart Decoder", action: #selector(onRestartDecoder))
        restartItem.isEnabled = snap.decoderRunning || snap.isOn
        sub.addItem(restartItem)

        sub.addItem(.separator())

        sub.addItem(makeItem("Open App Log…", action: #selector(onOpenLogs)))
        sub.addItem(makeItem("Reveal Support Folder in Finder", action: #selector(onOpenSupport)))
        return sub
    }

    private func makeItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = true
        return item
    }

    // MARK: - Actions

    @objc private func onToggle() { actions.toggleKeyboard() }
    @objc private func onRequestAccessibility() { actions.requestAccessibility() }
    @objc private func onToggleKeymap() { actions.toggleKeymap() }
    @objc private func onSelectModel(_ sender: NSMenuItem) {
        let name = (sender.representedObject as? String) ?? ""
        actions.selectModel(name.isEmpty ? nil : name)
    }
    @objc private func onSelectLayout(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        actions.selectLayout(id)
    }
    @objc private func onToggleLearning() {
        let on = FileManager.default.fileExists(atPath: Self.supportDir + "/learning-off")
        actions.setLearning(on)
    }
    @objc private func onToggleReadAbove() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "readAbove") == nil || d.bool(forKey: "readAbove")
        actions.setReadAbove(!cur)
    }
    @objc private func onToggleSlips() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "slips") == nil || d.bool(forKey: "slips")
        actions.setSlips(!cur)
    }
    @objc private func onToggleAutoUnload() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "autoUnloadIdle") == nil || d.bool(forKey: "autoUnloadIdle")
        actions.setAutoUnload(!cur)
    }
    @objc private func onToggleAutoUpdates() {
        let on = FileManager.default.fileExists(atPath: Self.supportDir + "/updates-off")
        actions.setAutoUpdates(on)
    }
    @objc private func onClearLearned() { actions.clearLearnedData() }
    @objc private func onToggleStartAtLogin() { actions.setStartAtLogin(!Self.isStartAtLoginEnabled()) }
    @objc private func onUnloadModel() { actions.unloadModel() }
    @objc private func onRestartDecoder() { actions.restartDecoder() }
    @objc private func onCheckForUpdates() { actions.checkForUpdates() }
    @objc private func onOpenLogs() { actions.openLogs() }
    @objc private func onOpenSupport() { actions.openSupportFolder() }
    @objc private func onQuit() { actions.quit() }

    // MARK: - Helpers

    static func installedModels() -> [(name: String, sizeMB: Double)] {
        let fm = FileManager.default
        let root = supportDir + "/models"
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var out: [(String, Double)] = []
        for entry in entries.sorted() where !entry.hasPrefix(".") {
            let dir = root + "/" + entry
            guard fm.fileExists(atPath: dir + "/config.json") else { continue }
            var totalBytes: Int64 = 0
            if let files = try? fm.contentsOfDirectory(atPath: dir) {
                for f in files where f.hasSuffix(".safetensors") {
                    if let sz = (try? fm.attributesOfItem(atPath: dir + "/" + f))?[.size] as? NSNumber {
                        totalBytes += sz.int64Value
                    }
                }
            }
            if totalBytes > 0 { out.append((entry, Double(totalBytes) / 1_048_576)) }
        }
        return out
    }

    static func activeModelDisplayName() -> String {
        if let chosen = UserDefaults.standard.string(forKey: "model"), !chosen.isEmpty {
            return URL(fileURLWithPath: chosen).lastPathComponent
        }
        let sentLink = supportDir + "/rt/current/models/sent"
        let resolved = URL(fileURLWithPath: sentLink).resolvingSymlinksInPath().lastPathComponent
        if !resolved.isEmpty && resolved != "sent" { return resolved }
        return "Default Model"
    }

    static func currentVersion() -> String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty, v != "@VERSION@" {
            return v
        }
        if let tag = try? String(contentsOfFile: supportDir + "/installed-release", encoding: .utf8) {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed }
        }
        return "dev"
    }

    static func isStartAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentPath)
    }

    static func learnedLineCount() -> Int {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: supportDir + "/typed.jsonl")) else { return 0 }
        return data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
    }

    static func formatMB(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    // Crisp Retina template icon: solid rounded keycap with cut-out "N" when active, outlined keycap when off.
    static func icon(for state: VisualState) -> NSImage {
        let size = NSSize(width: state == .loading ? 24 : 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            let box = NSRect(x: 1.5, y: 2.0, width: 15, height: 14)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let letter = "N" as NSString
            let ls = letter.size(withAttributes: attrs)
            let pt = NSPoint(x: box.midX - ls.width / 2, y: box.midY - ls.height / 2 - 0.3)

            switch state {
            case .active:
                NSColor.black.setFill()
                path.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                letter.draw(at: pt, withAttributes: attrs)
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            case .off:
                NSColor.black.withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1.25
                path.stroke()
                letter.draw(at: pt, withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                    .foregroundColor: NSColor.black.withAlphaComponent(0.75),
                ])
            case .loading:
                NSColor.black.setStroke()
                path.lineWidth = 1.25
                path.stroke()
                letter.draw(at: pt, withAttributes: attrs)
                let dots = "…" as NSString
                dots.draw(at: NSPoint(x: 17.5, y: 2.5), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: NSColor.black,
                ])
            case .needsPermission:
                NSColor.black.setStroke()
                path.lineWidth = 1.25
                path.stroke()
                let bang = "!" as NSString
                let bs = bang.size(withAttributes: attrs)
                bang.draw(at: NSPoint(x: box.midX - bs.width / 2, y: box.midY - bs.height / 2 - 0.3), withAttributes: attrs)
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}
