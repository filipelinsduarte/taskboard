#if os(macOS)
import AppKit
import CryptoKit
import Shared
import SwiftUI

// MARK: - DiceBear Thumbs Agent Avatars (https://www.dicebear.com/styles/thumbs/)

@MainActor
final class V2AgentAvatarStore: ObservableObject {
    static let shared = V2AgentAvatarStore()

    @Published private(set) var revision: Int = 0
    private let imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()
    private var inFlight: Set<String> = []
    private let cacheDir: URL
    private nonisolated static let nonAlnumRegex = #/[^a-z0-9]+/#

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        cacheDir = caches
            .appendingPathComponent("dev.taskboard.preview", isDirectory: true)
            .appendingPathComponent("dicebear-thumbs-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    nonisolated static func canonicalSeed(for rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "chief-of-staff" }
        let lower = trimmed.lowercased()
        if lower.contains("chief") { return "chief-of-staff" }
        if lower.contains("gemini") { return "gemini-assistant" }
        if lower.contains("inbox") { return "inbox-assistant" }
        if lower.contains("claude") && !lower.contains("-") && lower.count <= 14 { return "claude-agent" }
        let normalized = lower
            .replacing(nonAlnumRegex, with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return normalized.isEmpty ? "agent" : normalized
    }

    private nonisolated func diskURL(for seed: String) -> URL {
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hashHex = digest.prefix(10).map { String(format: "%02x", $0) }.joined()
        let safePrefix = String(seed.prefix(28))
        return cacheDir.appendingPathComponent("\(safePrefix)-\(hashHex).png")
    }

    /// Pure in-memory lookup safe to call inside SwiftUI `body` (zero disk I/O, zero state mutations).
    func image(for rawName: String) -> NSImage? {
        let _ = revision
        let seed = Self.canonicalSeed(for: rawName)
        return imageCache.object(forKey: seed as NSString)
    }

    func loadIfNeeded(for rawName: String) {
        let seed = Self.canonicalSeed(for: rawName)
        if imageCache.object(forKey: seed as NSString) != nil || inFlight.contains(seed) { return }

        let fileURL = diskURL(for: seed)
        inFlight.insert(seed)
        Task.detached(priority: .utility) { [fileURL, seed] in
            // 1. Check disk cache off main thread first
            if let diskData = try? Data(contentsOf: fileURL),
               let loaded = NSImage(data: diskData) {
                await MainActor.run {
                    let store = V2AgentAvatarStore.shared
                    store.imageCache.setObject(loaded, forKey: seed as NSString)
                    store.inFlight.remove(seed)
                    store.revision += 1
                }
                return
            }

            // 2. Fetch from DiceBear CDN if not cached locally
            var comps = URLComponents(string: "https://api.dicebear.com/9.x/thumbs/png")
            comps?.queryItems = [
                URLQueryItem(name: "seed", value: seed),
                URLQueryItem(name: "size", value: "128"),
                URLQueryItem(name: "radius", value: "50")
            ]
            guard let url = comps?.url else {
                await MainActor.run {
                    _ = V2AgentAvatarStore.shared.inFlight.remove(seed)
                }
                return
            }

            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.cachePolicy = .returnCacheDataElseLoad
            let fetchedData: Data? = try? await URLSession.shared.data(for: req).0
            if let data = fetchedData, data.count > 200, let img = NSImage(data: data) {
                try? data.write(to: fileURL, options: .atomic)
                await MainActor.run {
                    let store = V2AgentAvatarStore.shared
                    store.imageCache.setObject(img, forKey: seed as NSString)
                    store.inFlight.remove(seed)
                    store.revision += 1
                }
            } else {
                await MainActor.run {
                    _ = V2AgentAvatarStore.shared.inFlight.remove(seed)
                }
            }
        }
    }
}

/// Consistent circular DiceBear Thumbs avatar for every agent across TaskBoard Preview.
struct V2AgentAvatarView: View {
    let agentName: String
    var size: CGFloat = 26
    var showBorder: Bool = true

    @ObservedObject private var store = V2AgentAvatarStore.shared

    private var seed: String {
        V2AgentAvatarStore.canonicalSeed(for: agentName)
    }

