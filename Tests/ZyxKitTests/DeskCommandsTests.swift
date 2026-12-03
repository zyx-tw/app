import Foundation
import Testing
@testable import ZyxKit

@Test func readsControlReplies() {
    let ok = #"{"type":"control_response","response":{"subtype":"success","request_id":"r1","response":{"version":"2.1.333"}}}"#
    #expect(StreamEvent.parse(ok) == [.reply(request: "r1", body: .object(["version": .string("2.1.333")]), error: nil)])
    let failed = #"{"type":"control_response","response":{"subtype":"error","request_id":"r2","error":"Unknown"}}"#
    #expect(StreamEvent.parse(failed) == [.reply(request: "r2", body: .null, error: "Unknown")])
    let line = StreamInput.control(id: "r3", "mcp_toggle", ["serverName": .string("a"), "enabled": .bool(false)])
    let json = try! JSONDecoder().decode(JSON.self, from: Data(line.utf8))
    #expect(json["request"]?["subtype"]?.string == "mcp_toggle")
    #expect(json["request"]?["serverName"]?.string == "a")
}

@Test func splitsCommandLines() {
    #expect(DeskCommand.split("/btw what is this?")! == ("btw", "what is this?"))
    #expect(DeskCommand.split("  /status ")! == ("status", ""))
    #expect(DeskCommand.split("hello") == nil)
    #expect(DeskCommand.split("/") == nil)
}

@Test func decidesEachCommand() {
    #expect(DeskCommand.action("status") == .panel(.status))
    #expect(DeskCommand.action("marketplace") == .panel(.marketplaces))
    #expect(DeskCommand.action("copy") == .local(.copy))
    #expect(DeskCommand.action("login") == .terminal)
    #expect(DeskCommand.action("reload-plugins") == .control("reload_plugins"))
    if case .unavailable? = DeskCommand.action("terminal-setup") {} else { Issue.record("terminal-setup has a reason") }
    // Claude Code runs the rest itself.
    #expect(DeskCommand.action("compact") == nil)
    #expect(DeskCommand.action("docx") == nil)
}

@Test func catalogsCommandsOnceWithDescriptions() {
    let reply: JSON = .object(["commands": .array([
        .object(["name": .string("compact"), "description": .string("Free up context"), "argumentHint": .string("<focus>")]),
        .object(["name": .string("mcp"), "description": .string("")]),
        .object(["name": .string("__remote-workflow")]),
    ])])
    let claude = SlashCommand.list(from: reply)
    #expect(claude.count == 3)
    let all = DeskCommand.catalog(claude)
    #expect(all.first == SlashCommand(name: "compact", description: "Free up context", hint: "<focus>"))
    #expect(all.first { $0.name == "mcp" }?.description == "Manage MCP servers")
    #expect(!all.contains { $0.name.hasPrefix("__") })
    #expect(all.filter { $0.name == "mcp" }.count == 1)
    #expect(all.contains { $0.name == "status" })
}

@Test func readsTheEchoOfAMessage() {
    let line = #"{"type":"user","message":{"role":"user","content":"say ok"},"uuid":"u1","isReplay":true}"#
    #expect(StreamEvent.parse(line) == [.echo(uuid: "u1", text: "say ok", pictures: [])])
}

@Test func readsBackgroundTasks() {
    let line = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"npm run dev"}]}"#
    #expect(StreamEvent.parse(line) == [.tasks([BackgroundTask(id: "b1", kind: "local_bash", description: "npm run dev")])])
}

@Test func readsSkillsByShortName() {
    let reply: JSON = .object(["skills": .array([
        .object(["name": .string("anthropic-skills:docx"), "description": .string("Word"), "state": .string("on"),
                 "handles": .object(["unqualified_name": .string("docx")])]),
        .object(["name": .string("off-one"), "state": .string("off")]),
    ])])
    #expect(SlashCommand.skills(from: reply) == [SlashCommand(name: "docx", description: "Word")])
    #expect(DeskCommand.catalog([], skills: SlashCommand.skills(from: reply)).contains { $0.name == "docx" })
}

@Test func sendsPicturesAsImageBlocks() throws {
    let line = StreamInput.message("what is this?", images: [("image/png", Data([1, 2, 3]))])
    let json = try JSONDecoder().decode(JSON.self, from: Data(line.utf8))
    let blocks = json["message"]?["content"]?.array ?? []
    #expect(blocks.count == 2)
    #expect(blocks[0]["source"]?["media_type"]?.string == "image/png")
    #expect(blocks[0]["source"]?["data"]?.string == "AQID")
    #expect(blocks[1]["text"]?.string == "what is this?")
    #expect(StreamInput.message("hi", images: []) == StreamInput.message("hi"))
}

