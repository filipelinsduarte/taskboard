import Foundation

package enum GmailSendingError: LocalizedError {
    case clientFile, callback, consent, browser, wrongAccount, disconnected, missingAlias, fromChanged
    case invalidDraft, duplicate, apiDisabled, permission, unavailable, rejected(Int), deliveryUnknown, receiptFailed

    package var errorDescription: String? {
        switch self {
        case .clientFile: return "The Google Desktop OAuth client JSON file could not be read. Import your client_secret.json in Settings -> Connections -> Gmail."
        case .callback: return "The Google sign-in callback did not arrive. Try Connect Gmail again."
        case .consent: return "Google did not grant both Gmail permissions. Reconnect and allow sending and read access."
        case .browser: return "The default browser could not open Google sign-in."
        case .wrongAccount: return "Could not read a valid email address from the connected Google account."
        case .disconnected: return "Connect Gmail again in Settings."
        case .missingAlias: return "No verified Send-As email address was found in this Gmail account."
        case .fromChanged: return "The selected From address changed. Close and review the email again."
        case .invalidDraft: return "Check the draft’s To, Cc, Bcc, Subject, and body before sending."
        case .duplicate: return "This email was already sent or a send is pending. Check Gmail Sent before trying again."
        case .apiDisabled: return "Enable the Gmail API in your Google Cloud project, then try again."
        case .permission: return "Google denied Gmail access. Check the account’s permissions and reconnect Gmail."
        case .unavailable: return "Gmail is temporarily unavailable. Try again."
        case let .rejected(status): return "Gmail rejected the request (HTTP \(status))."
        case .deliveryUnknown: return "Gmail did not confirm delivery. Check Gmail Sent before trying again."
        case .receiptFailed: return "Gmail accepted the email, but Task OS could not save the receipt. Check Gmail Sent before trying again."
        }
    }
}

package struct GmailAlias: Decodable, Equatable {
    package let sendAsEmail: String
    package let isPrimary: Bool?
    package let verificationStatus: String?
}

