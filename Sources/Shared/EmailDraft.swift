import Foundation

package struct EmailDraft: Codable, Equatable, Sendable {
    package var to: String
    package var subject: String
    package var body: String
    package var cc = ""
    package var bcc = ""
    package var from = GmailIdentity.preferredFrom
    package var displayTo = ""
    package var displayCc = ""
    var hasCcHeader = false

    package init(to: String, subject: String, body: String, cc: String = "", bcc: String = "",
                 from: String = GmailIdentity.preferredFrom, displayTo: String = "",
                 displayCc: String = "", hasCcHeader: Bool = false) {
        self.to = to
        self.subject = subject
        self.body = body
        self.cc = cc
        self.bcc = bcc
        self.from = from
        self.displayTo = displayTo
        self.displayCc = displayCc
        self.hasCcHeader = hasCcHeader
    }

    private static let address = #/[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#
    private static let header = #/(?i)^\s*(?:\*\*)?(To|Cc|Bcc|Subject)(?:\*\*)?:\s*(?:\*\*)?\s*(.*)$/#
    private static let greeting = #/(?i)^\s*(Hi|Hey|Hello|Dear|Ciao|Oi|Hola|Bonjour|Good morning|Good afternoon|Olá|Ola|Bom dia|Boa tarde|Boa noite|Caro|Cara)\b/#
    private static let mailto = #/(?i)mailto:[^\s<>"\]]+/#
    private static let statusOnlyNote = #/(?i)^\s*(?:(?:action|status)\s*:\s*)?(?:no\s+(?:nudge|follow-?up|message|reply)\s+(?:due\s+|needed\s+)?(?:yet|now|today)?\b|wait\s+for\s+\S|hold\s+until\b|snooze\s+until\b|pause\s+until\b|defer\s+until\b|waiting\s+(?:on|for)\b|check\s+(?:on|with|the\s+thread)\b)/#

    static func startsWithHeader(_ line: String) -> Bool { line.firstMatch(of: header) != nil }

    package static func parse(_ proposed: String, linked: Bool = false, spaceParagraphs: Bool = true) -> Self? {
        let lines = proposed.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var headerRecipients: [String]?
        var subject: String?
        var displayTo = ""
        var displayCc = ""
        var hasCcHeader = false
        var bcc = ""
        var lastHeader: Int?
        var greetingIndex: Int?
        var precedingAddress: String?
        for (index, line) in lines.enumerated() {
            if lastHeader != nil && line.trimmingCharacters(in: .whitespaces).isEmpty { break }
            if line.firstMatch(of: greeting) != nil {
                greetingIndex = index
                break
            }
            if let match = line.firstMatch(of: header) {
                let value = String(match.2).trimmingCharacters(in: .whitespaces)
                if match.1.lowercased() == "to" {
                    displayTo = value
                    headerRecipients = value.matches(of: address).map { String($0.output) }
                } else if match.1.lowercased() == "cc" {
                    displayCc = value
                    hasCcHeader = true
                } else if match.1.lowercased() == "bcc" {
                    bcc = value
                } else {
                    subject = value
                }
                lastHeader = index
            } else if lastHeader != nil {
                break
            } else if precedingAddress == nil, let match = line.firstMatch(of: address) {
                precedingAddress = String(match.output)
            }
        }
        let mail = lastHeader == nil
            ? proposed.firstMatch(of: mailto).flatMap { URLComponents(string: String($0.output)) }
            : nil
        let query = mail?.queryItems ?? []
        let mailRecipients = mail?.path.split(separator: ",").compactMap { component in
            component.trimmingCharacters(in: .whitespaces).wholeMatch(of: address).map { String($0.output) }
        } ?? []
        let recipients = [headerRecipients ?? [], mailRecipients,
                          greetingIndex == nil || linked ? [] : [precedingAddress].compactMap { $0 }]
            .first { !$0.isEmpty } ?? []
        guard !recipients.isEmpty || subject != nil || mail != nil || linked else { return nil }
        let trimmedProposed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        if lastHeader == nil && greetingIndex == nil && mail == nil
            && trimmedProposed.firstMatch(of: statusOnlyNote) != nil {
            return nil
        }
        let start = lastHeader.map { $0 + 1 } ?? greetingIndex ?? (linked ? 0 : nil)
        let trailingBody = start.map { lines.dropFirst($0).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        let draftSubject = subject ?? query.first { $0.name.lowercased() == "subject" }?.value ?? ""
        let singleLineSubject = draftSubject.split(whereSeparator: \.isNewline).joined(separator: " ")
        let body = query.first { $0.name.lowercased() == "body" }?.value ?? trailingBody ?? ""
        guard !body.isEmpty || lastHeader != nil || mail != nil else { return nil }
        return Self(to: recipients.joined(separator: ","), subject: singleLineSubject,
                    body: spaceParagraphs ? spacedBody(body) : body,
                    cc: displayCc.matches(of: address).map { String($0.output) }.joined(separator: ","),
                    bcc: bcc, displayTo: displayTo, displayCc: displayCc, hasCcHeader: hasCcHeader)
    }

    private static func spacedBody(_ body: String) -> String {
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [String] = []
        for (index, line) in lines.enumerated() {
            if index > 0 && needsParagraphBreak(after: lines[index - 1], before: line) {
                result.append("")
            }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    private static func needsParagraphBreak(after previous: String, before next: String) -> Bool {
        let left = previous.trimmingCharacters(in: .whitespaces)
        let right = next.trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return false }
        let leftIsList = TaskDetailText.isListLine(left)
        let rightIsList = TaskDetailText.isListLine(right)
        if leftIsList || rightIsList { return leftIsList != rightIsList }
        let signOffs = ["thanks,", "best,", "cheers,", "regards,", "um abraço,"]
        let isShortSignOffName = right.split(separator: " ").count <= 3 && !right.contains(".") && !right.contains("!") && !right.contains("?")
        if signOffs.contains(left.lowercased()) && isShortSignOffName { return false }
        if signOffs.contains(right.lowercased()) { return true }
        if left.firstMatch(of: greeting) != nil && [",", "!", ":"].contains(left.last) { return true }
        return left.firstMatch(of: #/[.!?][”"’')]*$/#) != nil && !startsWithHeader(right)
    }

    package func withBody(_ text: String) -> Self {
        var result = self
        result.body = text
        return result
    }

    package var url: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        var recipientCharacters = CharacterSet.alphanumerics
        recipientCharacters.formUnion(CharacterSet(charactersIn: "@._+-,"))
        guard let recipient = to.addingPercentEncoding(withAllowedCharacters: recipientCharacters) else { return nil }
        components.percentEncodedPath = recipient
        components.queryItems = [.init(name: "subject", value: subject), .init(name: "body", value: body)]
        if !cc.isEmpty { components.queryItems?.insert(.init(name: "cc", value: cc), at: 0) }
        if !bcc.isEmpty { components.queryItems?.insert(.init(name: "bcc", value: bcc), at: 0) }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    package var composeURL: URL? {
        guard let to = try? GmailRecipients.parse(toField),
              let cc = try? GmailRecipients.parse(ccField),
              let bcc = try? GmailRecipients.parse(bcc) else { return nil }
        var url = URLComponents(string: "https://mail.google.com/mail/")
        url?.queryItems = [
            .init(name: "authuser", value: GmailIdentity.account), .init(name: "tf", value: "cm"),
            .init(name: "to", value: to.joined(separator: ",")), .init(name: "cc", value: cc.joined(separator: ",")),
            .init(name: "bcc", value: bcc.joined(separator: ",")),
            .init(name: "su", value: subject), .init(name: "body", value: body)
        ]
        if let query = url?.percentEncodedQuery {
            url?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
        }
        return url?.url
    }

    package var toField: String {
        get { displayTo.isEmpty ? to : displayTo }
        set { to = newValue; displayTo = "" }
    }

    package var ccField: String {
        get { displayCc.isEmpty ? cc : displayCc }
        set { cc = newValue; displayCc = "" }
    }

    /// Strips leading email envelope headers (`From:`, `To:`, `Cc:`, `Bcc:`, `Subject:`)
    /// so copied email text contains only the message body.
    package static func stripLeadingHeaders(from raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        let headerLine = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(?:From|To|Cc|Bcc|Subject)(?:\*\*)?\s*:/#
        var strippedHeader = false
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                lines.removeFirst()
                continue
            }
            if first.firstMatch(of: headerLine) != nil {
                lines.removeFirst()
                strippedHeader = true
                continue
            }
            break
        }
        if strippedHeader {
            while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeFirst()
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package var clipboardText: String {
        Self.stripLeadingHeaders(from: body)
    }

    package func prefilled(from metadata: GmailDraftMetadata, ownAddresses: [String]) -> Self {
        var result = self
        let own = Set(ownAddresses.map { $0.lowercased() })
        let sender = metadata.sender.filter { !own.contains($0.lowercased()) }
        let recipients = metadata.to.filter { !own.contains($0.lowercased()) }
        if toField.isEmpty { result.to = (sender.isEmpty ? recipients : sender).joined(separator: ", ") }
        if ccField.isEmpty && !hasCcHeader {
            let to = Set(GmailRecipients.addresses(in: result.toField).map { $0.lowercased() })
            result.cc = metadata.cc.filter { !own.contains($0.lowercased()) && !to.contains($0.lowercased()) }
                .joined(separator: ", ")
        }
        if subject.isEmpty { result.subject = "Re: " + GmailMessage.baseSubject(metadata.reply.subject) }
        return result
    }
}

package struct EmailDraftState: Codable, Equatable, Sendable {
    package var draft: EmailDraft?
    package var dismissed = false
    package var receipt: EmailDraftReceipt?

    package init(draft: EmailDraft? = nil, dismissed: Bool = false, receipt: EmailDraftReceipt? = nil) {
        self.draft = draft
        self.dismissed = dismissed
        self.receipt = receipt
    }
}

package struct EmailDraftReceipt: Codable, Equatable, Sendable {
    package let at: Date
    package let to: [String]
    package let cc: [String]
    package let bcc: [String]
    package let subject: String

    package init(at: Date, to: [String], cc: [String], bcc: [String], subject: String) {
        self.at = at
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
    }
}