    private var initial: String {
        let cleaned = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ch = cleaned.first else { return "A" }
        return String(ch).uppercased()
    }

    var body: some View {
        let nsImage = store.image(for: agentName)
        ZStack {
            if let nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Circle()
                    .fill(V2Theme.surface)
                Text(initial)
                    .font(.system(size: max(9, size * 0.42), weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(showBorder ? V2Theme.border : Color.clear, lineWidth: showBorder ? 1 : 0)
        )
        .onAppear {
            store.loadIfNeeded(for: agentName)
        }
        .onChange(of: seed) { _, _ in
            store.loadIfNeeded(for: agentName)
        }
    }
}

// MARK: - AI Model Favicon vs Agent DiceBear Thumbs Avatar

/// Shows the official model favicon (Gemini, Claude / Claude Code, Codex / OpenAI, Grok)
/// when a chat turn or indicator is from an AI model, and falls back to the agent's
/// DiceBear Thumbs portrait for custom agents (Chief of Staff, Inbox Assistant, etc.).
struct V2ChatSpeakerAvatarView: View {
    let speakerName: String
    var modelHint: String? = nil
    var size: CGFloat = 24

    static func detectedModelIcon(speakerName: String, modelHint: String? = nil) -> SourceIcon? {
        let primary = speakerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hint = (modelHint ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Explicit AI model names take priority on speakerName
        if let direct = matchModel(in: primary) {
            return direct
        }
        // If speaker is a custom agent like "Chief of Staff", keep their DiceBear Thumbs portrait
        // unless caller explicitly passed a pure model speaker name.
        if primary.isEmpty || primary == "assistant" || primary == "ai" || primary == "model" {
            return matchModel(in: hint)
        }
        return nil
    }

    private static func matchModel(in text: String) -> SourceIcon? {
        guard !text.isEmpty else { return nil }
        if text.contains("gemini") || text.contains("antigravity") || text == "agy" {
            return .gemini
        }
        if text.contains("claude") || text.contains("anthropic") || text.contains("opus") || text.contains("sonnet") || text.contains("haiku") {
            return .claude
        }
        if text.contains("codex") || text.contains("openai") || text.contains("chatgpt") || text.contains("gpt-") || text == "gpt" {
            return .codex
        }
        if text == "grok" || text.hasPrefix("grok ") || text.contains("grok-4") || text.contains("grok 4") {
            return .grok
        }
        return nil
    }

    var body: some View {
        if let modelIcon = Self.detectedModelIcon(speakerName: speakerName, modelHint: modelHint) {
            ZStack {
                Circle()
                    .fill(V2Theme.surface)
                V2SourceIconView(modelIcon, size: max(12, size * 0.68))
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(V2Theme.border, lineWidth: 1))
        } else {
            V2AgentAvatarView(agentName: speakerName, size: size)
        }
    }
}

// MARK: - Shared Agent Roster & Interactive Chat Tag Pickers (@Agent, Task, Client)

struct V2AgentPickerOption: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
    let rawName: String
    let platform: String
    let roleLabel: String
    let model: String?

    var mentionToken: String {
        "@\(displayName)"
    }
}

@MainActor
final class V2SharedAgentRoster: ObservableObject {
    static let shared = V2SharedAgentRoster()

    @Published private(set) var options: [V2AgentPickerOption] = []
    private var loaded = false
    private var loading = false

    private init() {}

    func loadIfNeeded() {
        guard !loaded, !loading else { return }
        loading = true
        Task {
            let fetched: [V2AgentPickerOption] = await Task.detached(priority: .userInitiated) {
                let defs = AgentDirectory.load()
                var seen = Set<String>()
                var out: [V2AgentPickerOption] = []
                for def in defs {
                    let entry = V2AgentsModel.classify(def)
                    let key = entry.displayName.lowercased()
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)
                    out.append(
                        V2AgentPickerOption(
                            id: entry.id,
                            displayName: entry.displayName,
                            rawName: entry.rawName,
                            platform: entry.platform,
                            roleLabel: entry.roleCategory.label,
                            model: entry.model
                        )
                    )
                }
                return out.sorted { lhs, rhs in
                    let lChief = lhs.displayName.lowercased().contains("chief")
                    let rChief = rhs.displayName.lowercased().contains("chief")
                    if lChief != rChief { return lChief }
                    return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
                }
            }.value
            self.options = fetched
            self.loaded = true
            self.loading = false
        }
    }
}

struct V2AgentPickerPopover: View {
    let selectedAgent: V2AgentPickerOption?
    var allowAutoOption: Bool = true
    let onSelect: (V2AgentPickerOption?) -> Void

