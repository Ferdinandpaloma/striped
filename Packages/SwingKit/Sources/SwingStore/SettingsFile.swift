import Foundation
import SwingCore

enum SettingsFile {
    /// Decodes settings written by any version. Missing fields take their defaults, and a value that cannot
    /// be read costs only itself. Returns nil when the data is not a settings file at all.
    static func decode(_ data: Data) -> UserSettings? {
        if let settings = try? JSONDecoder().decode(UserSettings.self, from: data) { return settings }
        guard var stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var merged = object(UserSettings()) else { return nil }
        if let targets = stored["targets"] { stored["targets"] = completeTargets(targets) }
        merge(stored, into: &merged, at: [])
        return settings(merged)
    }

    /// `[Club: SwingTargets]` is encoded as alternating keys and values.
    private static func completeTargets(_ value: Any) -> [Any] {
        guard let pairs = value as? [Any] else { return [] }
        var result: [Any] = []
        for i in stride(from: 0, to: pairs.count - 1, by: 2) {
            guard let name = pairs[i] as? String, let club = Club(rawValue: name), let fields = pairs[i + 1] as? [String: Any],
                  var target = object(SwingTargets.defaults(for: club)) else { continue }
            // Optional targets are omitted when the golfer turned them off; keep them off.
            for key in ["hipTurnDegrees", "maxHeadRotationDegrees"] where fields[key] == nil { target[key] = nil }
            for (key, field) in fields {
                var candidate = target
                candidate[key] = field
                if decode(SwingTargets.self, candidate) != nil { target = candidate }
            }
            result += [name, target]
        }
        return result
    }

    private static func merge(_ stored: [String: Any], into root: inout [String: Any], at path: [String]) {
        for (key, value) in stored {
            let here = path + [key]
            func accept(_ value: Any) -> Bool {
                let candidate = replacing(root, here, with: value)
                guard settings(candidate) != nil else { return false }
                root = candidate
                return true
            }
            if let nested = value as? [String: Any], lookup(root, here) is [String: Any] {
                merge(nested, into: &root, at: here)
            } else if accept(value) {
                continue
            } else if let nested = value as? [String: Any], accept([String: Any]()) {
                // Nothing by default, such as the tuning of one stroke: keep the fields that can be read.
                merge(nested, into: &root, at: here)
            } else if let list = value as? [Any] {
                _ = accept(list.filter { settings(replacing(root, here, with: [$0])) != nil })
            }
        }
    }

    private static func lookup(_ root: [String: Any], _ path: [String]) -> Any? {
        path.reduce(root as Any?) { ($0 as? [String: Any])?[$1] }
    }

    private static func replacing(_ root: [String: Any], _ path: [String], with value: Any) -> [String: Any] {
        var copy = root
        copy[path[0]] = path.count == 1 ? value
            : replacing(root[path[0]] as? [String: Any] ?? [:], Array(path.dropFirst()), with: value)
        return copy
    }

    private static func settings(_ object: [String: Any]) -> UserSettings? { decode(UserSettings.self, object) }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) -> T? {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func object(_ value: some Encodable) -> [String: Any]? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
}
