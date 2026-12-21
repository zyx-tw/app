import Foundation

/// The permission mode kilod starts Claude Code in: a setting of the host, `KILO_PERMISSION_MODE` in kilod's
/// environment (README, "Permissions"; issue #430).
public enum PermissionMode {
    /// What kilod starts every tab in when the host sets nothing.
    public static let standard = "bypassPermissions"
    /// The values Claude Code documents for `--permission-mode` (CLI reference, read 2026-12-21). `manual` is its
    /// documented alias for `default`.
    public static let documented = ["default", "acceptEdits", "plan", "auto", "dontAsk", "bypassPermissions"]

    /// The mode a setting names: unset or empty is `standard`, `manual` is `default`. Anything Claude Code does not
    /// document is nil: refused, never read as another mode.
    public static func parse(_ raw: String?) -> String? {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return standard }
        if value == "manual" { return "default" }
        return documented.contains(value) ? value : nil
    }

    /// Why a setting is refused, in one line for the log.
    public static func refusal(_ raw: String) -> String {
        "KILO_PERMISSION_MODE=\(raw) is not a permission mode Claude Code documents ("
            + documented.joined(separator: ", ") + ", or manual): nothing starts"
    }
}
