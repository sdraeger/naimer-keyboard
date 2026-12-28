// Native macOS menu bar item and clickable menu: status, per-app pause, modes, models, dictionary, drills, stats, and preferences.
import Cocoa

final class StatusMenu: NSObject, NSMenuDelegate {
    enum VisualState {
        case off
        case loading
        case active
        case paused
        case needsPermission
    }

    enum TypingMode: String {
        case tenKeys
        case allKeys
        case leftHand
        case rightHand

        static var current: TypingMode {
            if Keys.map.hand == .all { return .allKeys }
            if Keys.map.hand == .left { return .leftHand }
            if Keys.map.hand == .right { return .rightHand }
            return .tenKeys
        }

        var shortLabel: String {
            switch self {
            case .tenKeys: return "10 Keys"
            case .allKeys: return "26 Keys"
            case .leftHand: return "Left Hand"
            case .rightHand: return "Right Hand"
            }
        }
    }

    enum ModelTask: String {
        case quantizeLlama4Bit
        case downloadSmolLM4Bit
        case downloadQwen06B4Bit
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
        var frontAppId: String?
        var frontAppName: String?
        var frontAppProfile: Engine.AppProfile
        var frontAppPaused: Bool { frontAppProfile == .paused }
        var statsSummary: String
        var modelTaskStatus: String?
    }

    struct Actions {
        var snapshot: () -> Snapshot
        var toggleKeyboard: () -> Void
        var setFrontAppProfile: (Engine.AppProfile) -> Void
        var resetAppProfile: (String) -> Void
        var clearAppProfiles: () -> Void
        var requestAccessibility: () -> Void
        var toggleKeymap: () -> Void
        var openPracticeDrills: () -> Void
        var openCustomDictionary: () -> Void
        var pinClipboardWord: (String) -> Void
        var selectTypingMode: (TypingMode) -> Void
        var selectModel: (String?) -> Void
        var runModelTask: (ModelTask) -> Void
        var selectLayout: (String) -> Void
        var selectToggleKey: (ToggleKey) -> Void
        var setToggleBanner: (Bool) -> Void
        var setCandidateBar: (Bool) -> Void
        var setCodePassthrough: (Bool) -> Void
        var setAutoHand: (Bool) -> Void
        var setContacts: (Bool) -> Void
        var requestContactsAccess: () -> Void
        var setLearning: (Bool) -> Void
        var clearLearnedData: () -> Void
        var resetTodayStats: () -> Void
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
    private var lastShortcut: String?
    private var isMenuOpen = false
    private var headerItem: NSMenuItem?
    private var statsItem: NSMenuItem?
    private var toggleItem: NSMenuItem?
    private var unloadItem: NSMenuItem?
    private var restartItem: NSMenuItem?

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
        } else if snap.isOn && snap.frontAppPaused {
            state = .paused
        } else if snap.isOn {
            state = .active
        } else {
            state = .off
        }
        let shortcut = ToggleKey.current.shortLabel
        if state != lastVisual || shortcut != lastShortcut {
            lastVisual = state
            lastShortcut = shortcut
            if let button = statusItem.button {
                button.image = Self.icon(for: state)
                button.imagePosition = .imageOnly
                switch state {
                case .active:
                    button.toolTip = "Naimer Keyboard is On — Click for options or double-tap \(shortcut)"
                case .paused:
                    let app = snap.frontAppName ?? "current app"
                    button.toolTip = "Naimer Keyboard is Paused in \(app)"
                case .loading:
                    button.toolTip = "Naimer Keyboard — Loading language model…"
                case .off:
                    button.toolTip = "Naimer Keyboard is Off — Click for options or double-tap \(shortcut)"
                case .needsPermission:
                    button.toolTip = "Naimer Keyboard needs Accessibility permission"
                }
            }
        }
        if isMenuOpen {
            headerItem?.title = Self.statusLine(for: snap)
            statsItem?.title = snap.statsSummary
            toggleItem?.title = snap.isOn ? "Turn Keyboard Off" : "Turn Keyboard On"
            unloadItem?.isEnabled = snap.decoderRunning
            restartItem?.isEnabled = snap.decoderRunning || snap.isOn
            menu.update()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        let snap = actions.snapshot()
        updateIcon(for: snap)
        rebuild(menu, snap: snap)
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        headerItem = nil
        statsItem = nil
        toggleItem = nil
        unloadItem = nil
        restartItem = nil
    }

