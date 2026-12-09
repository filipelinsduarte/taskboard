import Foundation

package struct TodoFile: Sendable {
    package let url: URL

    package init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        url = home.appendingPathComponent(".config/menubar-widget/todos.json")
    }

    package func read() throws -> [TodoItem] {
        try records(from: readData()).map(\.item)
    }

    package func readTolerant() -> [TodoItem] {
        guard let data = try? readData(),
              let entries = try? JSONDecoder().decode([TolerantEntry].self, from: data) else { return [] }
        return entries.compactMap(\.item)
    }

    package func update(_ change: (inout [TodoItem]) throws -> Void) throws -> [TodoItem] {
        let originalData = try readData()
        let original = try records(from: originalData)
        let byID = Dictionary(uniqueKeysWithValues: original.map { ($0.item.id, $0) })
        var items = original.map(\.item)
        try change(&items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }

        let output = try items.indices.map { index in
            let prior = items[index].fileIdentity.flatMap { byID[$0] }
            var record = prior?.raw ?? [:]
            let encoded = try dictionary(items[index], encoder: encoder)
            let previous = try prior.map { try dictionary($0.item, encoder: encoder) } ?? [:]
            for key in Set(previous.keys).union(encoded.keys) {
                let old = previous[key] as? NSObject
                let new = encoded[key] as? NSObject
                if old != new { record[key] = encoded[key] }
            }
            if prior == nil || encoded as NSDictionary != previous as NSDictionary {
                if items[index].persistentID == nil || items[index].duplicateIndex > 0 {
                    items[index].persistentID = UUID().uuidString
                    items[index].duplicateIndex = 0
                    record["id"] = items[index].persistentID
                }
                record["status"] = items[index].status.rawValue
            }
            return record
        }

        let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard try readData() == originalData else { throw CocoaError(.fileWriteFileExists) }
        try data.write(to: url, options: .atomic)
        return try records(from: data).map(\.item)
    }

    private struct TolerantEntry: Decodable {
        let item: TodoItem?
        init(from decoder: Decoder) { item = try? TodoItem(from: decoder) }
    }

    private func readData() throws -> Data {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Data("[]".utf8) }
    }

    private func records(from data: Data) throws -> [(item: TodoItem, raw: [String: Any])] {
        let items = try JSONDecoder().decode([TodoItem].self, from: data)
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var seen: Set<String> = []
        return zip(items, raw).map { item, fields in
            var unique = item
            while !seen.insert(unique.id).inserted { unique.duplicateIndex += 1 }
            unique.fileIdentity = unique.id
            return (unique, fields)
        }
    }

    private func dictionary(_ item: TodoItem, encoder: JSONEncoder) throws -> [String: Any] {
        guard let fields = try JSONSerialization.jsonObject(with: encoder.encode(item)) as? [String: Any] else {
            throw CocoaError(.fileWriteUnknown)
        }
        return fields
    }
}
