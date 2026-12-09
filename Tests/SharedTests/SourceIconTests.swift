#if os(macOS)
import AppKit
import Shared
import Testing

@Test(arguments: [
    (" TaskBoard Brain ", SourceIcon.brainAgent), ("brain_agent", .brainAgent), ("Grok", .grok),
    ("Notion", .notion), ("notion.so", .notion),
    ("Gmail", .gmail), ("mail.google.com", .gmail), ("Email", .email), ("Outlook", .email),
    ("slack.com", .slack), ("Slack", .slack),
    ("Codex", .codex), ("ChatGPT", .codex), ("openai.com", .codex),
    ("Claude Code", .claude), ("Claude", .claude), ("claude.ai", .claude),
    ("Gemini", .gemini), ("gemini.google.com", .gemini), ("AGY", .gemini), ("Antigravity", .gemini),
    ("Manual", .manual), ("Planner", .manual), ("System", .system)
])
func sourceStringMapsToIcon(_ input: (String, SourceIcon)) {
    #expect(SourceIcon(source: input.0) == input.1)
}

@Test func taskSourceUsesStoredOriginAndGmailEvidence() {
    var item = TodoItem(title: "Review", source: "Outlook")
    #expect(item.displayOrigin == .email)
    #expect(SourceIcon(item: item) == .email)
    item.urlString = "https://mail.google.com/mail/"
    #expect(SourceIcon(item: item) == .gmail)
    item.origin = .notion
    #expect(SourceIcon(item: item) == .notion)
    item.origin = .email
    item.urlString = "https://mail.google.com.example.org/"
    #expect(SourceIcon(item: item) == .email)
}

@Test @MainActor func sourceMenuIconsKeepTheirColorAndPointSize() throws {
    for origin in TaskOrigin.allCases {
        let image = try #require(SourceIcon(origin: origin, gmailBacked: true).menuImage)
        #expect(image.size == NSSize(width: 16, height: 16))
        #expect(!image.isTemplate)
    }
}
#endif
