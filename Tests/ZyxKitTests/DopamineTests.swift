import Foundation
import Testing
@testable import ZyxKit

@Test func parsesSleepDisabled() {
    let on = "System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n sleep 1\n"
    let off = "System-wide power settings:\n SleepDisabled\t\t0\n"
    #expect(Dopamine.parse(on) == true)
    #expect(Dopamine.parse(off) == false)
    #expect(Dopamine.parse("Currently in use:\n sleep 1\n") == nil)
}

@Test func ruleAllowsOnlyPmset() throws {
    let rule = try #require(Dopamine.sudoersRule(user: "loki"))
    #expect(rule.contains("loki ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"))
}

@Test func ruleRejectsOddUserNames() {
    for name in ["", "Root ALL", "a,b", "x\nALL ALL=(ALL) ALL", "%admin", "a b", "ALL", "ADMINS", "-x", ".x", "Defaults", "User_Alias", "Cmnd_Alias", "loki\n", "2loki\n", "loki\r\n", "loki\u{2028}", "loki\u{85}", "sha256", "sudoedit", "list", "10.0.0.1"] {
        #expect(Dopamine.sudoersRule(user: name) == nil)
    }
}

@Test func ruleAcceptsMacShortNames() {
    for name in ["loki", "Loki", "2loki", "jane.doe", "a_b-c", "DefaultsUser", "1234"] {
        #expect(Dopamine.sudoersRule(user: name) != nil)
    }
}

@Test func installScriptInstallsOnlyARuleVisudoPasses() throws {
    // An apostrophe in the path must not break the script's quoting.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zyx sudoers O'Brien \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func temps() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: "/tmp")) ?? []).filter { $0.hasPrefix("zyx-sudoers.") })
    }
    let before = temps()
    // A rule visudo passes: installed 0440, and the temporary copy is gone.
    let good = folder.appendingPathComponent("good").path
    let rule = try #require(Dopamine.sudoersRule(user: "loki"))
    let installed = try Dopamine.run("/bin/sh", ["-c", Dopamine.installScript(rule: rule, to: good, asRoot: false)])
    #expect(installed.status == 0)
    let mode = try FileManager.default.attributesOfItem(atPath: good)[.posixPermissions] as? Int
    #expect(mode == 0o440)
    // A rule visudo refuses: nothing installed, the script fails, and the copy is gone too.
    let bad = folder.appendingPathComponent("bad").path
    let refused = try Dopamine.run("/bin/sh", ["-c", Dopamine.installScript(rule: "loki ALL=(root NOPASSWD\n", to: bad, asRoot: false)])
    #expect(refused.status != 0)
    #expect(!FileManager.default.fileExists(atPath: bad))
    #expect(temps().subtracting(before).isEmpty)
}

@Test func asksForThePasswordOnlyWhenItHelps() {
    // No rule yet: ask, whatever sudo said.
    #expect(Dopamine.asksForPassword(ruleInstalled: false, error: "pmset: bad value"))
    // The rule is there but sudo wants a password (it is another user's, or was changed): ask.
    #expect(Dopamine.asksForPassword(ruleInstalled: true, error: "sudo: a password is required"))
    // The rule there is another account's: sudo refuses, so ask.
    #expect(Dopamine.asksForPassword(ruleInstalled: true, error: "sudo: loki is not in the sudoers file."))
    // The rule is there and pmset itself failed: a password would not help.
    #expect(!Dopamine.asksForPassword(ruleInstalled: true, error: "pmset: Unable to set"))
}

@Test(.timeLimit(.minutes(1))) func runReadsALargeStderrWithoutBlocking() throws {
    let result = try Dopamine.run("/bin/sh", ["-c", "head -c 200000 /dev/zero | tr '\\0' x >&2; echo done"])
    #expect(result.status == 0)
    #expect(result.output == "done\n")
    #expect(result.error.count == 200_000)
}
