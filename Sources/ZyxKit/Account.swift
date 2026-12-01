import Foundation

extension RemoteAccount {
    /// Reads the answers Claude Code gives to `list_models` and `get_usage`.
    public init(models: JSON?, usage: JSON?) {
        let found: [RemoteModel] = (models?["models"]?.array ?? []).compactMap {
            guard let value = $0["value"]?.string else { return nil }
            return RemoteModel(value: value, name: $0["displayName"]?.string ?? value,
                               about: $0["description"]?.string ?? "", resolved: $0["resolvedModel"]?.string ?? "")
        }
        let limits: [RemoteLimit] = (usage?["rate_limits"]?["limits"]?.array ?? []).compactMap {
            guard let group = $0["group"]?.string, case .number(let percent)? = $0["percent"] else { return nil }
            return RemoteLimit(group: group, model: $0["scope"]?["model"]?["display_name"]?.string, percent: percent,
                               resets: $0["resets_at"]?.string.flatMap(Self.date))
        }
        self.init(models: found, limits: limits)
    }

    private static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
