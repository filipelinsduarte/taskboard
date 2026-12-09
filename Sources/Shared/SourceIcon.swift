import Foundation

package enum SourceIcon: String, Sendable {
    case brainAgent, grok, notion, gmail, email, slack, codex, claude, gemini, manual, system

    package init(source: String?) {
        let name = source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch name {
        case "brainagent", "brainagent.png": self = .brainAgent
        case "grok", "grok.com": self = .grok
        case "notion.so": self = .notion
        case "gmail", "mail.google.com": self = .gmail
        case "outlook", "outlook.com", "outlook.office.com": self = .email
        case "slack.com": self = .slack
        case "chatgpt", "chatgpt.com", "openai", "openai.com": self = .codex
        case "claude.ai", "anthropic.com": self = .claude
        case "gemini", "gemini.google.com", "agy", "antigravity": self = .gemini
        default:
            let origin = TaskOrigin.allCases.first { $0.rawValue == name || $0.label.lowercased() == name }
            self.init(origin: origin ?? .manual)
        }
    }

    package init(origin: TaskOrigin, gmailBacked: Bool = false) {
        switch origin {
        case .brainAgent: self = .brainAgent
        case .notion: self = .notion
        case .email: self = gmailBacked ? .gmail : .email
        case .slack: self = .slack
        case .codex: self = .codex
        case .claude: self = .claude
        case .gemini: self = .gemini
        case .manual: self = .manual
        case .system: self = .system
        }
    }

    package init(item: TodoItem) {
        if item.origin == nil || item.origin == .manual, SourceIcon(source: item.source) == .grok {
            self = .grok
        } else {
            self.init(origin: item.displayOrigin, gmailBacked: item.isGmailBacked)
        }
    }

    var origin: TaskOrigin {
        switch self {
        case .brainAgent, .grok: return .brainAgent
        case .notion: return .notion
        case .gmail, .email: return .email
        case .slack: return .slack
        case .codex: return .codex
        case .claude: return .claude
        case .gemini: return .gemini
        case .manual: return .manual
        case .system: return .system
        }
    }
}

#if os(macOS)
import AppKit
import SwiftUI

package struct SourceIconView: View {
    private let icon: SourceIcon
    private let size: CGFloat

    package init(_ icon: SourceIcon, size: CGFloat = SourceIcon.pointSize) {
        self.icon = icon
        self.size = size
    }

    package var body: some View {
        if let image = icon.image(size: size) {
            Image(nsImage: image)
                .accessibilityHidden(true)
        }
    }
}

package extension SourceIcon {
    static let pointSize: CGFloat = 16

    var menuImage: NSImage? { image(size: Self.pointSize) }

    fileprivate func image(size: CGFloat) -> NSImage? {
        if let logo = artwork {
            return Self.drawIcon(size: size) { bounds in
                let scale = min(bounds.width / logo.size.width, bounds.height / logo.size.height)
                let width = logo.size.width * scale
                let height = logo.size.height * scale
                logo.draw(in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                     width: width, height: height))
            }
        }

        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.75, weight: .regular)) else { return nil }

        return Self.drawIcon(size: size) { bounds in
            if self == .email {
                NSColor.systemBlue.setFill()
                bounds.fill()
            }
            let tint: NSColor = self == .email ? .white : .labelColor
            let coloredGlyph = glyph.withSymbolConfiguration(.init(paletteColors: [tint])) ?? glyph
            let rect = CGRect(x: bounds.midX - coloredGlyph.size.width / 2,
                              y: bounds.midY - coloredGlyph.size.height / 2,
                              width: coloredGlyph.size.width, height: coloredGlyph.size.height)
            coloredGlyph.draw(in: rect)
        }
    }

    private static func drawIcon(size: CGFloat, draw: @escaping (CGRect) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).addClip()
            draw(bounds)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = false
        return image
    }

    private var artwork: NSImage? {
        let names: [String]
        switch self {
        case .brainAgent: names = ["brainagent"]
        case .grok: names = ["grok.com"]
        case .notion: names = ["notion.so"]
        case .gmail: names = ["mail.google.com"]
        case .email: names = ["outlook.com", "outlook.office.com", "outlook"]
        case .slack: names = ["slack.com"]
        case .codex: names = ["chatgpt.com", "openai.com"]
        case .claude: names = ["claude.ai"]
        case .gemini: names = ["gemini.google.com", "gemini"]
        case .manual, .system: names = []
        }

        let packaged = Bundle.main.url(forResource: "TaskBoard_Shared", withExtension: "bundle")
            .flatMap(Bundle.init(url:))
        let bundle = packaged ?? .module
        for name in names {
            if let url = bundle.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 {
                return image
            }
        }
        return nil
    }

    private var symbol: String {
        switch self {
        case .brainAgent, .grok: return "bolt"
        case .notion: return "doc.text"
        case .gmail, .email: return "envelope.fill"
        case .slack: return "number"
        case .codex, .claude: return "terminal"
        case .gemini: return "sparkles"
        case .manual: return "hand.point.up.left"
        case .system: return "gearshape"
        }
    }
}
#endif
