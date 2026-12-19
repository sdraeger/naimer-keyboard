// What kind of place the keys go to (Spotlight, an address bar, a search field, a terminal or an assistant's box).
import Foundation

enum PlaceKind {
    static let assistants: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat"]

    struct Box: Equatable {
        var isSearch: Bool
        var outside = true
        static let search = Box(isSearch: true), plain = Box(isSearch: false)
        static let searchSubrole = "AXSearchField"
        var kind: String? { isSearch ? "search" : outside ? "plain" : nil }
        var unnamed: Box { Box(isSearch: false, outside: outside) }
    }

    static func of(launcher: Bool, bar: Bool, box: Box? = nil, field: String?, app: String?, terminal: Bool) -> String? {
        if launcher { return "launcher" }
        if bar { return "address" }
        if let box { return box.kind }
        return field ?? (terminal || app.map(assistants.contains) == true ? "prompt" : nil)
    }

    static let pages: [(kind: String, hosts: [String])] = [
        ("prompt", ["chatgpt.com", "claude.ai", "gemini.google.com", "copilot.microsoft.com", "perplexity.ai", "grok.com",
                    "chat.deepseek.com", "chat.mistral.ai", "poe.com", "aistudio.google.com"]),
        ("email", ["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com",
                   "outlook.cloud.microsoft", "mail.yahoo.com", "mail.proton.me"]),
        ("chat", ["web.whatsapp.com", "messenger.com", "web.telegram.org", "app.slack.com", "discord.com",
                  "teams.microsoft.com", "teams.cloud.microsoft"]),
    ]

    static func page(_ address: String) -> String? {
        guard let host = PageHost.of(address) else { return nil }
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return pages.first { $0.hosts.contains(h) }?.kind
    }
}

extension PlaceKind.Box {
    init(search: Bool, window: FrontGate.WindowSeen) {
        self.init(isSearch: search, outside: window.outside)
    }
}

struct HeldPage {
    private(set) var held: String?
    private var known = false
    var kind: String? { known ? held : nil }

    mutating func read(_ kind: String?) { held = kind ?? held }

    mutating func focus(same: Bool?) {
        known = same != nil
        if same == false { held = nil }
    }

    mutating func dropped() { held = nil }
}
