import Foundation

/// The machine a session runs on: an ssh alias, or `local` for this Mac.
enum Host {
    /// Runs a shell command there and returns whether it succeeded, with what it printed.
    static func run(_ host: String, _ command: String, input: Data? = nil) async -> (ok: Bool, output: String) {
        let process = Process()
        if host == "local" {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", host, command]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        // The output is read while the command runs: a long one would fill the pipe and stall it otherwise.
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                do { try process.run() } catch { done.resume(returning: (false, error.localizedDescription)); return }
                if let input {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: (process.terminationStatus == 0, String(decoding: data, as: UTF8.self)))
            }
        }
    }

    /// One word for the shell, quoted.
    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs `claude` there with these arguments.
    static func claude(_ host: String, _ args: [String]) async -> (ok: Bool, output: String) {
        await run(host, "claude " + args.map(quote).joined(separator: " "))
    }
}

/// Ghostty, with Claude Code running a command on the session's machine: for the sign-ins and claude.ai pages
/// that Claude Code only shows in a terminal.
enum TerminalWindow {
    @discardableResult
    static func open(host: String, folder: String, command: String) -> Bool {
        let claude = "cd \(folder) && claude \(Host.quote(command))"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let run = host == "local" ? ["/bin/zsh", "-lc", claude] : ["/usr/bin/ssh", "-t", host, claude]
        process.arguments = ["-na", "Ghostty", "--args", "-e"] + run
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
