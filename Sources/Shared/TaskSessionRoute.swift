#if os(macOS)
import AppKit

package enum TaskSessionRoute {
    case task, focus

    private static let notionSettingsURL = URL(string: "taskos-focus://settings/notion")

    package static func isNotionSettings(_ url: URL) -> Bool { url == notionSettingsURL }

    @MainActor package static func openNotionSettings(completion: @escaping (Error?) -> Void) {
        let workspace = NSWorkspace.shared
        guard let url = notionSettingsURL,
              let app = workspace.urlForApplication(withBundleIdentifier: Self.focus.bundleID) else {
            completion(TaskStoreError.unavailable)
            return
        }
        workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in completion(error) }
    }

    package static func liveIdentity(from url: URL) -> String? {
        guard url.scheme == Self.focus.scheme, url.host == "session", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        let id = String(url.path.dropFirst())
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let pid = Int32(parts[0]), pid > 0, UInt64(parts[1]) != nil,
              let microseconds = UInt64(parts[2]), microseconds < 1_000_000 else { return nil }
        return id
    }

    @MainActor package static func openLiveSession(_ id: String, completion: @escaping (Error?) -> Void) {
        let workspace = NSWorkspace.shared
        guard let url = URL(string: "\(Self.focus.scheme)://session/\(id)"), liveIdentity(from: url) == id,
              let app = workspace.urlForApplication(withBundleIdentifier: Self.focus.bundleID) else {
            completion(TaskStoreError.unavailable)
            return
        }
        workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in completion(error) }
    }

    private var scheme: String { self == .task ? "taskos" : "taskos-focus" }
    private var bundleID: String { self == .task ? "dev.taskboard.app" : "dev.taskboard.app" }

    package func id(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "task", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        return UUID(uuidString: String(url.path.dropFirst()))?.uuidString
    }

    package func open(_ id: String, in application: URL? = nil, completion: @escaping (Error?) -> Void) {
        let workspace = NSWorkspace.shared
        guard let uuid = UUID(uuidString: id), let url = URL(string: "\(scheme)://task/\(uuid.uuidString)"),
              let app = application ?? workspace.urlForApplication(withBundleIdentifier: bundleID),
              Bundle(url: app)?.bundleIdentifier == bundleID else {
            completion(TaskStoreError.unavailable)
            return
        }
        workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in completion(error) }
    }
}
#endif