@Test func readsTheEchoOfAMessageWithPictures() {
    let line = #"{"type":"user","isReplay":true,"uuid":"u1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AQID"}},{"type":"text","text":"look"}]}}"#
    #expect(StreamEvent.parse(line) == [.echo(uuid: "u1", text: "look", pictures: [Data([1, 2, 3])])])
}

@Test func readsWhatAHostThatKeepsTheSessionSays() {
    #expect(StreamEvent.parse(#"{"type":"zyx_attached","session_id":"s1","running":true,"working":true,"waiting":false}"#)
            == [.attached(session: "s1", running: true, working: true)])
    #expect(StreamEvent.parse(#"{"type":"zyx_detached","reason":"ended"}"#) == [.detached(reason: "ended")])
    #expect(StreamEvent.parse(#"{"type":"control_cancel_request","request_id":"r1"}"#) == [.cancel(request: "r1")])
}

@Test func namesAttachedFilesAndReadsThemBack() {
    let message = AttachedFiles.message("read these", paths: ["/home/u/.cache/desk/uploads/a1/note.txt", "/x/b.pdf"])
    #expect(message == "Attached file: /home/u/.cache/desk/uploads/a1/note.txt\n\nAttached file: /x/b.pdf\n\nread these")
    #expect(AttachedFiles.split(message).files == ["note.txt", "b.pdf"])
    #expect(AttachedFiles.split(message).text == "read these")
    #expect(AttachedFiles.split("plain words").files.isEmpty)
    #expect(AttachedFiles.split(AttachedFiles.message("", paths: ["/a/c.txt"])).text == "")
}

@Test func aSessionWhosePidWasReusedHasEnded() throws {
    let file = #"{"pid":1115,"sessionId":"s1","startedAt":1796024159491,"status":"idle","name":"loki-cd"}"#
    let agent = try #require(Agent(json: Data(file.utf8)))
    let wrote = Date(timeIntervalSince1970: 1796024159.491)
    #expect(agent.runs(startedAt: wrote.addingTimeInterval(-3)))
    #expect(!agent.runs(startedAt: wrote.addingTimeInterval(3600)))
    #expect(!agent.runs(startedAt: nil))
    #expect(Agent.processStart(getpid()) != nil)
    #expect(Agent.processStart(getpid())! < Date())
}

@Test func readsTheModelsAndTheLimits() throws {
    let models = #"{"models":[{"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"For complex work"}]}"#
    let usage = #"{"rate_limits":{"limits":[{"kind":"weekly_all","group":"weekly","percent":63,"resets_at":"2026-12-03T09:00:00.633069+00:00","scope":null},{"kind":"weekly_scoped","group":"weekly","percent":29,"resets_at":"2026-12-03T08:59:59+00:00","scope":{"model":{"display_name":"Fable"}}}]}}"#
    let decode = { (text: String) in try JSONDecoder().decode(JSON.self, from: Data(text.utf8)) }
    let account = RemoteAccount(models: try decode(models), usage: try decode(usage))
    #expect(account.models == [RemoteModel(value: "opus", name: "Opus 5.5", about: "For complex work", resolved: "claude-opus-5-5")])
    #expect(account.limits.map(\.percent) == [63, 29])
    #expect(account.limits[1].model == "Fable")
    #expect(abs(account.limits[0].resets!.timeIntervalSince1970 - 1796288400.633) < 0.01)
    #expect(RemoteRoute(method: "GET", path: "/account") == .account)
}

@Test func zyxsOwnClaudeIsNotListed() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(#"{"pid":1,"sessionId":"person","startedAt":10,"entrypoint":"cli"}"#.utf8).write(to: directory.appendingPathComponent("1.json"))
    try Data(#"{"pid":2,"sessionId":"program","startedAt":10,"entrypoint":"sdk-cli","cwd":"/X/Account"}"#.utf8).write(to: directory.appendingPathComponent("2.json"))
    try Data(#"{"pid":3,"sessionId":"desk","startedAt":10,"entrypoint":"sdk-cli","cwd":"/Users/me"}"#.utf8).write(to: directory.appendingPathComponent("3.json"))
    let ids = Agent.load(from: directory, startOf: { _ in Date(timeIntervalSince1970: 0) }, hidden: ["/x/account"]).map(\.id)
    #expect(Set(ids) == ["person", "desk"])
}
