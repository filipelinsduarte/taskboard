import Foundation

package enum GmailDraftLink: Equatable {
    case thread(String)
    case message(String)

    package init?(url: URL) {
        guard url.scheme == "https", url.host == "mail.google.com" || url.host == "gmail.googleapis.com" else { return nil }
        let path = url.pathComponents
        if let resource = path.dropLast().last, let id = path.last, Self.valid(id) {
            if resource == "threads" { self = .thread(id); return }
            if resource == "messages" { self = .message(id); return }
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let message = query.first(where: { ["messageId", "permmsgid"].contains($0.name) })?.value {
            let id = message.hasPrefix("msg-f:") ? String(message.dropFirst(6)) : message
            guard Self.valid(id) else { return nil }
            if message.hasPrefix("msg-f:"), let number = UInt64(id) {
                self = .message(String(number, radix: 16))
            } else {
                self = .message(id)
            }
            return
        }
        if let thread = query.first(where: { ["th", "threadId"].contains($0.name) })?.value, Self.valid(thread) {
            self = .thread(thread)
            return
        }
        // Gmail mailbox links carry the conversation ID after the mailbox or search name.
        let fragment = url.fragment?.split(separator: "/") ?? []
        guard fragment.count >= 2, let last = fragment.last, Self.valid(String(last)) else { return nil }
        self = .thread(String(last))
    }

    private static func valid(_ id: String) -> Bool {
        id.wholeMatch(of: #/[A-Za-z0-9_-]{1,256}/#) != nil
    }
}

package struct GmailDraftMetadata {
    package let reply: GmailReply
    package let sender: [String]
    package let to: [String]
    package let cc: [String]
}
