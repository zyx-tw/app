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
    for name in ["", "Root ALL", "a,b", "x\nALL ALL=(ALL) ALL", "%admin", "a b", "ALL", "ADMINS", "-x", ".x"] {
        #expect(Dopamine.sudoersRule(user: name) == nil)
    }
}

@Test func ruleAcceptsMacShortNames() {
    for name in ["loki", "Loki", "2loki", "jane.doe", "a_b-c"] {
        #expect(Dopamine.sudoersRule(user: name) != nil)
    }
}

@Test func installScriptChecksBeforeItInstallsAndAlwaysRemovesTheTemp() throws {
    let script = Dopamine.installScript(rule: "x\n")
    let visudo = try #require(script.range(of: "/usr/sbin/visudo -cf"))
    let install = try #require(script.range(of: "/usr/bin/install -m 0440"))
    let rm = try #require(script.range(of: "/bin/rm -f"))
    #expect(visudo.lowerBound < install.lowerBound)
    #expect(install.lowerBound < rm.lowerBound)
    // The install waits for visudo with &&; the rm runs whatever happened before it.
    #expect(script[visudo.upperBound..<install.lowerBound].contains("&&"))
    #expect(script[install.upperBound..<rm.lowerBound].contains(";"))
}

@Test func runReadsALargeStderrWithoutBlocking() throws {
    let result = try Dopamine.run("/bin/sh", ["-c", "head -c 200000 /dev/zero >&2; echo done"])
    #expect(result.status == 0)
    #expect(result.output == "done\n")
}
