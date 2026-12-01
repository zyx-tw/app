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
    #expect(StreamEvent.parse(line) == [.echo(uuid: "u1", text: "say ok")])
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
    let line = #"{"type":"user","isReplay":true,"uuid":"u1","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"look"}]}}"#
    #expect(StreamEvent.parse(line) == [.echo(uuid: "u1", text: "look")])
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
