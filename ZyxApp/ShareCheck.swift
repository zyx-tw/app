#if DEBUG
import UIKit

/// `-shareCheck YES` in a debug build, for the simulator: runs the share sheet's outbox (`ShareOutbox`) against
/// `scripts/fake-kilod-share.py` on 127.0.0.1, in a folder of its own (a build without signing has no app group),
/// and writes each step's verdict to `share-check.json` in the app's documents. The fake keeps what it took, which
/// CI checks too: the order, the ids and the picture's bytes.
enum ShareCheck {
    static var checking: Bool { UserDefaults.standard.bool(forKey: "shareCheck") }

    @MainActor static func run() async {
        var steps: [[String: String]] = []
        func step(_ name: String, _ ok: Bool, _ note: String = "") { steps.append(["step": name, "ok": ok ? "yes" : "no", "note": note]) }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let root = documents.appendingPathComponent("share-check", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        ShareInbox.root = root
        // 127.0.0.2 has no listener on the Mac: kilo out of reach.
        let away = KiloWire(host: "127.0.0.2", token: "check")
        let kilo = KiloWire(host: "127.0.0.1", token: "check")

        func post(_ text: String, picture: Bool = false) -> String? {
            guard let staged = ShareOutbox.stage() else { return nil }
            var files: [ShareOutbox.Message.File] = []
            if picture {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
                    UIColor.systemTeal.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
                }
                let one = staged.appendingPathComponent("1", isDirectory: true)
                try? FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
                try? image.jpegData(compressionQuality: 0.8)?.write(to: one.appendingPathComponent("照片.jpg"))
                files.append(.init(path: "1/照片.jpg", type: "image/jpeg"))
            }
            let id = UUID().uuidString.lowercased()
            return ShareOutbox.post(staged, ShareOutbox.Message(id: id, text: text, files: files)) != nil ? id : nil
        }

        let first = post("test: 分享 1", picture: true)
        let second = post("test: 分享 2")
        step("2 messages wait in the outbox", first != nil && second != nil && ShareOutbox.ready().count == 2)
        let offline = await ShareOutbox.flush(through: away, timeout: 3)
        step("out of reach, both stay", offline == .init(sent: 0, refused: 0, waiting: 2) && ShareOutbox.ready().count == 2, "\(offline)")
        let online = await ShareOutbox.flush(through: kilo)
        step("in reach, both go", online == .init(sent: 2, refused: 0, waiting: 0), "\(online)")
        step("the outbox is empty", ShareOutbox.ready().isEmpty)
        let again = await ShareOutbox.flush(through: kilo)
        step("a second flush sends nothing", again == .init(), "\(again)")
        // The fake answers 400 to words that start `test: refuse`: the message goes to the field.
        _ = post("test: refuse this")
        let refused = await ShareOutbox.flush(through: kilo)
        let inbox = (try? FileManager.default.contentsOfDirectory(at: ShareInbox.folder!, includingPropertiesForKeys: nil)) ?? []
        let share = inbox.first.flatMap { try? Data(contentsOf: $0.appendingPathComponent(ShareInbox.manifest)) }
            .flatMap { try? JSONDecoder().decode(ShareInbox.Share.self, from: $0) }
        step("a refused message goes to the field", refused == .init(sent: 0, refused: 1, waiting: 0) && share?.text == "test: refuse this",
             "\(refused)")
        step("the ids in order", true, [first, second].compactMap { $0 }.joined(separator: " "))
        try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted])
            .write(to: documents.appendingPathComponent("share-check.json"))
    }
}
#endif