    private static func statusLine(for snap: Snapshot) -> String {
        if let task = snap.modelTaskStatus {
            return task
        } else if !snap.trusted {
            return "Accessibility Permission Required"
        } else if snap.isOn && snap.isLoading {
            return "Loading \(snap.activeModelName)…"
        } else if snap.isOn && snap.frontAppPaused {
            return "Paused in \(snap.frontAppName ?? "Current App")"
        } else if snap.isOn {
            var parts = ["Active", snap.activeModelName]
            if let ms = snap.lastDecodeMs { parts.append(String(format: "%.1f ms", ms)) }
            if let mb = snap.decoderMemoryMB { parts.append(Self.formatMB(mb)) }
            return parts.joined(separator: "  •  ")
        } else if snap.decoderRunning {
            let mem = snap.decoderMemoryMB.map { " (\(Self.formatMB($0)))" } ?? ""
            return "Off  •  Model Warm\(mem)"
        } else {
            return "Off  •  Model Unloaded"
        }
    }

    private func rebuild(_ menu: NSMenu, snap: Snapshot) {
        menu.removeAllItems()

        // 1. Live status & daily stats
        let header = NSMenuItem(title: Self.statusLine(for: snap), action: nil, keyEquivalent: "")
        header.isEnabled = false
        headerItem = header
        menu.addItem(header)

        let stats = NSMenuItem(title: snap.statsSummary, action: nil, keyEquivalent: "")
        stats.isEnabled = false
        statsItem = stats
        menu.addItem(stats)

        // 2. Primary toggle & per-app pause
        let toggleTitle = snap.isOn ? "Turn Keyboard Off" : "Turn Keyboard On"
        let toggle = makeItem(toggleTitle, action: #selector(onToggle))
        toggle.toolTip = "Or double-tap \(ToggleKey.current.shortLabel)"
        toggleItem = toggle
        menu.addItem(toggle)

        if let appName = snap.frontAppName, snap.frontAppId != nil {
            let profileLabel: String
            switch snap.frontAppProfile {
            case .standard: profileLabel = "Prose"
            case .code: profileLabel = "Code & CLI"
            case .paused: profileLabel = "Paused"
            }
            let appRoot = NSMenuItem(title: "In \(appName): \(profileLabel)", action: nil, keyEquivalent: "")
            appRoot.submenu = buildFrontAppProfileMenu(current: snap.frontAppProfile)
            menu.addItem(appRoot)
        }

        let customProfiles = Self.customAppProfileEntries()
        if !customProfiles.isEmpty {
            let profRoot = NSMenuItem(title: "App Overrides (\(customProfiles.count))", action: nil, keyEquivalent: "")
            profRoot.submenu = buildCustomProfilesMenu(customProfiles)
            menu.addItem(profRoot)
        }

        if !snap.trusted {
            let permItem = makeItem("Grant Accessibility Permission…", action: #selector(onRequestAccessibility))
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        // 3. Tools: Keymap, Practice Drills, Custom Dictionary
        let keymapItem = makeItem(snap.keymapOpen ? "Hide Keymap Cheat Sheet" : "Show Keymap Cheat Sheet",
                                  action: #selector(onToggleKeymap), key: "k")
        menu.addItem(keymapItem)

        menu.addItem(makeItem("Practice Drills…", action: #selector(onOpenDrills)))

        let dictCount = DictionaryPanel.wordCount()
        let dictTitle = dictCount > 0 ? "Custom Dictionary (\(dictCount))…" : "Custom Dictionary…"
        menu.addItem(makeItem(dictTitle, action: #selector(onOpenDictionary)))

        if let clip = Self.clipboardPinCandidate() {
            let pinItem = makeItem("Pin “\(clip)” from Clipboard", action: #selector(onPinClipboardWord(_:)))
            pinItem.representedObject = clip as NSString
            menu.addItem(pinItem)
        }

        menu.addItem(.separator())

        // 4. Typing Mode submenu (10-key, 26-key, one-handed)
        let modeRoot = NSMenuItem(title: "Mode: \(TypingMode.current.shortLabel)", action: nil, keyEquivalent: "")
        modeRoot.submenu = buildModeMenu()
        menu.addItem(modeRoot)

        // 5. Model submenu + local quantizer / downloader
        let modelRoot = NSMenuItem(title: "Model: \(snap.activeModelName)", action: nil, keyEquivalent: "")
        modelRoot.submenu = buildModelMenu(busy: snap.modelTaskStatus != nil)
        menu.addItem(modelRoot)

        // 6. Layout submenu
        let layoutRoot = NSMenuItem(title: "Layout: \(Keys.layoutDisplayName(Keys.layoutName))", action: nil, keyEquivalent: "")
        layoutRoot.submenu = buildLayoutMenu()
        menu.addItem(layoutRoot)

        // 7. Preferences submenu
        let prefsRoot = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
        prefsRoot.submenu = buildPreferencesMenu()
        menu.addItem(prefsRoot)

        // 8. Decoder & Logs submenu
        let diagRoot = NSMenuItem(title: "Decoder & Logs", action: nil, keyEquivalent: "")
        diagRoot.submenu = buildDecoderMenu(snap: snap)
        menu.addItem(diagRoot)

        menu.addItem(.separator())

        // 9. Start at Login + Check for Updates
        let loginItem = makeItem("Start at Login", action: #selector(onToggleStartAtLogin))
        loginItem.state = Self.isStartAtLoginEnabled() ? .on : .off
        menu.addItem(loginItem)

        let version = Self.currentVersion()
        let updateItem = makeItem("Check for Updates… (v\(version))", action: #selector(onCheckForUpdates))
        menu.addItem(updateItem)

        menu.addItem(.separator())

        // 10. Quit
        let quitItem = makeItem("Quit Naimer Keyboard", action: #selector(onQuit), key: "q")
        menu.addItem(quitItem)
    }

    private func buildFrontAppProfileMenu(current: Engine.AppProfile) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let items: [(Engine.AppProfile, String)] = [
            (.standard, "Standard (Prose)"),
            (.code, "Code & CLI Passthrough"),
            (.paused, "Paused (Raw Typing)"),
        ]
        for (profile, title) in items {
            let item = makeItem(title, action: #selector(onSelectFrontAppProfile(_:)))
            item.representedObject = profile.rawValue as NSString
            item.state = current == profile ? .on : .off
            sub.addItem(item)
        }
        return sub
    }

    private func buildCustomProfilesMenu(_ entries: [(id: String, name: String, profile: Engine.AppProfile)]) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        for entry in entries {
            let tag = entry.profile == .paused ? "Paused" : entry.profile == .code ? "Code & CLI" : "Prose"
            let item = makeItem("Reset \(entry.name) (\(tag))", action: #selector(onResetAppProfile(_:)))
            item.representedObject = entry.id as NSString
            sub.addItem(item)
        }
        sub.addItem(.separator())
        sub.addItem(makeItem("Clear All App Overrides", action: #selector(onClearAppProfiles)))
        return sub
    }

    private func buildModeMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let current = TypingMode.current
        let modes: [(TypingMode, String)] = [
            (.tenKeys, "10 Keys (Home Row)"),
            (.allKeys, "26 Keys (Typo Correction)"),
            (.leftHand, "Left Hand (15 Mirrored Keys)"),
            (.rightHand, "Right Hand (15 Mirrored Keys)"),
        ]
        for (mode, title) in modes {
            let item = makeItem(title, action: #selector(onSelectMode(_:)))
            item.representedObject = mode.rawValue as NSString
            item.state = current == mode ? .on : .off
            sub.addItem(item)
        }
        return sub
    }

    private func buildModelMenu(busy: Bool) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let selected = UserDefaults.standard.string(forKey: "model") ?? ""
        let defaultItem = makeItem("Default (Release Model)", action: #selector(onSelectModel(_:)))
        defaultItem.representedObject = "" as NSString
        defaultItem.state = selected.isEmpty ? .on : .off
        sub.addItem(defaultItem)

        let models = Self.installedModels()
        let installedNames = Set(models.map(\.name))
        if !models.isEmpty {
            sub.addItem(.separator())
            for m in models {
                let item = makeItem("\(m.name)  (\(Self.formatMB(m.sizeMB)))", action: #selector(onSelectModel(_:)))
                item.representedObject = m.name as NSString
                item.state = selected == m.name ? .on : .off
                sub.addItem(item)
            }
        }

        sub.addItem(.separator())
        let has8BitLlama = Self.findLocalLlama8Bit() != nil
        let qTitle = installedNames.contains("llama-3.2-1b-4bit")
            ? "Re-quantize 8-bit Llama to 4-bit…"
            : "Quantize 8-bit Llama to 4-bit (Fast, ~700 MB)…"
        let qItem = makeItem(qTitle, action: #selector(onModelTask(_:)))
        qItem.representedObject = ModelTask.quantizeLlama4Bit.rawValue as NSString
        qItem.isEnabled = !busy && has8BitLlama
        sub.addItem(qItem)

        let smolTitle = installedNames.contains("smollm2-360m-4bit")
            ? "Re-download SmolLM2-360M (4-bit)…"
            : "Download SmolLM2-360M (4-bit, ~210 MB)…"
        let smolItem = makeItem(smolTitle, action: #selector(onModelTask(_:)))
        smolItem.representedObject = ModelTask.downloadSmolLM4Bit.rawValue as NSString
        smolItem.isEnabled = !busy
        sub.addItem(smolItem)

        let qwenTitle = installedNames.contains("qwen3-0.6b-4bit")
            ? "Re-download Qwen3-0.6B-Base (4-bit)…"
            : "Download Qwen3-0.6B-Base (4-bit, ~370 MB)…"
        let qwenItem = makeItem(qwenTitle, action: #selector(onModelTask(_:)))
        qwenItem.representedObject = ModelTask.downloadQwen06B4Bit.rawValue as NSString
        qwenItem.isEnabled = !busy
        sub.addItem(qwenItem)

        return sub
    }

    private func buildLayoutMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let current = Keys.layoutName
        for id in Keys.supportedLayouts {
            let item = makeItem(Keys.layoutDisplayName(id), action: #selector(onSelectLayout(_:)))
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

        let toggleRoot = NSMenuItem(title: "Toggle Shortcut: \(ToggleKey.current.shortLabel)", action: nil, keyEquivalent: "")
        toggleRoot.submenu = buildToggleKeyMenu()
        sub.addItem(toggleRoot)

        sub.addItem(.separator())

        let toggleBanner = d.object(forKey: "toggleBanner") == nil || d.bool(forKey: "toggleBanner")
        let bannerItem = makeItem("Show On/Off Banner", action: #selector(onToggleBanner))
        bannerItem.state = toggleBanner ? .on : .off
        sub.addItem(bannerItem)

        let candidateBar = d.object(forKey: "candidateBar") == nil || d.bool(forKey: "candidateBar")
        let candItem = makeItem("Show Floating Candidate Bar", action: #selector(onToggleCandidateBar))
        candItem.state = candidateBar ? .on : .off
        sub.addItem(candItem)

        let codePass = d.object(forKey: "codePassthrough") == nil || d.bool(forKey: "codePassthrough")
        let codeItem = makeItem("Pass Through Code & CLI Tokens", action: #selector(onToggleCodePassthrough))
        codeItem.state = codePass ? .on : .off
        sub.addItem(codeItem)

        let autoHand = d.object(forKey: "autoHand") == nil || d.bool(forKey: "autoHand")
        let autoHandItem = makeItem("Auto-Detect One-Handed Typing", action: #selector(onToggleAutoHand))
        autoHandItem.state = autoHand ? .on : .off
        sub.addItem(autoHandItem)

        let contactsOn = d.object(forKey: "contacts") == nil || d.bool(forKey: "contacts")
        let contactsItem = makeItem("Use Apple Contacts for Names", action: #selector(onToggleContacts))
        contactsItem.state = contactsOn ? .on : .off
        sub.addItem(contactsItem)

        if contactsOn {
            let askContacts = makeItem("Request Contacts Access…", action: #selector(onRequestContacts))
            sub.addItem(askContacts)
        }

        sub.addItem(.separator())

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

        let resetStatsItem = makeItem("Reset Today's Typing Stats", action: #selector(onResetStats))
        resetStatsItem.isEnabled = SessionStats.shared.wordsTyped > 0
        sub.addItem(resetStatsItem)

        let lines = Self.learnedLineCount()
        let clearItem = makeItem("Clear Learned Data (\(lines) lines)…", action: #selector(onClearLearned))
        clearItem.isEnabled = lines > 0 || FileManager.default.fileExists(atPath: Self.supportDir + "/slips.json")
        sub.addItem(clearItem)

        return sub
    }

    private func buildToggleKeyMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let current = ToggleKey.current
        for key in ToggleKey.allCases {
            let item = makeItem(key.menuTitle, action: #selector(onSelectToggleKey(_:)))
            item.representedObject = key.rawValue as NSString
            item.state = current == key ? .on : .off
            sub.addItem(item)
        }
        return sub
    }

    private func buildDecoderMenu(snap: Snapshot) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let unload = makeItem("Unload Model (Free RAM)", action: #selector(onUnloadModel))
        unload.isEnabled = snap.decoderRunning
        unloadItem = unload
        sub.addItem(unload)

        let restart = makeItem("Restart Decoder", action: #selector(onRestartDecoder))
        restart.isEnabled = snap.decoderRunning || snap.isOn
        restartItem = restart
        sub.addItem(restart)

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
    @objc private func onSelectFrontAppProfile(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = Engine.AppProfile(rawValue: raw) else { return }
        actions.setFrontAppProfile(p)
    }
    @objc private func onResetAppProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        actions.resetAppProfile(id)
    }
    @objc private func onClearAppProfiles() { actions.clearAppProfiles() }
    @objc private func onRequestAccessibility() { actions.requestAccessibility() }
    @objc private func onToggleKeymap() { actions.toggleKeymap() }
    @objc private func onOpenDrills() { actions.openPracticeDrills() }
    @objc private func onOpenDictionary() { actions.openCustomDictionary() }
    @objc private func onPinClipboardWord(_ sender: NSMenuItem) {
        guard let word = sender.representedObject as? String else { return }
        actions.pinClipboardWord(word)
    }
    @objc private func onToggleBanner() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "toggleBanner") == nil || d.bool(forKey: "toggleBanner")
        actions.setToggleBanner(!cur)
    }
    @objc private func onSelectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = TypingMode(rawValue: raw) else { return }
        actions.selectTypingMode(mode)
    }
    @objc private func onSelectModel(_ sender: NSMenuItem) {
        let name = (sender.representedObject as? String) ?? ""
        actions.selectModel(name.isEmpty ? nil : name)
    }
    @objc private func onModelTask(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let task = ModelTask(rawValue: raw) else { return }
        actions.runModelTask(task)
    }
    @objc private func onSelectLayout(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        actions.selectLayout(id)
    }
    @objc private func onSelectToggleKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = ToggleKey(rawValue: raw) else { return }
        actions.selectToggleKey(key)
    }
    @objc private func onToggleCandidateBar() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "candidateBar") == nil || d.bool(forKey: "candidateBar")
        actions.setCandidateBar(!cur)
    }
    @objc private func onToggleCodePassthrough() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "codePassthrough") == nil || d.bool(forKey: "codePassthrough")
        actions.setCodePassthrough(!cur)
    }
    @objc private func onToggleAutoHand() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "autoHand") == nil || d.bool(forKey: "autoHand")
        actions.setAutoHand(!cur)
    }
    @objc private func onToggleContacts() {
        let d = UserDefaults.standard
        let cur = d.object(forKey: "contacts") == nil || d.bool(forKey: "contacts")
        actions.setContacts(!cur)
    }
    @objc private func onRequestContacts() { actions.requestContactsAccess() }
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
    @objc private func onResetStats() { actions.resetTodayStats() }
    @objc private func onClearLearned() { actions.clearLearnedData() }
    @objc private func onToggleStartAtLogin() { actions.setStartAtLogin(!Self.isStartAtLoginEnabled()) }
    @objc private func onUnloadModel() { actions.unloadModel() }
    @objc private func onRestartDecoder() { actions.restartDecoder() }
    @objc private func onCheckForUpdates() { actions.checkForUpdates() }
    @objc private func onOpenLogs() { actions.openLogs() }
    @objc private func onOpenSupport() { actions.openSupportFolder() }
    @objc private func onQuit() { actions.quit() }

    // MARK: - Helpers

    static func clipboardPinCandidate() -> String? {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard word.count >= 2, word.count <= 32,
              !word.contains(where: { $0.isWhitespace || $0.isNewline }),
              word.allSatisfy({ $0.isASCII }),
              word.contains(where: { $0.isLetter }) else { return nil }
        let existing = DictionaryPanel.loadWords()
        if existing.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) { return nil }
        return word
    }

    static func customAppProfileEntries() -> [(id: String, name: String, profile: Engine.AppProfile)] {
        let d = UserDefaults.standard
        var map: [String: Engine.AppProfile] = [:]
        for id in (d.stringArray(forKey: "pausedApps") ?? []) { map[id] = .paused }
        for (id, raw) in (d.dictionary(forKey: "appProfiles") as? [String: String] ?? [:]) {
            if let p = Engine.AppProfile(rawValue: raw) { map[id] = p }
        }
        let names = d.dictionary(forKey: "pausedAppNames") as? [String: String] ?? [:]
        return map.keys.sorted().compactMap { id in
            guard let p = map[id] else { return nil }
            return (id, names[id] ?? id, p)
        }
    }

    static func findLocalLlama8Bit() -> String? {
        let fm = FileManager.default
        let candidates = [
            supportDir + "/models/llama-3.2-1b-8bit",
            URL(fileURLWithPath: supportDir + "/rt/current/models/sent").resolvingSymlinksInPath().path,
        ]
        for path in candidates {
            if fm.fileExists(atPath: path + "/config.json") {
                return path
            }
        }
        return nil
    }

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

    // Crisp Retina template icon: solid rounded keycap when active, dashed/dimmed when paused, outlined when off.
    static func icon(for state: VisualState) -> NSImage {
        let size = NSSize(width: state == .loading ? 24 : 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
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
            case .paused:
                NSColor.black.withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1.25
                path.setLineDash([2.5, 2.0], count: 2, phase: 0)
                path.stroke()
                letter.draw(at: pt, withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                    .foregroundColor: NSColor.black.withAlphaComponent(0.6),
                ])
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