    @ObservedObject private var roster = V2SharedAgentRoster.shared
    @State private var query = ""

    private var filtered: [V2AgentPickerOption] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return roster.options }
        return roster.options.filter {
            $0.displayName.lowercased().contains(q)
                || $0.rawName.lowercased().contains(q)
                || $0.roleLabel.lowercased().contains(q)
                || $0.platform.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyimmglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                TextField("Filter agents…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(V2Theme.textPrimary)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if allowAutoOption {
                        Button {
                            onSelect(nil)
                        } label: {
                            HStack(spacing: 9) {
                                V2AgentAvatarView(agentName: "Chief of Staff", size: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Auto (Chief of Staff picks)")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Text("Route automatically to best specialist")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                                Spacer(minLength: 6)
                                if selectedAgent == nil {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(V2Theme.focusBlue)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Rectangle().fill(V2Theme.borderSubtle).frame(height: 1).padding(.vertical, 3)
                    }

                    if filtered.isEmpty {
                        Text(roster.options.isEmpty ? "Loading agents…" : "No matching agents")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 16)
                    } else {
                        ForEach(filtered) { agent in
                            let isSelected = selectedAgent?.id == agent.id
                            Button {
                                onSelect(agent)
                            } label: {
                                HStack(spacing: 9) {
                                    V2AgentAvatarView(
                                        agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                                        size: 24
                                    )
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(agent.displayName)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineLimit(1)
                                        Text("\(agent.roleLabel) · \(agent.platform)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(V2Theme.textTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(V2Theme.focusBlue)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isSelected ? V2Theme.focusBlue.opacity(0.45) : Color.clear, lineWidth: 1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 290)
        .background(V2Theme.surface)
        .onAppear {
            roster.loadIfNeeded()
        }
    }
}

enum V2ContextPickerTab: String, CaseIterable, Identifiable {
    case tasks
    case clients

    var id: String { rawValue }
    var label: String {
        switch self {
        case .tasks: return "Tasks"
        case .clients: return "Clients"
        }
    }
}

struct V2TaggedTaskRef: Equatable, Identifiable {
    let id: String
    let pageID: String?
    let title: String
    let client: String?
}

struct V2ContextPickerPopover: View {
    let model: V2Model
    let selectedTaskID: String?
    let selectedClient: String?
    var excludeTaskID: String? = nil
    let onSelectTask: (V2TaggedTaskRef) -> Void
    let onSelectClient: (String) -> Void

    @State private var tab: V2ContextPickerTab = .tasks
    @State private var query = ""

    private var openTasks: [TodoItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = model.items.filter { item in
            if item.id == excludeTaskID { return false }
            return item.status != .archived
        }
        let filtered: [TodoItem] = q.isEmpty ? base : base.filter { item in
            item.title.lowercased().contains(q)
                || (item.client?.lowercased().contains(q) ?? false)
                || (model.person(for: item)?.lowercased().contains(q) ?? false)
        }
        return Array(filtered.prefix(40))
    }

    private var clientCounts: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in model.items where item.status != .archived {
            let raw = (item.client ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            counts[raw, default: 0] += 1
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return counts
            .map { (name: $0.key, count: $0.value) }
            .filter { q.isEmpty || $0.name.lowercased().contains(q) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyimmglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                TextField(tab == .tasks ? "Search tasks…" : "Search clients…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(V2Theme.textPrimary)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            HStack(spacing: 14) {
                ForEach(V2ContextPickerTab.allCases) { item in
                    let active = tab == item
                    Button {
                        withAnimation(V2Theme.snappy) { tab = item }
                    } label: {
                        VStack(spacing: 4) {
                            Text(item.label)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? V2Theme.textPrimary : V2Theme.textSecondary)
                            Rectangle()
                                .fill(active ? V2Theme.textPrimary : Color.clear)
                                .frame(height: 1.5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    switch tab {
                    case .tasks:
                        if openTasks.isEmpty {
                            Text("No matching tasks")
                                .font(V2Theme.meta)
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 16)
                        } else {
                            ForEach(openTasks) { task in
                                let isSelected = selectedTaskID == task.id
                                Button {
                                    onSelectTask(
                                        V2TaggedTaskRef(
                                            id: task.id,
                                            pageID: model.notionPageID(for: task),
                                            title: V2PlainText.humanize(task.title),
                                            client: task.client
                                        )
                                    )
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(V2Theme.statusColor(task.status))
                                            .frame(width: 6.5, height: 6.5)
                                            .padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(V2PlainText.humanize(task.title))
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            HStack(spacing: 5) {
                                                if let client = task.client, !client.isEmpty {
                                                    Text(client)
                                                        .font(.system(size: 10.5, weight: .semibold))
                                                        .foregroundStyle(V2Theme.textSecondary)
                                                }
                                                Text(V2Theme.statusShortLabel(task.status))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(V2Theme.textTertiary)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(V2Theme.focusBlue)
                                                .padding(.top, 2)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(isSelected ? V2Theme.focusBlue.opacity(0.45) : Color.clear, lineWidth: 1)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .clients:
                        if clientCounts.isEmpty {
                            Text("No matching clients")
                                .font(V2Theme.meta)
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 16)
                        } else {
                            ForEach(clientCounts, id: \.name) { row in
                                let isSelected = selectedClient?.caseInsensitiveCompare(row.name) == .orderedSame
                                Button {
                                    onSelectClient(row.name)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "building.2")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(V2Theme.textSecondary)
                                        Text(row.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 6)
                                        Text("\(row.count) \(row.count == 1 ? "task" : "tasks")")
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(V2Theme.textTertiary)
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(V2Theme.focusBlue)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(isSelected ? V2Theme.focusBlue.opacity(0.45) : Color.clear, lineWidth: 1)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 316)
        .background(V2Theme.surface)
    }
}

/// Clean white hairline tag strip rendered directly above a chat composer for tagged @Agent, Task, or Client.
struct V2ChatContextTagsBar: View {
    let taggedAgent: V2AgentPickerOption?
    let taggedTaskTitle: String?
    let taggedClient: String?
    let onClearAgent: () -> Void
    let onClearTask: () -> Void
    let onClearClient: () -> Void

    var hasAny: Bool {
        taggedAgent != nil || taggedTaskTitle != nil || taggedClient != nil
    }

    var body: some View {
        if hasAny {
            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                if let agent = taggedAgent {
                    HStack(spacing: 5) {
                        V2AgentAvatarView(
                            agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                            size: 15
                        )
                        Text("@\(agent.displayName)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.focusBlue)
                            .lineLimit(1)
                        Button(action: onClearAgent) {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.4), lineWidth: 1))
                }

                if let taskTitle = taggedTaskTitle, !taskTitle.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                        Text(taskTitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: 210, alignment: .leading)
                        Button(action: onClearTask) {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                }

                if let client = taggedClient, !client.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "building.2")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                        Text(client)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                        Button(action: onClearClient) {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                }
            }
        }
    }
}

// MARK: - Rich Structured Chat Message Parser & Renderer

struct V2CopyableDraftSnippet: Equatable, Identifiable {
    let id: String
    let kindLabel: String
    let systemImage: String
    let toLine: String?
    let subject: String?
    let body: String

    var clipboardText: String {
        EmailDraft.stripLeadingHeaders(from: body)
    }
}

enum V2ChatBlock: Equatable {
    case heading(String)
    case paragraph(String)
    case bullets([String])
    case numbered([V2ChatNumberedItem])
    case callout(String)
    case code(language: String?, content: String)
}

struct V2ChatNumberedItem: Equatable {
    let number: String
    let text: String
}

struct V2ParsedChatTurn {
    let blocks: [V2ChatBlock]
    let footer: String?
}

enum V2ChatContentParser {
    /// Extracts an explicit interactive draft (Email/Slack) via `V2GeminiChatService.extractInlineDraft` first,
    /// then falls back to detecting natural unmarked email/reply drafts so users get a 1-click copyable card
    /// right inside the chat message.
    nonisolated static func extractChatContent(
        from rawText: String,
        entryID: String
    ) -> (prose: String, interactiveDraft: V2InlineChatDraft?, snippetDraft: V2CopyableDraftSnippet?) {
        let base = V2GeminiChatService.extractInlineDraft(from: rawText)
        if base.draft != nil {
            return (base.prose, base.draft, nil)
        }

        let trimmed = rawText.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil, nil) }

        // 1. Detect natural email draft block: optional To: + Subject: followed by greeting/body
        if let subjectMatch = trimmed.firstMatch(of: #/(?im)^(?:\*\*)?(?:to|recipient)\s*:\s*(?:\*\*)?([^\n]+)\n(?:\*\*)?subject\s*:\s*(?:\*\*)?([^\n]+)\n+([\s\S]{25,})$/#) {
            let before = String(trimmed[..<subjectMatch.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let toVal = String(subjectMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let subjVal = String(subjectMatch.2).trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyAndTail = splitTrailingCommentary(from: String(subjectMatch.3))
            if bodyAndTail.body.count >= 20 {
                let prose = combineProse(before: before, after: bodyAndTail.trailing)
                let snippet = V2CopyableDraftSnippet(
                    id: "\(entryID)-email-snippet",
                    kindLabel: "Email draft",
                    systemImage: "envelope",
                    toLine: toVal.isEmpty ? nil : toVal,
                    subject: subjVal.isEmpty ? nil : subjVal,
                    body: bodyAndTail.body
                )
                return (prose, nil, snippet)
            }
        } else if let subjectMatch = trimmed.firstMatch(of: #/(?im)^(?:\*\*)?subject\s*:\s*(?:\*\*)?([^\n]+)\n+([\s\S]{25,})$/#) {
            let before = String(trimmed[..<subjectMatch.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let subjVal = String(subjectMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyAndTail = splitTrailingCommentary(from: String(subjectMatch.2))
            if bodyAndTail.body.count >= 20 {
                let prose = combineProse(before: before, after: bodyAndTail.trailing)
                let snippet = V2CopyableDraftSnippet(
                    id: "\(entryID)-subj-snippet",
                    kindLabel: "Email draft",
                    systemImage: "envelope",
                    toLine: nil,
                    subject: subjVal.isEmpty ? nil : subjVal,
                    body: bodyAndTail.body
                )
                return (prose, nil, snippet)
            }
        }

        // 2. Detect explicit draft/reply intro followed by quoted or multiline message text
        if let introMatch = trimmed.firstMatch(of: #/(?im)^([^\n]*(?:here(?:'s| is)\s+(?:a|the)\s+(?:updated\s+|revised\s+|short\s+|suggested\s+)?(?:draft|reply|message|email|slack)|suggested\s+(?:draft|reply|message)|draft\s+(?:reply|message|email|slack))\s*:?\s*)\n+([\s\S]{25,})$/#) {
            let before = String(trimmed[..<introMatch.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let introLine = String(introMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawRemainder = String(introMatch.2).trimmingCharacters(in: .whitespacesAndNewlines)

            // Unwrap blockquote or fenced block if present
            let cleanedRemainder: String = {
                if rawRemainder.hasPrefix("```") {
                    let lines = rawRemainder.components(separatedBy: "\n")
                    if lines.count >= 3, let closeIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) {
                        return lines[1..<closeIdx].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                let lines = rawRemainder.components(separatedBy: "\n")
                let quoteLines = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
                if quoteLines.count >= 2 && quoteLines.count * 2 >= lines.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count {
                    return lines.map { line in
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if t.hasPrefix("> ") { return String(t.dropFirst(2)) }
                        if t.hasPrefix(">") { return String(t.dropFirst(1)).trimmingCharacters(in: .whitespaces) }
                        return line
                    }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return rawRemainder
            }()

            let bodyAndTail = splitTrailingCommentary(from: cleanedRemainder)
            let strippedBody = bodyAndTail.body
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines))
            if strippedBody.count >= 20 {
                let isSlack = introLine.lowercased().contains("slack")
                let isEmail = introLine.lowercased().contains("email")
                let prose = combineProse(before: [before, introLine].filter { !$0.isEmpty }.joined(separator: "\n\n"), after: bodyAndTail.trailing)
                let snippet = V2CopyableDraftSnippet(
                    id: "\(entryID)-reply-snippet",
                    kindLabel: isSlack ? "Slack draft" : (isEmail ? "Email draft" : "Suggested draft"),
                    systemImage: isSlack ? "bubble.left" : (isEmail ? "envelope" : "doc.text"),
                    toLine: nil,
                    subject: nil,
                    body: strippedBody
                )
                return (prose, nil, snippet)
            }
        }

        return (base.prose, nil, nil)
    }

    private nonisolated static func splitTrailingCommentary(from raw: String) -> (body: String, trailing: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraphs = trimmed.components(separatedBy: "\n\n")
        guard paragraphs.count >= 2 else { return (trimmed, "") }
        let last = paragraphs.last!.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = last.lowercased()
        let isMetaTail = lower.hasPrefix("let me know if you want")
            || lower.hasPrefix("want me to")
            || lower.hasPrefix("would you like me to")
            || lower.hasPrefix("happy to tweak")
            || lower.hasPrefix("please review")
            || lower.hasPrefix("i can also")
        if isMetaTail && last.count < 240 {
            return (paragraphs.dropLast().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines), last)
        }
        return (trimmed, "")
    }

    private nonisolated static func combineProse(before: String, after: String) -> String {
        [before, after]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// Parses agent prose into structured visual blocks with generous breathing room between paragraphs,
    /// headings, bullets, numbered steps, proactive ideas, and code snippets.
    nonisolated static func parseBlocks(_ raw: String, agentName: String) -> V2ParsedChatTurn {
        var text = V2PlainText.humanize(raw, agentName: agentName)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return V2ParsedChatTurn(blocks: [], footer: nil) }

        var blocks: [V2ChatBlock] = []
        var footer: String? = nil

        // Clean noisy agent prefix like "Done (Claude Opus ...). Here is what I completed:"
        if let m = text.firstMatch(of: #/(?i)^(?:done|completed)\s*(?:\([^)]*(?:\([^)]*\)[^)]*)?\))?\.?\s*(?:here\s+is\s+what\s+i\s+completed\s*:?\s*)?/#) {
            blocks.append(.heading("Ready for your review"))
            text = String(text[m.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let m = text.firstMatch(of: #/(?i)^finished\s+and\s+ready\s+for\s+review\.?\s*/#) {
            blocks.append(.heading("Ready for your review"))
            text = String(text[m.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Extract standard closing CTA into a quiet muted footer
        let footerPatterns = [
            #/(?i)\s*please\s+review\s+and\s+send\s+below\s+whenever\s+you\s+are\s+ready\.?\s*$/#,
            #/(?i)\s*your\s+(?:preview\s+and\s+ready-to-send\s+draft|interactive\s+preview|ready-to-send\s+draft|everything)\s+(?:are|is)\s+(?:ready\s+to\s+open\s+)?above\.?\s*$/#,
            #/(?i)\s*everything\s+is\s+ready\s+for\s+your\s+review\s+above\.?\s*$/#
        ]
        for pat in footerPatterns {
            if let m = text.firstMatch(of: pat) {
                let matched = String(m.0).trimmingCharacters(in: .whitespacesAndNewlines)
                footer = matched.lowercased().contains("send below")
                    ? "Preview and draft are ready in the Action and Work tabs."
                    : matched
                text = String(text[..<m.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Normalize Notion-flattened inline bullets ("... . - Item 1 - Item 2") into newline bullets
        if !text.contains("```") && (text.contains(" - ") || text.contains(" • ")) {
            text = text
                .replacingOccurrences(of: #"(?<=[.!?:"”])\s+[-•]\s+"#, with: "\n- ", options: .regularExpression)
        }

        // Split fenced code blocks first so their formatting is preserved verbatim
        let lines = text.components(separatedBy: "\n")
        var idx = 0
        var pendingParagraphLines: [String] = []
        var pendingBullets: [String] = []
        var pendingNumbered: [V2ChatNumberedItem] = []

        func flushParagraph() {
            let joined = pendingParagraphLines
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            pendingParagraphLines.removeAll()
            guard !joined.isEmpty else { return }

            let lower = joined.lowercased()
            if lower.hasPrefix("proactive idea") || lower.hasPrefix("proactive suggestion") {
                blocks.append(.callout(joined))
            } else {
                blocks.append(.paragraph(joined))
            }
        }

        func flushBullets() {
            guard !pendingBullets.isEmpty else { return }
            blocks.append(.bullets(pendingBullets))
            pendingBullets.removeAll()
        }

        func flushNumbered() {
            guard !pendingNumbered.isEmpty else { return }
            blocks.append(.numbered(pendingNumbered))
            pendingNumbered.removeAll()
        }

        func flushAll() {
            flushParagraph()
            flushBullets()
            flushNumbered()
        }

        while idx < lines.count {
            let rawLine = lines[idx]
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            // Fenced code block
            if line.hasPrefix("```") {
                flushAll()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1
                        break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                let codeContent = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !codeContent.isEmpty {
                    blocks.append(.code(language: lang.isEmpty ? nil : lang, content: codeContent))
                }
                continue
            }

            // Blank line separates paragraphs & groups
            if line.isEmpty {
                flushAll()
                idx += 1
                continue
            }

            // Markdown heading (# / ## / ###) or standalone bold section title (**Next steps:**)
            if let headingMatch = line.firstMatch(of: #/^#{1,4}\s+(.+)$/#) {
                flushAll()
                blocks.append(.heading(String(headingMatch.1).trimmingCharacters(in: .whitespaces)))
                idx += 1
                continue
            }
            if line.count <= 68,
               let boldHeader = line.firstMatch(of: #/^\*\*([^*]{2,60}:?)\*\*:?$/#) {
                flushAll()
                blocks.append(.heading(String(boldHeader.1).trimmingCharacters(in: .whitespaces)))
                idx += 1
                continue
            }

            // Bullet item (- / • / *)
            if let bulletMatch = line.firstMatch(of: #/^(?:[-•*]|\u{2022})\s+(.+)$/#) {
                flushParagraph()
                flushNumbered()
                let itemText = String(bulletMatch.1).trimmingCharacters(in: .whitespaces)
                let lower = itemText.lowercased()
                if lower.hasPrefix("proactive idea") || lower.hasPrefix("proactive suggestion") {
                    flushBullets()
                    blocks.append(.callout(itemText))
                } else {
                    pendingBullets.append(itemText)
                }
                idx += 1
                continue
            }

            // Numbered list item (1. / 2) )
            if let numMatch = line.firstMatch(of: #/^(\d{1,2})[.)]\s+(.+)$/#) {
                flushParagraph()
                flushBullets()
                pendingNumbered.append(
                    V2ChatNumberedItem(
                        number: String(numMatch.1),
                        text: String(numMatch.2).trimmingCharacters(in: .whitespaces)
                    )
                )
                idx += 1
                continue
            }

            // Standalone short label line ending in ":" (e.g., "What changed:")
            if line.hasSuffix(":"), line.count <= 56, !line.contains(". "), pendingParagraphLines.isEmpty {
                flushAll()
                blocks.append(.heading(String(line.dropLast()).trimmingCharacters(in: .whitespaces)))
                idx += 1
                continue
            }

            // Normal prose line
            flushBullets()
            flushNumbered()
            pendingParagraphLines.append(line)
            idx += 1
        }
        flushAll()

        return V2ParsedChatTurn(blocks: blocks, footer: footer)
    }
}

/// Renders structured agent prose cleanly with real Markdown tables, headings, nested bullets,
/// numbered lists, callouts, quotes, safe links, and copyable code blocks via `V2RichMarkdownView`.
struct V2StructuredChatBody: View {
    let rawProse: String
    let agentName: String
    var compact: Bool = false

    private var cleanedProseAndFooter: (heading: String?, markdown: String, footer: String?) {
        var text = rawProse
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (nil, "", nil) }

        var heading: String? = nil
        var footer: String? = nil

        if let m = text.firstMatch(of: #/(?i)^(?:done|completed)\s*(?:\([^)]*(?:\([^)]*\)[^)]*)?\))?\.?\s*(?:here\s+is\s+what\s+i\s+completed\s*:?\s*)?/#) {
            heading = "Ready for your review"
            text = String(text[m.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let m = text.firstMatch(of: #/(?i)^finished\s+and\s+ready\s+for\s+review\.?\s*/#) {
            heading = "Ready for your review"
            text = String(text[m.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let footerPatterns = [
            #/(?i)\s*please\s+review\s+and\s+send\s+below\s+whenever\s+you\s+are\s+ready\.?\s*$/#,
            #/(?i)\s*your\s+(?:preview\s+and\s+ready-to-send\s+draft|interactive\s+preview|ready-to-send\s+draft|everything)\s+(?:are|is)\s+(?:ready\s+to\s+open\s+)?above\.?\s*$/#,
            #/(?i)\s*everything\s+is\s+ready\s+for\s+your\s+review\s+above\.?\s*$/#
        ]
        for pat in footerPatterns {
            if let m = text.firstMatch(of: pat) {
                let matched = String(m.0).trimmingCharacters(in: .whitespacesAndNewlines)
                footer = matched.lowercased().contains("send below")
                    ? "Preview and draft are ready in the Action and Work tabs."
                    : matched
                text = String(text[..<m.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Preserve pipe tables untouched; only expand Notion-flattened inline bullets when no table is present
        let hasPipeTable = text.contains("\n|") || text.hasPrefix("|") || text.contains("---|---") || text.contains("| ---")
        if !hasPipeTable && !text.contains("```") && (text.contains(" - ") || text.contains(" • ")) {
            text = text.replacingOccurrences(
                of: #"(?<=[.!?:"”])\s+[-•]\s+"#,
                with: "\n- ",
                options: .regularExpression
            )
        }

        return (heading, text, footer)
    }

    var body: some View {
        let parsed = cleanedProseAndFooter
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if let heading = parsed.heading, !heading.isEmpty {
                Text(heading)
                    .font(.system(size: compact ? 13 : 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
            }

            if !parsed.markdown.isEmpty {
                V2RichMarkdownView(
                    rawMarkdown: parsed.markdown,
                    agentName: agentName,
                    compact: compact
                )
            }

            if let footer = parsed.footer, !footer.isEmpty {
                Text(footer)
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .textSelection(.enabled)
    }
}

/// Embedded pure-white draft card rendered directly inside a chat message with prominent 1-click Copy.
struct V2CopyableDraftSnippetCard: View {
    let snippet: V2CopyableDraftSnippet
    var onCopied: ((String) -> Void)? = nil

    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: snippet.systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                Text(snippet.kindLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet.clipboardText, forType: .string)
                    didCopy = true
                    onCopied?("Copied \(snippet.kindLabel.lowercased())")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        didCopy = false
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(didCopy ? "Copied" : "Copy draft")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(didCopy ? V2Theme.doneGreen : V2Theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(didCopy ? V2Theme.doneGreen.opacity(0.4) : V2Theme.borderStrong, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8.5)

            if snippet.toLine != nil || snippet.subject != nil {
                Rectangle().fill(V2Theme.border).frame(height: 1)
                VStack(alignment: .leading, spacing: 4) {
                    if let toLine = snippet.toLine, !toLine.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("To")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textTertiary)
                                .frame(width: 44, alignment: .leading)
                            Text(toLine)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(V2Theme.textPrimary)
                                .textSelection(.enabled)
                        }
                    }
                    if let subject = snippet.subject, !subject.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Subject")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textTertiary)
                                .frame(width: 44, alignment: .leading)
                            Text(subject)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(V2Theme.textPrimary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            Text(snippet.body)
                .font(.system(size: 13))
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(4.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
        )
    }
}
#endif
