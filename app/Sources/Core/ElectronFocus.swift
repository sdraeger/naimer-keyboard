// Focus and the text above in Electron and Chromium apps, whose accessibility is switched on one app at a time.
import Foundation

enum ElectronFocus {
    static let defaultApps = ["com.tinyspeck.slackmacgap", "com.google.Chrome"]
    static let chromeLike = ["com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
                             "org.chromium.Chromium", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta",
                             "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary", "com.brave.Browser",
                             "com.brave.Browser.beta", "com.brave.Browser.nightly"]

    enum Engine { case native, gecko, chromium }

    enum Ask: Equatable { case never, terminal, native, gecko, electron }

    static func ask(app id: String, terminal: Bool, engine: Engine?, gecko: Bool, electron: Set<String>) -> Ask {
        if terminal { return .terminal }
        guard let engine else { return .never }
        switch engine {
        case .native: return .native
        case .gecko: return gecko ? .gecko : .never
        case .chromium: return electron.contains(id) && AboveText.allowed(id, never: []) ? .electron : .never
        }
    }

    enum SwitchOn: Equatable { case nothing, askRole, askRoleInFront }

    static func switchOn(_ ask: Ask, app id: String) -> SwitchOn {
        switch ask {
        case .gecko: return GeckoWake.apps.contains(id) ? .askRoleInFront : .nothing
        case .electron: return .askRole
        case .never, .terminal, .native: return .nothing
        }
    }

    static let pageMark = "AXDOMIdentifier"

    static let askAgain: TimeInterval = 10
    static let maxAsks = 5

    enum Silent: Equatable { case askRole, readAgain, nothing }

    static func silent(sinceAsked: TimeInterval?, asks: Int, readAgain: Bool) -> Silent {
        if asks < maxAsks && (sinceAsked.map { $0 >= askAgain } ?? true) { return .askRole }
        return readAgain ? .nothing : .readAgain
    }
    static let suggestion: Set<String> = ["AXStaticText", "AXMenuItem", "AXRow", "AXCell"]
    static let notText: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
                                       "AXMenuButton", "AXDisclosureTriangle", "AXImage", "AXSlider", "AXIncrementor",
                                       "AXTabGroup", "AXToolbar", "AXList", "AXOutline", "AXTable", "AXGroup"]

    struct Reading: Equatable {
        var text: Bool?
        var stands = false
        var page = true
        var count: String
    }

    static let keyWindow: TimeInterval = 1

    static func byKeyboard(known: Bool, sinceKey: TimeInterval, sinceClick: TimeInterval,
                           sinceFront: TimeInterval) -> Bool {
        known || (sinceKey <= keyWindow && sinceKey <= sinceClick && sinceKey <= sinceFront)
    }

    static func focus(role: String?, names: [String], valueSettable: Bool, focusable: () -> Bool?,
                      fieldOwns: () -> Bool, byKeyboard: () -> Bool) -> Reading {
        guard let role else { return Reading(text: nil, page: false, count: "electron-read-failed") }
        let r = AboveText.roleName(role)
        guard names.contains(pageMark) else {
            let what = role == "AXWindow" ? "window" : role == "AXScrollArea" ? "scroll-area"
                : role == "AXApplication" ? "app" : "outside-page-\(r)"
            return Reading(text: nil, page: false, count: "electron-read-\(what)")
        }
        let editable = names.contains("AXEditableAncestor")
        if names.contains("AXSelectedTextRange") {
            if valueSettable || editable { return Reading(text: true, count: "electron-focus-text") }
            return Reading(text: nil, count: "electron-focus-unknown-\(r)")
        }
        if editable { return Reading(text: nil, stands: true, count: "electron-focus-unknown-inside-editor") }
        if suggestion.contains(role) { return Reading(text: nil, stands: true, count: "electron-suggestion-\(r)") }
        guard notText.contains(role) else { return Reading(text: nil, count: "electron-focus-unknown-\(r)") }
        guard let own = focusable() else { return Reading(text: nil, count: "electron-read-failed") }
        if !own { return Reading(text: nil, stands: true, count: "electron-suggestion-unfocusable-\(r)") }
        if fieldOwns() { return Reading(text: nil, stands: true, count: "electron-suggestion-owned-\(r)") }
        guard byKeyboard() else { return Reading(text: nil, stands: true, count: "electron-focus-not-by-key-\(r)") }
        return Reading(text: false, count: "electron-focus-not-text-\(r)")
    }

    static let rereadEvery: TimeInterval = 3
    static let rereadQuiet: TimeInterval = 1.5
    static let rereadPresent: TimeInterval = 60

    static func rereadDue(text: Bool?, sinceRead: TimeInterval, sinceKey: TimeInterval,
                          sinceInput: () -> TimeInterval) -> Bool {
        text == true && sinceRead >= rereadEvery && sinceKey >= rereadQuiet && sinceInput() <= rereadPresent
    }

    static func keyCount(text: Bool?, takes: Bool) -> String {
        switch text {
        case true?: return "electron-key-text"
        case false?: return takes ? "electron-key-not-text-active" : "electron-key-dormant"
        case nil: return "electron-key-unknown"
        }
    }
}

struct GeckoWake {
    static let apps: Set<String> = FrontGate.guarded.union(["org.mozilla.firefox"])
    static let again: TimeInterval = 1
    static let tries = 10
    static let silentAgain: TimeInterval = 10
    static let silentTries = 5
    static let reads: [TimeInterval] = [1, 2, 4]

    private(set) var answered = false
    private var failed = 0
    private var silent = 0
    private var askedAt: TimeInterval?

    mutating func front() { failed = 0 }

    func due(silent nothing: Bool = false, now: TimeInterval) -> Bool {
        let since = askedAt.map { now - $0 } ?? .infinity
        if !answered { return Self.askAgain(failed: failed, since: since) }
        return nothing && silent < Self.silentTries && since >= Self.silentAgain
    }

    mutating func asked(answered a: Bool, now: TimeInterval) {
        askedAt = now
        if a {
            if answered { silent += 1 }
            answered = true
        } else if answered {
            silent += 1
        } else {
            failed += 1
        }
    }

    mutating func read() { silent = 0 }

    var keepsTrying: Bool { !answered && failed < Self.tries }

    static func askAgain(failed: Int, since: TimeInterval) -> Bool { since >= (failed < tries ? again : silentAgain) }
}
