import SwiftUI

/// One session's conversation, with a field to send it a message.
struct ChatScreen: View {
    let session: RemoteSession

    @State private var messages: [RemoteMessage] = []
    @State private var loaded = false
    @State private var draft = ""
    @State private var sending = false
    @State private var failed = false
    @State private var notSent: String?
    @FocusState private var typing: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Self.rows(messages)) { row in
                        switch row {
                        case .message(let message): MessageRow(message: message, session: session.id)
                        case .tools(let tools): ToolsRow(tools: tools)
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
            // The words fade out under the bars, as in the system's own apps.
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) {
                withAnimation(loaded ? .default : nil) { scroll.scrollTo(Self.end, anchor: .bottom) }
                loaded = true
            }
            .onChange(of: typing) { scroll.scrollTo(Self.end, anchor: .bottom) }
        }
        .overlay {
            if !loaded && failed {
                ContentUnavailableView("讀不到聊天記錄", systemImage: "wifi.exclamationmark")
            } else if !loaded {
                ProgressView()
            }
        }
        .safeAreaInset(edge: .bottom) { field }
        .alert(notSent ?? "", isPresented: Binding(get: { notSent != nil }, set: { if !$0 { notSent = nil } })) {
            Button("好") {}
        }
        .navigationTitle(session.name)
        .navigationSubtitle(session.status)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // The conversation follows the Mac while it is on screen.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static let end = "end"

    /// A row of the page: a message, or the tools Claude used in a row, folded into one line.
    enum Row: Identifiable {
        case message(RemoteMessage)
        case tools([RemoteMessage])

        var id: String {
            switch self {
            case .message(let message): message.id
            case .tools(let tools): "tools-\(tools[0].id)"
            }
        }
    }

    static func rows(_ messages: [RemoteMessage]) -> [Row] {
        var rows: [Row] = []
        for message in messages {
            if message.role == .tool, case .tools(let tools)? = rows.last {
                rows[rows.count - 1] = .tools(tools + [message])
            } else {
                rows.append(message.role == .tool ? .tools([message]) : .message(message))
            }
        }
        return rows
    }

    /// The words and the send button in one bar, as tall as the system's own.
    private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("傳訊息", text: $draft, axis: .vertical)
                .lineLimit(1...8)
                .focused($typing)
                .padding(.vertical, 8)
            Button {
                Task { await send() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("送出")
        }
        .padding(.leading, 18)
        .padding(.trailing, 9)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func load() async {
        do {
            let latest = try await RemoteAPI.history(session.id)
            if latest != messages { messages = latest }
            if latest.isEmpty { loaded = true }
            failed = false
        } catch {
            failed = true
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true
        defer { sending = false }
        do {
            try await RemoteAPI.send(text, to: session.id)
            // Cleared only once the Mac took it, so a failed send keeps the words.
            draft = ""
            await load()
        } catch let error as RemoteAPI.Failure where error.waiting {
            notSent = "這個 session 在等你回答對話框，請在 Mac 上處理"
        } catch {
            notSent = "沒送出，請再試一次"
        }
    }
}

/// One message: the person's words in a bubble, Claude's as plain text, a picture as itself.
private struct MessageRow: View {
    let message: RemoteMessage
    let session: String

    var body: some View {
        if message.image == true {
            Picture(row: message.id, session: session)
                .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
        } else if message.role == .user {
            Text(message.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.fill.tertiary, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        } else {
            Text(Self.rich(message.text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Bold, code and links as Claude wrote them; line breaks stay where they are.
    private static func rich(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// The tools Claude used in a row: one quiet line that opens to name each.
private struct ToolsRow: View {
    let tools: [RemoteMessage]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet")
                    Text(tools.count == 1 ? tools[0].text : "執行了 \(tools.count) 個指令").lineLimit(1)
                    if tools.count > 1 {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 28)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(tools.count == 1)
            if open {
                ForEach(tools) { tool in
                    Text(tool.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 28)
                }
            }
        }
    }
}

/// A picture from the conversation, fetched once and kept while the app runs.
private struct Picture: View {
    let row: String
    let session: String
    @State private var image: UIImage?
    @State private var missing = false

    @MainActor private static let kept = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 320)
                    .clipShape(.rect(cornerRadius: 14))
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.fill.tertiary)
                    .frame(width: 160, height: 120)
                    .overlay {
                        if missing {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        } else if !RemoteAPI.sample {
                            ProgressView()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .task(id: row) {
            if let kept = Self.kept.object(forKey: row as NSString) {
                image = kept
                return
            }
            guard let data = try? await RemoteAPI.image(row, in: session), let loaded = UIImage(data: data) else {
                missing = true
                return
            }
            Self.kept.setObject(loaded, forKey: row as NSString)
            image = loaded
        }
    }
}

#Preview {
    NavigationStack { ChatScreen(session: Sample.sessions[1]) }
}