package enum GmailIdentity {
    private static let defaults = UserDefaults(suiteName: "dev.taskboard.gmail") ?? .standard

    package static var connectedAccount: String? {
        let raw = defaults.string(forKey: "gmailConnectedAccount")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    package static var account: String {
        connectedAccount ?? "user@example.com"
    }

    package static var preferredFrom: String {
        let selected = defaults.string(forKey: "gmailFromAddress")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let selected, !selected.isEmpty { return selected }
        return account
    }

    package static func choices(_ aliases: [GmailAlias]) -> [String] {
        var seen = Set<String>()
        var primary: [String] = []
        var secondary: [String] = []
        for alias in aliases {
            let addr = alias.sendAsEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard GmailRecipients.isAddress(addr) else { continue }
            let verified = (alias.isPrimary == true) || (alias.verificationStatus == "accepted")
            guard verified else { continue }
            let key = addr.lowercased()
            guard seen.insert(key).inserted else { continue }
            if alias.isPrimary == true {
                primary.append(addr)
            } else {
                secondary.append(addr)
            }
        }
        return primary.sorted() + secondary.sorted()
    }

    package static func from(aliases: [GmailAlias], selected: String?) -> String? {
        let choices = choices(aliases)
        guard !choices.isEmpty else { return nil }
        if let selected,
           let matched = choices.first(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) {
            return matched
        }
        if let preferred = choices.first(where: { $0.caseInsensitiveCompare(preferredFrom) == .orderedSame }) {
            return preferred
        }
        return choices.first
    }
}

enum GmailRecipients {
    private static let email = #/[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#
    private static let named = #/^(.*)<([^<>]+)>$/#

    static func addresses(in value: String) -> [String] {
        value.matches(of: email).map { String($0.output) }
    }

    static func isAddress(_ value: String) -> Bool {
        guard value.utf8.count <= 254, value.wholeMatch(of: email) != nil else { return false }
        let parts = value.split(separator: "@")
        guard let local = parts.first, local.utf8.count <= 64,
              !local.hasPrefix("."), !local.hasSuffix("."), !local.contains(".."),
              let domain = parts.last else { return false }
        return domain.split(separator: ".").allSatisfy { label in
            label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
        }
    }

    static func parse(_ field: String) throws -> [String] {
        guard !field.contains(where: \.isNewline), !field.contains("\0") else { throw GmailSendingError.invalidDraft }
        return try tokens(in: field).map(mailbox)
    }

    static func tokens(in field: String) -> [String] {
        if field.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        var parts: [String] = []
        var part = ""
        var quoted = false
        var escaped = false
        var angled = false
        for character in field {
            if escaped {
                escaped = false
            } else if quoted && character == "\\" {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
            } else if !quoted {
                if character == "<" { angled = true }
                if character == ">" { angled = false }
                if !angled && (character == "," || character == ";") {
                    parts.append(part)
                    part = ""
                    continue
                }
            }
            part.append(character)
        }
        parts.append(part)
        return parts
    }

    private static func mailbox(_ part: String) throws -> String {
        guard !part.contains(where: { $0.isASCII && ($0.asciiValue ?? 32) < 32 && $0 != "\t" }) else {
            throw GmailSendingError.invalidDraft
        }
        let value = part.trimmingCharacters(in: .whitespaces)
        if isAddress(value) { return value }
        if let match = value.wholeMatch(of: named), !match.1.contains("<"), !match.1.contains(">"),
           !match.1.contains("@"), balancedQuotes(String(match.1)), isAddress(String(match.2)) { return String(match.2) }
        if let separator = value.lastIndex(where: \.isWhitespace) {
            let address = String(value[value.index(after: separator)...])
            let name = value[..<separator]
            if isAddress(address), !name.contains("@"), !name.contains("<"), !name.contains(">"), balancedQuotes(String(name)) { return address }
        }
        throw GmailSendingError.invalidDraft
    }

    private static func balancedQuotes(_ name: String) -> Bool {
        name.wholeMatch(of: #/(?:[^"\\]|"(?:[^"\\]|\\.)*")*/#) != nil
    }
}

package struct GmailReply {
    package let threadID: String
    package let messageID: String
    package let subject: String
    package let references: [String]

    static func validID(_ value: String) -> Bool {
        value.utf8.count <= 900 && value.wholeMatch(of: #/<[^\s<>@]+@[^\s<>@]+>/#) != nil
    }
}

package struct GmailMessage {
    package let from: String
    package let to: [String]
    package let cc: [String]
    package let bcc: [String]
    package let subject: String
    package let body: String

    package init(draft: EmailDraft, from: String) throws {
        self.from = from
        to = try GmailRecipients.parse(draft.toField)
        cc = try GmailRecipients.parse(draft.ccField)
        bcc = try GmailRecipients.parse(draft.bcc)
        subject = draft.subject.trimmingCharacters(in: .whitespaces)
        body = draft.body
        guard GmailRecipients.isAddress(from), !to.isEmpty, !subject.isEmpty, !subject.contains(where: \.isNewline),
              !subject.contains("\0"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GmailSendingError.invalidDraft
        }
    }

    static func baseSubject(_ subject: String) -> String {
        var value = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.lowercased().hasPrefix("re:") {
            value = value.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    package var fromHeader: String {
        #if os(macOS)
        let rawName = BrainConfig.current.userName
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawName.isEmpty && rawName.lowercased() != "user" {
            return "\(rawName) <\(from)>"
        }
        #endif
        return from
    }

    func mime(reply: GmailReply?, at date: Date) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var headers = [
            "Date: " + dateFormatter.string(from: date),
            "From: " + fromHeader,
            "To: " + Self.fold(to, prefixLength: 4, separator: ","),
            "Subject: " + Self.encodeSubject(subject),
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64"
        ]
        if !cc.isEmpty { headers.append("Cc: " + Self.fold(cc, prefixLength: 4, separator: ",")) }
        if !bcc.isEmpty { headers.append("Bcc: " + Self.fold(bcc, prefixLength: 5, separator: ",")) }
        if let reply, GmailReply.validID(reply.messageID) {
            headers.append("In-Reply-To: " + reply.messageID)
            let ids = reply.references.filter { GmailReply.validID($0) && $0 != reply.messageID } + [reply.messageID]
            headers.append("References: " + Self.fold(ids, prefixLength: 12, separator: ""))
        }
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let encoded = Data(normalized.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return headers.joined(separator: "\r\n") + "\r\n\r\n" + encoded + "\r\n"
    }

    private static func fold(_ values: [String], prefixLength: Int, separator: String) -> String {
        var output = ""
        var lineLength = prefixLength
        for (index, value) in values.enumerated() {
            if index != 0 {
                output += separator
                if lineLength + separator.count + 1 + value.utf8.count > 77 {
                    output += "\r\n "
                    lineLength = 1
                } else {
                    output += " "
                    lineLength += separator.count + 1
                }
            }
            output += value
            lineLength += value.utf8.count
        }
        return output
    }

    static func decodeSubject(_ subject: String) -> String {
        let pattern = #/(?i)=\?([^?]+)\?([BQ])\?([^?]*)\?=/#
        var result = ""
        var start = subject.startIndex
        var previousEncoded = false
        for match in subject.matches(of: pattern) {
            let data: Data?
            if match.2.lowercased() == "b" {
                data = Data(base64Encoded: String(match.3))
            } else {
                let text = match.3.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "%", with: "%25")
                    .replacingOccurrences(of: "=", with: "%")
                data = (text as NSString).removingPercentEncoding.map { Data($0.utf8) }
            }
            let gap = subject[start..<match.range.lowerBound]
            if let data, ["utf-8", "us-ascii"].contains(match.1.lowercased()),
               let word = String(data: data, encoding: .utf8) {
                if !previousEncoded || !gap.allSatisfy(\.isWhitespace) { result += gap }
                result += word
                previousEncoded = true
            } else {
                result += gap + match.0
                previousEncoded = false
            }
            start = match.range.upperBound
        }
        return result + subject[start...]
    }

    private static func encodeSubject(_ subject: String) -> String {
        var words: [String] = []
        var chunk = Data()
        for scalar in subject.unicodeScalars {
            let bytes = Data(String(scalar).utf8)
            if chunk.count + bytes.count > 42 {
                words.append("=?UTF-8?B?\(chunk.base64EncodedString())?=")
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(bytes)
        }
        words.append("=?UTF-8?B?\(chunk.base64EncodedString())?=")
        return words.joined(separator: "\r\n ")
    }
}

extension Data {
    var gmailBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
