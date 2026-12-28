// The running app: menu bar controller, on/off state, per-app auto-pause, HUDs, model manager, login item, updates, and key engine.
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var port: CFMessagePort?
    private var statusMenu: StatusMenu?
    private let keymapPanel = KeymapPanel()
    private let candidatePanel = CandidatePanel()
    private let dictionaryPanel = DictionaryPanel()
    private var engine: Engine?
    private var waitingForTrust: Timer?
    private var idleUnloadTimer: Timer?
    private var unlockObserver: NSObjectProtocol?
    private var frontAppObserver: NSObjectProtocol?
    private var lastExternalApp: (id: String, name: String)?
    private(set) var isOn = false
    private var isLoading = false
    private var toggle: DoubleTap?
    private var checkingUpdates = false
    private var modelTaskStatus: String?
    private var termSource: DispatchSourceSignal?
    private var trustWatch: Timer?
    static let trustEvery: TimeInterval = 2
    static let defaultIdleUnloadSeconds: TimeInterval = 300
    var onTrustLost: (() -> Void)?
    private lazy var contacts: ContactNames = {
        let d = UserDefaults.standard
        let c = ContactNames(book: ContactBook(), isOn: { d.object(forKey: "contacts") == nil || d.bool(forKey: "contacts") },
                             wasAnswered: { d.bool(forKey: "contactsAnswered") },
                             noteAnswered: { d.set($0, forKey: "contactsAnswered"); d.removeObject(forKey: "contactsAsked") },
                             give: { [weak self] in self?.engine?.giveNames($0) })
        c.onEvent = { Log.event($0, $1) }
        return c
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "layout": "qwerty", "decoder": "sent", "holdPinMs": 200,
            "maxRewriteChars": 400, "rewriteWords": 50, "slips": true,
            "chatNames": true, "wordDeleteByField": true, "autoUnloadIdle": true,
            "autoUnloadSeconds": Self.defaultIdleUnloadSeconds,
            "candidateBar": true, "codePassthrough": true, "toggleBanner": true,
        ])
        trackFrontmostApp()
        port = Control.serve { [weak self] cmd in self?.command(cmd) ?? "off" }
        Log.event("app-started", [("trusted", Permission.trusted ? 1 : 0)])
        statusMenu = StatusMenu(actions: makeMenuActions())

        let t = DoubleTap({ [weak self] in
            guard let self else { return }
            self.choose(!self.isOn)
        }, thrice: { [weak self] in self?.changeKeys() })
        t.start()
        toggle = t
        onTrustLost = { [weak self] in self?.toggle?.start() }
        if Self.chosenOn { startOn() }
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signal(SIGTERM, SIG_IGN)
        term.setEventHandler { [weak self] in self?.quit() }
        term.resume()
        termSource = term
    }

    private func trackFrontmostApp() {
        let ownId = Bundle.main.bundleIdentifier
        func record(_ app: NSRunningApplication?) {
            guard let app, let id = app.bundleIdentifier, id != ownId else { return }
            let name = app.localizedName ?? id
            lastExternalApp = (id, name)
            refreshMenuIcon()
        }
        record(NSWorkspace.shared.frontmostApplication)
        frontAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let self, let app, let id = app.bundleIdentifier, id != ownId else { return }
            self.lastExternalApp = (id, app.localizedName ?? id)
            self.candidatePanel.hide()
            self.refreshMenuIcon()
        }
    }

    private func makeMenuActions() -> StatusMenu.Actions {
        StatusMenu.Actions(
            snapshot: { [weak self] in self?.snapshot() ?? StatusMenu.Snapshot(
                isOn: false, isLoading: false, trusted: false, decoderRunning: false,
                decoderMemoryMB: nil, lastDecodeMs: nil, activeModelName: "Default Model",
                keymapOpen: false, frontAppId: nil, frontAppName: nil, frontAppProfile: .standard,
                statsSummary: SessionStats.shared.summaryLine(), modelTaskStatus: nil) },
            toggleKeyboard: { [weak self] in
                guard let self else { return }
                self.choose(!self.isOn)
            },
            setFrontAppProfile: { [weak self] profile in self?.setFrontAppProfile(profile) },
            resetAppProfile: { [weak self] id in self?.resetAppProfile(id) },
            clearAppProfiles: { [weak self] in self?.clearAppProfiles() },
            requestAccessibility: { [weak self] in self?.openAccessibilitySettings() },
            toggleKeymap: { [weak self] in self?.keymapPanel.toggle() },
            openPracticeDrills: { Self.openPracticeDrills() },
            openCustomDictionary: { [weak self] in self?.openCustomDictionary() },
            pinClipboardWord: { [weak self] word in self?.pinClipboardWord(word) },
            selectTypingMode: { [weak self] mode in self?.selectTypingMode(mode) },
            selectModel: { [weak self] model in self?.selectModel(model) },
            runModelTask: { [weak self] task in self?.runModelTask(task) },
            selectLayout: { [weak self] layout in self?.selectLayout(layout) },
            selectToggleKey: { [weak self] key in self?.selectToggleKey(key) },
            setToggleBanner: { [weak self] on in self?.setToggleBanner(on) },
            setCandidateBar: { [weak self] on in self?.setCandidateBar(on) },
            setCodePassthrough: { [weak self] on in self?.setCodePassthrough(on) },
            setAutoHand: { [weak self] on in self?.setEngineBool(key: "autoHand", value: on) },
            setContacts: { [weak self] on in self?.setContacts(on) },
            requestContactsAccess: { [weak self] in self?.requestContactsAccess() },
            setLearning: { [weak self] on in self?.setLearning(on) },
            clearLearnedData: { [weak self] in self?.clearLearnedData() },
            resetTodayStats: { [weak self] in self?.resetTodayStats() },
            setReadAbove: { [weak self] on in self?.setEngineBool(key: "readAbove", value: on) },
            setSlips: { [weak self] on in self?.setEngineBool(key: "slips", value: on) },
            setAutoUnload: { [weak self] on in self?.setAutoUnload(on) },
            setAutoUpdates: { [weak self] on in self?.setAutoUpdates(on) },
            setStartAtLogin: { [weak self] on in self?.setStartAtLogin(on) },
            unloadModel: { [weak self] in self?.unloadModel() },
            restartDecoder: { [weak self] in self?.restartDecoder() },
            checkForUpdates: { [weak self] in self?.checkForUpdates() },
            openLogs: { Self.openLogs() },
            openSupportFolder: { Self.openSupportFolder() },
            quit: { [weak self] in self?.quit() }
        )
    }

    private func snapshot() -> StatusMenu.Snapshot {
        let memMB = engine?.decoderPid.flatMap { Memory.process($0)?.footprintMB }
        let appId = lastExternalApp?.id
        return StatusMenu.Snapshot(
            isOn: isOn,
            isLoading: isLoading,
            trusted: Permission.trusted,
            decoderRunning: engine?.decoderRunning ?? false,
            decoderMemoryMB: memMB,
            lastDecodeMs: engine?.lastDecodeMs,
            activeModelName: StatusMenu.activeModelDisplayName(),
            keymapOpen: keymapPanel.isVisible,
            frontAppId: appId,
            frontAppName: lastExternalApp?.name,
            frontAppProfile: Engine.effectiveProfile(for: appId),
            statsSummary: SessionStats.shared.summaryLine(),
            modelTaskStatus: modelTaskStatus
        )
    }

    private func refreshMenuIcon() {
        statusMenu?.updateIcon(for: snapshot())
    }

    private func command(_ cmd: String) -> String {
        switch cmd {
        case "--on": choose(true)
        case "--off": choose(false)
        case "--toggle": choose(!isOn)
        case "--unload":
            unloadModel()
            return "off"
        case "--quit":
            DispatchQueue.main.async { self.quit() }
            return "off"
        case "--permission":
            return Permission.trusted ? "trusted" : "not trusted"
        case "--hand":
            return engine?.handState ?? ""
        case "--request-access":
            Log.event("access-requested")
            return Permission.request() ? "trusted" : "asked"
        case "--contacts":
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            lookAtContacts(asking: false)
            return contacts.state.rawValue
        case "--request-contacts":
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            return contacts.request() ? "asked" : contacts.state.rawValue
        default: break
        }
        return isOn ? "on" : "off"
    }

    static var chosenOn: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "keyboardOn") == nil || d.bool(forKey: "keyboardOn")
    }

    func choose(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "keyboardOn")
        if !on {
            waitingForTrust?.invalidate()
            waitingForTrust = nil
        }
        setOn(on)
        refreshMenuIcon()
    }

    private func startOn() {
        if Permission.trusted {
            setOn(true)
            return
        }
        Log.event("on-at-start-waits-for-trust")
        waitingForTrust?.invalidate()
        waitingForTrust = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, Self.chosenOn, !self.isOn else {
                t.invalidate()
                self?.waitingForTrust = nil
                return
            }
            if Permission.trusted {
                t.invalidate()
                self.waitingForTrust = nil
                self.setOn(true)
            }
            self.refreshMenuIcon()
        }
    }

    private func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            cancelIdleUnload()
            guard Permission.trusted else {
                Log.event("on-refused-not-trusted")
                waitForTrust()
                refreshMenuIcon()
                return
            }
            let e = engine ?? Engine()
            engine = e
            e.onDecoderFailed = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-decoder-not-ready")
                self.setOn(false)
                Banner.show("Naimer Keyboard is off", "its model did not load")
            }
            e.onModel = { [weak self] up in
                guard let self, self.isOn else { return }
                self.isLoading = !up
                self.refreshMenuIcon()
                if up { self.lookAtContacts() }
            }
            e.onTrustLost = { [weak self] in self?.trustLost() }
            e.onHandOff = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-left-option-hand-alone")
                self.setOn(false)
            }
            e.onCandidates = { [weak self, weak e] items, selected in
                guard let self, let e else { return }
                self.candidatePanel.update(items: items, selected: selected, frontPid: e.currentFrontPid) { [weak e] idx in
                    e?.pickCandidateFromUI(idx)
                }
            }
            e.reloadPreferences()
            guard e.start() else {
                Log.event("on-failed")
                retryAtUnlock()
                return
            }
            stopRetry()
            isOn = true
            isLoading = !e.modelUp
            refreshMenuIcon()
            showToggleBanner(on: true)
            trustWatch = Timer.scheduledTimer(withTimeInterval: Self.trustEvery, repeats: true) { [weak self] _ in
                guard let self, self.isOn else { return }
                if Permission.trusted { self.lookAtContacts() } else { self.trustLost() }
            }
            lookAtContacts()
            Log.event("on")
        } else {
            waitingForTrust?.invalidate()
            waitingForTrust = nil
            trustWatch?.invalidate()
            trustWatch = nil
            stopRetry()
            candidatePanel.hide()
            engine?.stop()
            isOn = false
            isLoading = false
            refreshMenuIcon()
            showToggleBanner(on: false)
            scheduleIdleUnloadIfNeeded()
            Log.event("off")
        }
    }

    // MARK: - Per-App Mode Profiles

    private func setFrontAppProfile(_ profile: Engine.AppProfile) {
        guard let app = lastExternalApp else { return }
        let d = UserDefaults.standard
        var profiles = d.dictionary(forKey: "appProfiles") as? [String: String] ?? [:]
        var paused = Set(d.stringArray(forKey: "pausedApps") ?? [])
        var names = d.dictionary(forKey: "pausedAppNames") as? [String: String] ?? [:]
        profiles[app.id] = profile.rawValue
        names[app.id] = app.name
        if profile == .paused { paused.insert(app.id) } else { paused.remove(app.id) }
        d.set(profiles, forKey: "appProfiles")
        d.set(Array(paused).sorted(), forKey: "pausedApps")
        d.set(names, forKey: "pausedAppNames")
        d.synchronize()
        engine?.reloadPreferences()
        refreshMenuIcon()
        let label = profile == .paused ? "Paused" : profile == .code ? "Code & CLI Passthrough" : "Standard (Prose)"
        Banner.show("\(app.name): \(label)", "Naimer Keyboard", seconds: 1.4)
    }

    private func resetAppProfile(_ id: String) {
        let d = UserDefaults.standard
        var profiles = d.dictionary(forKey: "appProfiles") as? [String: String] ?? [:]
        var paused = Set(d.stringArray(forKey: "pausedApps") ?? [])
        profiles.removeValue(forKey: id)
        paused.remove(id)
        d.set(profiles, forKey: "appProfiles")
        d.set(Array(paused).sorted(), forKey: "pausedApps")
        d.synchronize()
        engine?.reloadPreferences()
        refreshMenuIcon()
    }

    private func clearAppProfiles() {
        let d = UserDefaults.standard
        d.removeObject(forKey: "appProfiles")
        d.removeObject(forKey: "pausedApps")
        d.synchronize()
        engine?.reloadPreferences()
        refreshMenuIcon()
    }

    private func setContacts(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "contacts")
        UserDefaults.standard.synchronize()
        if on {
            lookAtContacts(asking: true)
        } else {
            restartDecoder()
        }
    }

    private func requestContactsAccess() {
        UserDefaults.standard.set(true, forKey: "contacts")
        UserDefaults.standard.synchronize()
        if contacts.request() {
            Banner.show("Contacts access requested", "Approve macOS prompt to decode contact names", seconds: 2.0)
        } else if contacts.state == .read || contacts.state == .empty {
            lookAtContacts(asking: false)
            Banner.show("Contacts access granted", "Contact names are active in decoder", seconds: 1.8)
        } else {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Custom Dictionary & Drills

    private func openCustomDictionary() {
        dictionaryPanel.show { [weak self] in
            guard let self else { return }
            let words = DictionaryPanel.loadWords()
            if self.engine?.reloadCustomWords(words) == true {
                Banner.show("Custom dictionary updated", "\(words.count) pinned words active immediately", seconds: 1.8)
            } else {
                self.restartDecoder()
                Banner.show("Custom dictionary saved", "Reloading decoder with pinned words", seconds: 2.0)
            }
        }
    }

    private func pinClipboardWord(_ word: String) {
        guard DictionaryPanel.appendWord(word) else { return }
        let words = DictionaryPanel.loadWords()
        if engine?.reloadCustomWords(words) == true {
            Banner.show("Pinned “\(word)”", "Active immediately in decoder", seconds: 1.5)
        } else {
            restartDecoder()
            Banner.show("Pinned “\(word)”", "Saved to custom dictionary", seconds: 1.6)
        }
    }

    private func setToggleBanner(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "toggleBanner")
        UserDefaults.standard.synchronize()
    }

    private func showToggleBanner(on: Bool) {
        let d = UserDefaults.standard
        guard d.object(forKey: "toggleBanner") == nil || d.bool(forKey: "toggleBanner") else { return }
        if on {
            Banner.show("Naimer On", StatusMenu.TypingMode.current.shortLabel, seconds: 0.85)
        } else {
            Banner.show("Naimer Off", "", seconds: 0.7)
        }
    }

    private static func openPracticeDrills() {
        let fm = FileManager.default
        var candidates = [
            StatusMenu.supportDir + "/rt/current/docs/drill.html",
        ]
        if let res = Bundle.main.resourcePath {
            candidates.append(res + "/drill.html")
        }
        for path in candidates where fm.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        if let url = URL(string: "https://jackn11.github.io/naimer-keyboard/drill.html") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Typing Mode & Toggle Shortcut

    private func selectTypingMode(_ mode: StatusMenu.TypingMode) {
        let d = UserDefaults.standard
        switch mode {
        case .tenKeys:
            d.removeObject(forKey: "keys")
            d.set("both", forKey: "hand")
        case .allKeys:
            d.set(26, forKey: "keys")
        case .leftHand:
            d.removeObject(forKey: "keys")
            d.set("left", forKey: "hand")
        case .rightHand:
            d.removeObject(forKey: "keys")
            d.set("right", forKey: "hand")
        }
        try? FileManager.default.removeItem(atPath: StatusMenu.supportDir + "/hand")
        d.synchronize()

        let wasOn = isOn
        if wasOn { setOn(false) }
        Keys.map = Keys.chosen()
        toggle?.resetState()
        keymapPanel.refreshIfVisible()
        Log.event("mode-changed", [("keys", Double(Keys.map.homeKeys.count))])
        Banner.show(mode.shortLabel, "Naimer Keyboard", seconds: 1.4)
        if wasOn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.setOn(true) }
        } else {
            engine?.shutdown()
            refreshMenuIcon()
        }
    }

    private func selectToggleKey(_ key: ToggleKey) {
        ToggleKey.save(key)
        toggle?.resetState()
        keymapPanel.refreshIfVisible()
        refreshMenuIcon()
        Banner.show("Toggle key: \(key.shortLabel)", "Double-tap to switch On/Off", seconds: 1.6)
    }

    private func setCandidateBar(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "candidateBar")
        UserDefaults.standard.synchronize()
        if !on { candidatePanel.hide() }
    }

    private func setCodePassthrough(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "codePassthrough")
        UserDefaults.standard.synchronize()
        engine?.reloadPreferences()
    }

    private func resetTodayStats() {
        SessionStats.shared.reset()
        refreshMenuIcon()
    }

    // MARK: - Model Manager & Local Quantizer

    private func runModelTask(_ task: StatusMenu.ModelTask) {
        guard modelTaskStatus == nil else { return }
        guard let scriptPath = Self.modelManagerScript() else {
            Banner.show("Model manager unavailable", "manage_models.py was not found", seconds: 2.5)
            return
        }
        let python = StatusMenu.supportDir + "/venv/bin/python"
        guard FileManager.default.isExecutableFile(atPath: python) else {
            Banner.show("Python runtime missing", "Expected venv at \(python)", seconds: 2.5)
            return
        }
        let modelsDir = StatusMenu.supportDir + "/models"
        let args: [String]
        let statusLabel: String
        let targetName: String

        switch task {
        case .quantizeLlama4Bit:
            guard let src = StatusMenu.findLocalLlama8Bit() else {
                Banner.show("No 8-bit Llama model found", "Install the default model first", seconds: 2.5)
                return
            }
            targetName = "llama-3.2-1b-4bit"
            statusLabel = "Quantizing Llama-3.2-1B to 4-bit…"
            args = [scriptPath, "quantize", "--src", src, "--dst", modelsDir + "/" + targetName, "--bits", "4"]
        case .downloadSmolLM4Bit:
            targetName = "smollm2-360m-4bit"
            statusLabel = "Downloading SmolLM2-360M (4-bit)…"
            args = [scriptPath, "download", "--repo", "HuggingFaceTB/SmolLM2-360M",
                    "--dst", modelsDir + "/" + targetName, "--bits", "4"]
        case .downloadQwen06B4Bit:
            targetName = "qwen3-0.6b-4bit"
            statusLabel = "Downloading Qwen3-0.6B-Base (4-bit)…"
            args = [scriptPath, "download", "--repo", "Qwen/Qwen3-0.6B-Base",
                    "--dst", modelsDir + "/" + targetName, "--bits", "4"]
        }

        modelTaskStatus = statusLabel
        refreshMenuIcon()
        Banner.show(statusLabel, "Running in background", seconds: 2.2)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: python)
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            let home = NSHomeDirectory()
            env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = env
            let errPipe = Pipe()
            p.standardOutput = FileHandle.nullDevice
            p.standardError = errPipe
            var ok = false
            var errMsg = ""
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
                if !ok {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    errMsg = String(decoding: data, as: UTF8.self)
                        .split(separator: "\n").last.map(String.init) ?? "exit status \(p.terminationStatus)"
                }
            } catch {
                errMsg = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelTaskStatus = nil
                self.refreshMenuIcon()
                if ok {
                    self.selectModel(targetName)
                    Banner.show("Model ready: \(targetName)", "Switched active decoder model", seconds: 2.5)
                } else {
                    Banner.show("Model task failed", errMsg, seconds: 3.5)
                }
            }
        }
    }

    private static func modelManagerScript() -> String? {
        let fm = FileManager.default
        var paths = [StatusMenu.supportDir + "/rt/current/scripts/manage_models.py"]
        if let res = Bundle.main.resourcePath {
            paths.append(res + "/manage_models.py")
        }
        return paths.first { fm.fileExists(atPath: $0) }
    }

    // MARK: - Idle Unload & Decoder Control

    private func scheduleIdleUnloadIfNeeded() {
        cancelIdleUnload()
        let d = UserDefaults.standard
        let enabled = d.object(forKey: "autoUnloadIdle") == nil || d.bool(forKey: "autoUnloadIdle")
        guard enabled, engine?.decoderRunning == true else { return }
        let secs = max(30, d.double(forKey: "autoUnloadSeconds"))
        idleUnloadTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in
            guard let self, !self.isOn else { return }
            self.engine?.shutdown()
            self.idleUnloadTimer = nil
            self.refreshMenuIcon()
            Log.event("decoder-unloaded-idle")
        }
    }

    private func cancelIdleUnload() {
        idleUnloadTimer?.invalidate()
        idleUnloadTimer = nil
    }

    private func unloadModel() {
        cancelIdleUnload()
        if isOn { setOn(false) }
        cancelIdleUnload()
        engine?.shutdown()
        refreshMenuIcon()
        Log.event("decoder-unloaded-manual")
    }

    private func restartDecoder() {
        let wasOn = isOn
        if wasOn {
            isLoading = true
            refreshMenuIcon()
            engine?.restartDecoder()
        } else {
            engine?.shutdown()
            refreshMenuIcon()
        }
    }

    private func selectModel(_ name: String?) {
        let d = UserDefaults.standard
        if let name, !name.isEmpty {
            d.set(name, forKey: "model")
        } else {
            d.removeObject(forKey: "model")
        }
        d.synchronize()
        if isOn {
            isLoading = true
            refreshMenuIcon()
            engine?.restartDecoder()
        } else {
            engine?.shutdown()
            refreshMenuIcon()
        }
        Log.event("model-selected")
    }

    private func selectLayout(_ layout: String) {
        let normalized = Keys.supportedLayouts.contains(layout.lowercased()) ? layout.lowercased() : "qwerty"
        let support = StatusMenu.supportDir
        try? FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true)
        try? (normalized + "\n").write(toFile: support + "/layout", atomically: true, encoding: .utf8)
        UserDefaults.standard.set(normalized, forKey: "layout")
        UserDefaults.standard.synchronize()
        relaunchApp(reEnable: isOn)
    }

    private func setLearning(_ on: Bool) {
        let fm = FileManager.default
        let flag = StatusMenu.supportDir + "/learning-off"
        if on {
            try? fm.removeItem(atPath: flag)
        } else {
            try? fm.createDirectory(atPath: StatusMenu.supportDir, withIntermediateDirectories: true)
            fm.createFile(atPath: flag, contents: nil)
        }
        restartDecoder()
    }

    private func clearLearnedData() {
        let lines = StatusMenu.learnedLineCount()
        let alert = NSAlert()
        alert.messageText = "Clear Learned Typing Data?"
        alert.informativeText = "This deletes \(lines) saved lines and personalized slip rates from your Mac. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear Data")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let wasOn = isOn
        if wasOn { setOn(false) }
        cancelIdleUnload()
        engine?.shutdown()

        let fm = FileManager.default
        let support = StatusMenu.supportDir
        for f in ["typed.jsonl", "typed.jsonl.tmp", "typed-earlier.txt", "typed-recent.txt",
                  "typed-prompt.txt", "typed-chat.txt", "typed-email.txt", "typed-search.txt",
                  "slips.json", "slips.json.tmp"] {
            try? fm.removeItem(atPath: support + "/" + f)
        }
        if wasOn { setOn(true) }
        refreshMenuIcon()
        Banner.show("Learned data cleared", "Typing history removed from this Mac", seconds: 2.0)
    }

    private func setEngineBool(key: String, value: Bool) {
        UserDefaults.standard.set(value, forKey: key)
        UserDefaults.standard.synchronize()
        let wasOn = isOn
        if wasOn { setOn(false) }
        cancelIdleUnload()
        engine?.shutdown()
        engine = nil
        if wasOn { setOn(true) }
        refreshMenuIcon()
    }

    private func setAutoUnload(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "autoUnloadIdle")
        UserDefaults.standard.synchronize()
        if on && !isOn { scheduleIdleUnloadIfNeeded() } else { cancelIdleUnload() }
    }

    private func setAutoUpdates(_ on: Bool) {
        let fm = FileManager.default
        let flag = StatusMenu.supportDir + "/updates-off"
        let uid = getuid()
        if on {
            try? fm.removeItem(atPath: flag)
            Self.writeUpdateLaunchAgent()
            Self.runLaunchctl(["bootstrap", "gui/\(uid)", StatusMenu.updateAgentPath])
        } else {
            try? fm.createDirectory(atPath: StatusMenu.supportDir, withIntermediateDirectories: true)
            fm.createFile(atPath: flag, contents: nil)
            Self.runLaunchctl(["bootout", "gui/\(uid)/com.jacknaimer.naimer-keyboard.update"])
            try? fm.removeItem(atPath: StatusMenu.updateAgentPath)
        }
    }

    private func setStartAtLogin(_ on: Bool) {
        let uid = getuid()
        if on {
            Self.writeAppLaunchAgent()
            Self.runLaunchctl(["enable", "gui/\(uid)/com.jacknaimer.naimer-keyboard"])
        } else {
            try? FileManager.default.removeItem(atPath: StatusMenu.launchAgentPath)
            Self.runLaunchctl(["disable", "gui/\(uid)/com.jacknaimer.naimer-keyboard"])
        }
    }

    private func openAccessibilitySettings() {
        _ = Permission.request()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func checkForUpdates() {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        let current = StatusMenu.currentVersion()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let latest = Self.fetchLatestReleaseTag()
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingUpdates = false
                self.presentUpdateResult(current: current, latest: latest)
            }
        }
    }

    private func presentUpdateResult(current: String, latest: String?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        guard let latest else {
            alert.messageText = "Could Not Check for Updates"
            alert.informativeText = "Unable to reach GitHub releases. Check your internet connection and try again."
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        let latestNum = latest.hasPrefix("v") ? String(latest.dropFirst()) : latest
        if Self.isNewerVersion(latestNum, than: current) {
            alert.messageText = "Update Available: Naimer Keyboard \(latest)"
            alert.informativeText = "You are currently running v\(current). Would you like to install \(latest) now?"
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Install Update")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                Self.runUpdateScript()
            }
        } else {
            alert.messageText = "Naimer Keyboard is Up to Date"
            alert.informativeText = "You are running the latest version (v\(current))."
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func relaunchApp(reEnable: Bool) {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = reEnable
            ? "sleep 0.4; /usr/bin/open -g \"$1\"; sleep 0.6; \"$2\" --on"
            : "sleep 0.4; /usr/bin/open -g \"$1\""
        p.arguments = ["-c", script, "_", Bundle.main.bundleURL.path, exe]
        try? p.run()
        quit()
    }

    private func lookAtContacts(asking: Bool = true) {
        contacts.look(takes: isOn && engine?.takesNames == true, quiet: { [weak self] in asking && self?.engine?.mayAsk == true })
    }

    private func changeKeys() {
        let all = Keys.map.hand != .all
        Keys.keep(all: all)
        setOn(false)
        Keys.map = Keys.chosen()
        keymapPanel.refreshIfVisible()
        Log.event("keys-changed", [("keys", Double(Keys.map.homeKeys.count))])
        Banner.show(all ? "26 keys" : Keys.map.hand == nil ? "10 keys" : "One hand", "Naimer Keyboard", seconds: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.choose(true) }
    }

    private func waitForTrust() {
        waitingForTrust?.invalidate()
        var tries = 0
        waitingForTrust = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            tries += 1
            if Permission.trusted {
                t.invalidate()
                self?.waitingForTrust = nil
                self?.setOn(true)
            } else if tries >= 60 {
                t.invalidate()
                self?.waitingForTrust = nil
            }
        }
    }

    private func retryAtUnlock() {
        guard unlockObserver == nil else { return }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isOn else { return }
            self.stopRetry()
            Log.event("on-retried-at-unlock")
            self.setOn(true)
        }
    }

    private func stopRetry() {
        if let o = unlockObserver { DistributedNotificationCenter.default().removeObserver(o) }
        unlockObserver = nil
    }

    private func trustLost() {
        guard isOn else { return }
        Log.event("off-not-trusted")
        setOn(false)
        Banner.show("Naimer Keyboard is off", "it no longer has the Accessibility permission")
        onTrustLost?()
    }

    private func quit() {
        cancelIdleUnload()
        keymapPanel.hide()
        candidatePanel.hide()
        dictionaryPanel.close()
        if let obs = frontAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            frontAppObserver = nil
        }
        engine?.stop()
        engine?.shutdown()
        Log.event("quit")
        Log.drain()
        exit(0)
    }

    // MARK: - System Helpers

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func writeAppLaunchAgent() {
        let fm = FileManager.default
        let dir = (StatusMenu.launchAgentPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: StatusMenu.logsDir, withIntermediateDirectories: true)
        let exe = Bundle.main.executablePath ?? ("~/Applications/Naimer Keyboard.app/Contents/MacOS/Naimer Keyboard" as NSString).expandingTildeInPath
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key><string>com.jacknaimer.naimer-keyboard</string>
        \t<key>AssociatedBundleIdentifiers</key><string>com.jacknaimer.naimer-keyboard</string>
        \t<key>ProgramArguments</key><array><string>\(xmlEscape(exe))</string></array>
        \t<key>RunAtLoad</key><true/>
        \t<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
        \t<key>ProcessType</key><string>Interactive</string>
        \t<key>StandardErrorPath</key><string>\(xmlEscape(StatusMenu.logsDir + "/app-errors.log"))</string>
        </dict>
        </plist>
        """
        try? plist.write(toFile: StatusMenu.launchAgentPath, atomically: true, encoding: .utf8)
    }

    private static func writeUpdateLaunchAgent() {
        let fm = FileManager.default
        let dir = (StatusMenu.updateAgentPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: StatusMenu.logsDir, withIntermediateDirectories: true)
        let script = StatusMenu.supportDir + "/rt/current/scripts/update.sh"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key><string>com.jacknaimer.naimer-keyboard.update</string>
        \t<key>AssociatedBundleIdentifiers</key><string>com.jacknaimer.naimer-keyboard</string>
        \t<key>ProgramArguments</key><array><string>/bin/bash</string><string>\(xmlEscape(script))</string></array>
        \t<key>StartInterval</key><integer>3600</integer>
        \t<key>RunAtLoad</key><true/>
        \t<key>ProcessType</key><string>Background</string>
        \t<key>LowPriorityIO</key><true/>
        \t<key>StandardOutPath</key><string>\(xmlEscape(StatusMenu.logsDir + "/update.log"))</string>
        \t<key>StandardErrorPath</key><string>\(xmlEscape(StatusMenu.logsDir + "/update.log"))</string>
        </dict>
        </plist>
        """
        try? plist.write(toFile: StatusMenu.updateAgentPath, atomically: true, encoding: .utf8)
    }

    private static func runLaunchctl(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    private static func fetchLatestReleaseTag() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-fsS", "--no-location", "--max-time", "10", "-o", "/dev/null", "-w", "%{redirect_url}",
                       "https://github.com/jackn11/naimer-keyboard/releases/latest"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return nil
        }
        guard p.terminationStatus == 0 else { return nil }
        let url = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = url.range(of: "/releases/tag/") else { return nil }
        let tag = String(url[range.upperBound...])
        return tag.hasPrefix("v") ? tag : nil
    }

    private static func isNewerVersion(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        guard !pa.isEmpty, !pb.isEmpty else { return false }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func runUpdateScript() {
        let cli = StatusMenu.supportDir + "/rt/current/scripts/naimer-keyboard"
        guard FileManager.default.isExecutableFile(atPath: cli) else {
            if let url = URL(string: "https://github.com/jackn11/naimer-keyboard/releases/latest") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [cli, "update"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        Banner.show("Updating Naimer Keyboard", "The update is installing in the background", seconds: 3.0)
    }

    private static func openLogs() {
        let logFile = StatusMenu.logsDir + "/app.log"
        if FileManager.default.fileExists(atPath: logFile) {
            NSWorkspace.shared.open(URL(fileURLWithPath: logFile))
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: StatusMenu.logsDir)
        }
    }

    private static func openSupportFolder() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: StatusMenu.supportDir)
    }
}
