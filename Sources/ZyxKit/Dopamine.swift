import Foundation

/// Dopamine mode: `pmset -a disablesleep 1`, so the Mac stays awake with the
/// lid closed. The system setting is the only state; the app never caches it.
public enum Dopamine {
    public static let sudoersPath = "/etc/sudoers.d/zyx"

    /// Reads `SleepDisabled` from `pmset -g`. Nil when pmset does not report it.
    public static func isOn() -> Bool? {
        guard let out = try? run("/usr/bin/pmset", ["-g"]).output else { return nil }
        return parse(out)
    }

    public static func parse(_ pmsetOutput: String) -> Bool? {
        for line in pmsetOutput.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 2, fields[0] == "SleepDisabled" {
                return fields[1] == "1"
            }
        }
        return nil
    }

    /// Sets the system setting. Without the sudoers rule, asks for the admin
    /// password once, installs the rule and sets the value in the same step.
    public static func set(_ on: Bool) throws {
        let value = on ? "1" : "0"
        let direct = try run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", value])
        if direct.status == 0 { return }
        guard asksForPassword(ruleInstalled: FileManager.default.fileExists(atPath: sudoersPath), error: direct.error) else {
            throw DopamineError.failed(direct.error)
        }
        guard let rule = sudoersRule(user: NSUserName()) else {
            throw DopamineError.badUser(NSUserName())
        }
        let script = installScript(rule: rule) + " && /usr/bin/pmset -a disablesleep \(value)"
        let result = try run("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt \"zyx needs your password once to switch Dopamine.\" with administrator privileges",
            "-e", "end run",
            script,
        ])
        if result.status != 0 { throw DopamineError.failed(result.error) }
    }

    /// Whether a failed `sudo -n pmset` calls for the admin password: when zyx's rule is not
    /// installed, or sudo itself refused (its own messages start with `sudo:`: a password is
    /// required, or the rule there is another account's). With the rule in place and no word
    /// from sudo, pmset ran and failed, and a password would not help. `sudo -l` cannot say
    /// this: any other NOPASSWD rule lets it list without a password.
    public static func asksForPassword(ruleInstalled: Bool, error: String) -> Bool {
        !ruleInstalled || error.hasPrefix("sudo:")
    }

    /// Words sudoers reads as its own where a user name stands.
    private static let reserved: Set<String> = ["ALL", "Defaults", "User_Alias", "Runas_Alias", "Host_Alias", "Cmnd_Alias",
                                                "Cmd_Alias", "sha224", "sha256", "sha384", "sha512", "sudoedit", "list"]

    /// The sudoers rule: this user may run exactly these 2 commands as root,
    /// without a password. Nil for a user name that is not a plain account name.
    /// macOS allows capitals and a leading digit in a short name. A name in capitals
    /// only is refused: sudoers reads it as an alias, and `ALL` as everyone.
    public static func sudoersRule(user: String) -> String? {
        // `\z`, not `$`: `$` also matches before a final line break.
        guard user.range(of: "^[A-Za-z0-9_][A-Za-z0-9_.-]*\\z", options: .regularExpression) != nil,
              user.range(of: "^[A-Z][A-Z0-9_]*\\z", options: .regularExpression) == nil,
              !reserved.contains(user),
              // Numbers joined by dots would read as a network address.
              user.range(of: "^[0-9]+(\\.[0-9]+)+\\z", options: .regularExpression) == nil
        else { return nil }
        return """
        # Installed by zyx (github.com/zyx-tw/app): switch Dopamine without a password.
        \(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1

        """
    }

    /// A root shell command that checks the rule with visudo and installs it
    /// as root:wheel 0440. A rule that fails the check is never installed.
    /// `path` and `asRoot` exist for the tests, which run it as the user into a temporary folder.
    public static func installScript(rule: String, to path: String = sudoersPath, asRoot: Bool = true) -> String {
        let encoded = Data(rule.utf8).base64EncodedString()
        return "t=$(/usr/bin/mktemp /tmp/zyx-sudoers.XXXXXX)"
            + " && /bin/echo \(encoded) | /usr/bin/base64 -D > \"$t\""
            + " && /usr/sbin/visudo -cf \"$t\" >/dev/null"
            + " && /usr/bin/install -m 0440\(asRoot ? " -o root -g wheel" : "") \"$t\" '\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
            + "; s=$?; /bin/rm -f \"$t\"; [ $s -eq 0 ]"
    }

    struct Result {
        let status: Int32
        let output: String
        let error: String
    }

    static func run(_ path: String, _ args: [String]) throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Read both pipes at once: a child that fills one pipe while the other is read would block.
        let errData = ErrBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData.value = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        let e = errData.value
        p.waitUntilExit()
        return Result(
            status: p.terminationStatus,
            output: String(decoding: o, as: UTF8.self),
            error: String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

/// Holds what the stderr reader read, until `run` joins it.
private final class ErrBox: @unchecked Sendable {
    var value = Data()
}

public enum DopamineError: LocalizedError {
    case badUser(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .badUser(name): "User name \(name) cannot go in a sudoers rule."
        case let .failed(message): message.isEmpty ? "pmset did not change." : message
        }
    }
}
