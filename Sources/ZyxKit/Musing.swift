import Foundation

/// What the zyx app's doing bubble says while Kilo works: a few words for what it is at, picked from a group,
/// with dots after them that come one at a time. Add or remove words here; each group's words end in 中.
public enum Musing: String, Sendable {
    /// Before any tool: thinking, as the person's message reads.
    case thinking, question, task, hurry, picture
    /// At a tool: what that tool does.
    case reading, searching, web, running, editing, talking, looking, waiting

    public var words: [String] {
        switch self {
        case .thinking: ["絞盡腦汁中", "思考中", "想像中", "琢磨中", "醞釀中", "推敲中", "動動腦中", "沉思中"]
        case .question: ["想答案中", "翻找記憶中", "整理思緒中", "推敲答案中", "組織回答中", "認真想想中"]
        case .task: ["規劃中", "擬定步驟中", "捲起袖子中", "盤點工作中", "排兵布陣中", "摩拳擦掌中"]
        case .hurry: ["加緊趕工中", "全速衝刺中", "馬不停蹄中", "火力全開中", "快馬加鞭中"]
        case .picture: ["端詳圖片中", "仔細看圖中", "研究畫面中", "放大細看中", "看圖找線索中"]
        case .reading: ["翻閱資料中", "細細閱讀中", "埋頭苦讀中", "研讀中", "抓重點中", "從頭看起中"]
        case .searching: ["翻箱倒櫃中", "四處搜尋中", "地毯式搜索中", "找線索中", "按圖索驥中"]
        case .web: ["上網查證中", "大海撈針中", "蒐集情報中", "爬文中", "對照資料中"]
        case .running: ["動手實測中", "跑跑看中", "發動引擎中", "實際操作中", "試車中"]
        case .editing: ["動手修改中", "精雕細琢中", "敲敲打打中", "修修補補中", "改寫中", "打磨細節中"]
        case .talking: ["跟夥伴對焦中", "交換情報中", "協調分工中", "找人商量中", "互通有無中"]
        case .looking: ["端詳圖片中", "仔細看圖中", "研究畫面中", "盯著畫面中"]
        case .waiting: ["耐心等候中", "靜候佳音中", "盯著進度中", "等結果出爐中", "守在一旁中"]
        }
    }

    /// The group for the turn so far: the last tool's, or before any tool, the person's last message's.
    public static func of(_ messages: [RemoteMessage]) -> Musing {
        let turn = messages.lastIndex { $0.role == .user && $0.image != true }.map { $0 + 1 } ?? 0
        guard let last = messages[turn...].last(where: { $0.role != .note }), last.role == .tool else {
            return of(said: messages)
        }
        return tool(last.text)
    }

    /// Whether the person pressed for speed in this turn: its tools' words then also say Kilo hurries.
    public static func hurried(_ messages: [RemoteMessage]) -> Bool {
        guard let said = messages.last(where: { $0.role == .user && $0.image != true }) else { return false }
        return hurry(said.text)
    }

    /// Before any tool, or between a turn's words and its next tool: by the person's last message, its form and a
    /// few words, never by asking a model.
    public static func of(said messages: [RemoteMessage]) -> Musing {
        // The person's last messages in a row: their words, and whether a photo came with them.
        guard let end = messages.lastIndex(where: { $0.role == .user }) else { return .thinking }
        let start = messages[..<end].lastIndex { $0.role != .user }.map { $0 + 1 } ?? 0
        let theirs = messages[start...end]
        let text = theirs.last { $0.image != true }?.text ?? ""
        if hurry(text) { return .hurry }
        if theirs.contains(where: { $0.image == true }) { return .picture }
        if question(text) { return .question }
        if task(text) { return .task }
        return .thinking
    }

    public static func tool(_ line: String) -> Musing {
        let name = String(line.prefix { $0 != ":" })
        switch name {
        case "Read", "NotebookRead":
            let path = line.lowercased()
            return [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic"].contains { path.hasSuffix($0) } ? .looking : .reading
        case "Skill": return .reading
        case "Grep", "Glob", "LS": return .searching
        case "WebSearch", "WebFetch": return .web
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "TodoWrite": return .editing
        case "Agent", "Task", "ListAgents", "SendMessage": return .talking
        case "Monitor", "ScheduleWakeup", "BashOutput", "TaskOutput": return .waiting
        default: return .running
        }
    }

    public static func hurry(_ text: String) -> Bool {
        ["好了沒", "好了嗎", "好沒", "快一點", "快點", "趕快", "快快", "還沒好", "多久", "怎麼還", "急"].contains { text.contains($0) }
    }

    public static func question(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("?") || text.hasSuffix("？") { return true }
        return ["嗎", "呢", "為什麼", "為何", "怎麼", "如何", "什麼", "哪", "幾", "是不是", "能不能", "可不可以", "有沒有"]
            .contains { text.contains($0) }
    }

    public static func task(_ text: String) -> Bool {
        ["幫我", "請", "改", "做", "加", "修", "寫", "開", "刪", "換", "裝", "部署", "跑", "弄", "整理", "查"].contains { text.contains($0) }
    }
}
