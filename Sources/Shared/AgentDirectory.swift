import Foundation

package struct AgentDefinition: Identifiable, Equatable, Sendable {
    package let id: String
    package let name: String
    package let platform: String
    package let role: String
    package var summary = ""
    package var responsibilities: [String] = []
    package var routines: [Routine] = []
    package var memory: [String] = []
    package var skills: [String] = []
    package var connectors: [String] = []
    package var recentWork: [String] = []
    package var model: String?
    package var openURL: URL?

    package struct Routine: Decodable, Equatable, Sendable {
        package let name: String
        package let schedule: String

        package init(name: String, schedule: String) {
            self.name = name
            self.schedule = schedule
        }
    }

    package init(id: String, name: String, platform: String, role: String) {
        self.id = id
        self.name = name
        self.platform = platform
        self.role = role
    }

    package func matches(platform: String, agentName: String?) -> Bool {
        guard let agentName else { return false }
        return self.platform == platform && name.caseInsensitiveCompare(agentName) == .orderedSame
    }

    static func parse(_ contents: String, filename: String, platform: String, id: String) -> Self? {
        let lines = contents.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var bodyStart = 0
        var tomlBody: String?
        let isTOML = (filename as NSString).pathExtension.lowercased() == "toml"
        let filename = (filename as NSString).deletingPathExtension
        var fields: [String: String] = [:]
        if lines.first == "---" {
            var continuation: String?
            for (index, line) in lines.enumerated().dropFirst() {
                if line == "---" {
                    bodyStart = index + 1
                    break
                }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let continuation, continuation == "tools", trimmed.hasPrefix("- ") {
                    fields[continuation, default: ""] += "," + String(trimmed.dropFirst(2))
                    continue
                }
                if line.first?.isWhitespace == true, let continuation {
                    fields[continuation, default: ""] += " " + trimmed
                    continue
                }
                continuation = nil
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<colon])
                guard ["name", "description", "tools", "model"].contains(key) else { continue }
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.hasPrefix(">") || value.hasPrefix("|") || (key == "tools" && value.isEmpty) {
                    continuation = key
                    fields[key] = ""
                } else {
                    fields[key] = unquote(value)
                }
            }
        } else if platform == "Codex", isTOML {
            for (index, line) in lines.enumerated() {
                guard index >= bodyStart else { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") { break }
                let parts = trimmed.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                if key == "developer_instructions" {
                    let delimiter = String(value.prefix(3))
                    if delimiter == "\"\"\"" || delimiter == "'''" {
                        let remainder = ([String(value.dropFirst(3))] + lines.dropFirst(index + 1))
                            .joined(separator: "\n")
                        guard let end = remainder.range(of: delimiter) else { break }
                        let body = remainder[..<end.lowerBound]
                        tomlBody = String(body)
                        bodyStart = index + body.filter { $0 == "\n" }.count + 1
                    } else {
                        tomlBody = unquote(value)
                    }
                } else if ["name", "description", "tools", "model"].contains(key) {
                    fields[key] = unquote(value)
                }
            }
        }
        let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? filename
        let description = fields["description"]?.trimmingCharacters(in: .whitespaces)
        let role = description.flatMap { $0.isEmpty ? nil : $0 } ?? "Custom \(platform) agent"
        var agent = Self(id: id, name: name, platform: platform, role: role)
        let body = isTOML ? tomlBody ?? "" : lines.dropFirst(bodyStart).joined(separator: "\n")
        let introduction = body.components(separatedBy: "\n\n")
            .map { paragraph in
                paragraph.components(separatedBy: "\n")
                    .filter { !$0.hasPrefix("#") }
                    .joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty && !$0.hasPrefix("---") }
            .prefix(2).joined(separator: "\n\n")
        agent.summary = [description, String(introduction.prefix(1600))]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        agent.skills = (fields["tools"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: ",").map { unquote($0.trimmingCharacters(in: .whitespaces)) }
        agent.model = fields["model"]
        if id.hasPrefix("/") { agent.openURL = URL(fileURLWithPath: id) }
        return agent
    }

    private static func unquote(_ value: String) -> String {
        if value.hasPrefix("\""), let data = value.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) { return decoded }
        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }
}

package enum AgentDirectory {
    private struct File: Decodable {
        struct Entry: Decodable {
            let name: String
            let id: String?
            let platform: String?
            let role: String?
            let summary: String?
            let responsibilities: [String]?
            let routines: [AgentDefinition.Routine]?
            let memory: [String]?
            let skills: [String]?
            let connectors: [String]?
            let recentWork: [String]?
            let chatUrl: String?
        }
        let agents: [Entry]
    }

    package static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentDefinition] {
        var result: [AgentDefinition] = []
        let grok = home.appendingPathComponent(".config/taskos/agents.json")
        if let data = try? Data(contentsOf: grok), let list = try? JSONDecoder().decode(File.self, from: data) {
            result += list.agents.enumerated().map { index, item in
                var agent = AgentDefinition(id: item.id ?? "registry-\(index)", name: item.name,
                                            platform: item.platform ?? "TaskBoard Brain", role: item.role ?? "")
                agent.summary = item.summary ?? ""
                agent.responsibilities = item.responsibilities ?? []
                agent.routines = item.routines ?? []
                agent.memory = item.memory ?? []
                agent.skills = item.skills ?? []
                agent.connectors = item.connectors ?? []
                agent.recentWork = item.recentWork ?? []
                agent.openURL = item.chatUrl.flatMap(Self.agentURL)
                return agent
            }
        }
        let folders = [(".claude/agents", "Claude"), (".codex/agents", "Codex"), (".codex/prompts", "Codex")]
        for (folder, platform) in folders {
            let directory = home.appendingPathComponent(folder)
            let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            for file in files {
                let extensions = platform == "Claude" ? ["md"] : ["md", "toml"]
                guard extensions.contains(file.pathExtension.lowercased()),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let content = try? String(contentsOf: file, encoding: .utf8),
                      let agent = AgentDefinition.parse(content, filename: file.lastPathComponent,
                                                        platform: platform, id: file.path)
                else { continue }
                result.append(agent)
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func agentURL(_ raw: String) -> URL? {
        if let web = TodoItem.webURL(raw) { return web }
        guard let url = URL(string: raw),
              url.user == nil, url.password == nil,
              url.scheme?.lowercased() == "brainagent",
              url.host?.lowercased() == "app" else { return nil }
        return url
    }
}
