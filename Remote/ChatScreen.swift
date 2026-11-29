import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One session's conversation, with a field to send it a message.
struct ChatScreen: View {
    let session: RemoteSession

    @State private var messages: [RemoteMessage] = []
    @State private var model: String?
    @State private var live: RemoteSession?
    @State private var context: Int?
    @State private var zoomed: Zoomed?
    @State private var attached: [Attachment] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var terminal = false
    @State private var loaded = false
    @State private var draft = ""
    @State private var sending = false
    @State private var failed = false
    @State private var notSent: String?
    @FocusState private var typing: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(Self.rows(messages)) { row in
                        switch row {
                        case .message(let message): MessageRow(message: message, session: session.id) { zoomed = Zoomed(image: $0) }
                        case .tools(let tools): ToolsRow(tools: tools)
                        }
                    }
                    if (live ?? session).working { Thinking(since: (live ?? session).since) }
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
        .navigationSubtitle([(live ?? session).status, model.map(Self.name)].compactMap { $0 }.joined(separator: "，"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // Claude Code's own pickers open in the terminal, where the keys answer them.
                    Button("模型", systemImage: "cpu") { run("/model", thenTerminal: true) }
                    Menu("Effort", systemImage: "gauge.with.dots.needle.50percent") {
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { level in
                            Button(level) { run("/effort \(level)", thenTerminal: false) }
                        }
                    }
                    Button("用量", systemImage: "chart.bar") { run("/usage", thenTerminal: true) }
                    Button("終端機畫面", systemImage: "terminal") { terminal = true }
                } label: {
                    if let context {
                        Text(Self.short(context)).font(.subheadline.monospacedDigit())
                            .accessibilityLabel("對話用了 \(context) 個 token，更多")
                    } else {
                        Image(systemName: "ellipsis").accessibilityLabel("更多")
                    }
                }
            }
        }
        .sheet(isPresented: $terminal) { TerminalSheet(session: session.id) }
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, maxSelectionCount: RemoteGate.mostFiles, matching: .images)
        .onChange(of: picked) {
            let items = picked
            picked = []
            Task { for item in items { await attach(photo: item) } }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .pdf, .plainText], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] { attach(file: url) }
        }
        .fullScreenCover(item: $zoomed) { ZoomedPicture(image: $0.image) }
        .task {
            // The conversation follows the Mac while it is on screen.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static let end = "end"

    /// The model's name without the maker's prefix: fable-5-2.
    static func name(_ model: String) -> String {
        model.hasPrefix("claude-") ? String(model.dropFirst(7)) : model
    }

    /// A token count short enough for the bar: 182K, 1.2M.
    static func short(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000)
            : tokens >= 1000 ? "\(tokens / 1000)K" : "\(tokens)"
    }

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

    /// The files, the words and the send button in one bar.
    private var field: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attached.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attached) { file in
                            AttachmentChip(file: file) { attached.removeAll { $0.id == file.id } }
                        }
                    }
                }
            }
            bar
        }
        // What is being sent stays as it was tapped.
        .disabled(sending)
        .padding(.leading, 9)
        .padding(.trailing, 9)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var bar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button("照片", systemImage: "photo") { pickingPhotos = true }
                Button("檔案", systemImage: "folder") { pickingFiles = true }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(.circle)
            }
            .tint(.primary)
            .disabled(attached.count >= RemoteGate.mostFiles)
            .accessibilityLabel("附加檔案")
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
            .disabled(sending || (attached.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .accessibilityLabel("送出")
        }
    }

    /// A photo from the library, made small enough to send.
    private func attach(photo item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
              let file = Attachment(image: image) else { return notSent = "這張照片讀不到" }
        if attached.count < RemoteGate.mostFiles { attached.append(file) }
    }

    /// A file from Files: a picture, a PDF or plain text.
    private func attach(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
        // A picture is made smaller before it goes; anything else goes as it is.
        let picture = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        guard size > 0, size <= (picture ? 64 * 1024 * 1024 : RemoteRequest.uploadLimit) else { return notSent = "這個檔案太大或讀不到" }
        guard attached.count < RemoteGate.mostFiles, let data = try? Data(contentsOf: url) else { return }
        let kind = UTType(filenameExtension: url.pathExtension)
        let file: Attachment? = if kind?.conforms(to: .image) == true {
            UIImage(data: data).flatMap { Attachment(image: $0) }
        } else if data.count <= RemoteRequest.uploadLimit {
            Attachment(name: url.lastPathComponent, data: data, type: kind?.conforms(to: .pdf) == true ? "application/pdf" : "text/plain")
        } else {
            nil
        }
        // Refused here, as the Mac would refuse it, so the message does not fail later.
        guard let file, RemoteGate.upload(type: file.type, body: file.data) != nil else { return notSent = "這個檔案太大或讀不到" }
        attached.append(file)
    }

    /// Runs one of Claude Code's own commands, and opens the terminal when it answers with a picker.
    private func run(_ command: String, thenTerminal: Bool) {
        Task {
            do {
                try await RemoteAPI.send(command, to: session.id)
                if thenTerminal { terminal = true }
                await load()
            } catch let error as RemoteAPI.Failure where error.waiting {
                terminal = true
            } catch {
                notSent = "沒送出，請再試一次"
            }
        }
    }

    private func load() async {
        do {
            let history = try await RemoteAPI.history(session.id)
            let latest = history.messages
            if latest != messages { messages = latest }
            if latest.isEmpty { loaded = true }
            model = history.model
            live = history.session
            context = history.context
            failed = false
        } catch {
            failed = true
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attached.isEmpty else { return }
        sending = true
        defer { sending = false }
        do {
            var names: [String] = []
            // Only what was there at the tap goes, and only that is cleared after.
            let going = attached
            for file in going {
                names.append(try await RemoteAPI.upload(file.data, type: file.type, to: session.id))
            }
            try await RemoteAPI.send(text, files: names, to: session.id)
            // Cleared only once the Mac took it, so a failed send keeps the words.
            draft = ""
            attached.removeAll { file in going.contains { $0.id == file.id } }
            await load()
        } catch let error as RemoteAPI.Failure where error.waiting {
            // The session waits on a dialog: the terminal is where it is answered.
            terminal = true
        } catch {
            notSent = "沒送出，請再試一次"
        }
    }
}

/// One message: the person's words in a bubble, Claude's as plain text, a picture as itself.
private struct MessageRow: View {
    let message: RemoteMessage
    let session: String
    let zoom: (UIImage) -> Void

    var body: some View {
        if message.image == true {
            Picture(row: message.id, session: session, zoom: zoom)
                .frame(maxWidth: .infinity, alignment: .center)
        } else if message.role == .user {
            Text(MarkdownText.inline(message.text))
                .lineSpacing(6)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.fill.tertiary, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        } else if message.role == .note {
            HStack(spacing: 12) {
                VStack { Divider() }
                Text("已壓縮對話").font(.footnote).foregroundStyle(.secondary).fixedSize()
                VStack { Divider() }
            }
        } else {
            MarkdownText(text: message.text)
        }
    }
}

/// Claude at work: three dots that breathe, and how long it has been.
private struct Thinking: View {
    /// When the session started working, in milliseconds since 1970.
    let since: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { moment in
            let beat = Int(moment.date.timeIntervalSince1970 / 0.4) % 3
            let seconds = max(0, Int(moment.date.timeIntervalSince1970 - since / 1000))
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { dot in
                        Circle().fill(Self.ink).frame(width: 5, height: 5)
                            .opacity(dot == beat ? 1 : 0.3)
                            .animation(.easeInOut(duration: 0.4), value: beat)
                    }
                }
                Text(since > 0 ? "\(Self.spent(seconds))，思考中…" : "思考中…")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 28)
            .accessibilityElement(children: .combine)
        }
    }

    private static let ink = Color(red: 0.89, green: 0.45, blue: 0.36)

    static func spent(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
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
    let zoom: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var missing = false

    @MainActor private static let kept = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Button { zoom(image) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280, maxHeight: 360)
                        .clipShape(.rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大圖片")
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

/// A file waiting to go with the next message.
struct Attachment: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
    let type: String
    var preview: UIImage?

    init(name: String, data: Data, type: String) {
        self.name = name
        self.data = data
        self.type = type
    }

    /// A picture as a JPEG no longer than 2000 points on its long side.
    init?(image: UIImage) {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2000 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = small.jpegData(compressionQuality: 0.8), data.count <= RemoteRequest.uploadLimit else { return nil }
        self.init(name: "照片", data: data, type: "image/jpeg")
        preview = small
    }
}

private struct AttachmentChip: View {
    let file: Attachment
    let remove: () -> Void

    var body: some View {
        Group {
            if let preview = file.preview {
                Image(uiImage: preview).resizable().scaledToFill().frame(width: 56, height: 56)
            } else {
                Label(file.name, systemImage: "doc").font(.footnote).lineLimit(1)
                    .padding(.horizontal, 10).frame(height: 56).frame(maxWidth: 160)
            }
        }
        .background(.fill.tertiary)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6)).font(.body)
            }
            .padding(2)
            .accessibilityLabel("移除 \(file.name)")
        }
    }
}

/// What the session's terminal shows, with the keys that answer a dialog or walk a menu.
private struct TerminalSheet: View {
    let session: String
    @State private var screen: RemotePane?
    @State private var failed = false
    @State private var pressing = false
    @State private var stale = false
    @Environment(\.dismiss) private var dismiss

    private static let keys: [[(String, RemoteKey)]] = [
        [("esc", .escape), ("tab", .tab), ("⇧tab", .backtab), ("y", .yes), ("n", .no)],
        [("1", .one), ("2", .two), ("3", .three), ("4", .four), ("5", .five)],
        [("←", .left), ("↑", .up), ("↓", .down), ("→", .right), ("⏎", .enter)],
    ]

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(screen?.text ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottomLeading)
            .overlay {
                if screen == nil && failed {
                    ContentUnavailableView("讀不到終端機畫面", systemImage: "wifi.exclamationmark")
                } else if screen == nil {
                    ProgressView()
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if stale {
                        Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(Self.keys.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            ForEach(row, id: \.1) { label, key in
                                Button {
                                    // One key at a time, pressed at the screen on show: the
                                    // next waits for the Mac's answer and the screen after it.
                                    guard let mark = screen?.mark, !pressing else { return }
                                    pressing = true
                                    Task {
                                        do {
                                            try await RemoteAPI.press(key, seen: mark, in: session)
                                            stale = false
                                        } catch let error as RemoteAPI.Failure where error.waiting {
                                            // The Mac's screen moved on: show it, and let the person press again.
                                            stale = true
                                        } catch {}
                                        await load()
                                        pressing = false
                                    }
                                } label: {
                                    Text(label).font(.callout.monospaced()).lineLimit(1).fixedSize()
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(key.rawValue)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                // No keys for a screen that is not the Mac's current one.
                .disabled(pressing || failed || screen == nil)
            }
            .navigationTitle("終端機畫面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .task {
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func load() async {
        do {
            let latest = try await RemoteAPI.screen(session)
            if latest != screen { screen = latest }
            failed = false
        } catch {
            failed = true
        }
    }
}

/// The picture the person tapped, for the full screen.
struct Zoomed: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// A picture on the whole screen: pinch or double tap to zoom, drag to move, tap to close.
private struct ZoomedPicture: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var rested: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .contentShape(.rect)
            .gesture(MagnifyGesture()
                .onChanged { scale = min(max(settled * $0.magnification, 1), 6) }
                .onEnded { _ in
                    settled = scale
                    if scale == 1 { withAnimation(.snappy) { offset = .zero; rested = .zero } }
                })
            .simultaneousGesture(DragGesture()
                .onChanged { drag in
                    guard scale > 1 else { return }
                    offset = CGSize(width: rested.width + drag.translation.width, height: rested.height + drag.translation.height)
                }
                .onEnded { drag in
                    // At rest size, a pull down closes it, as in Photos.
                    if scale == 1, drag.translation.height > 80 { dismiss() }
                    rested = offset
                })
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    scale = scale > 1 ? 1 : 2.5
                    settled = scale
                    offset = .zero
                    rested = .zero
                }
            }
            .onTapGesture { dismiss() }
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .padding()
                .accessibilityLabel("關閉")
            }
    }
}

#Preview {
    NavigationStack { ChatScreen(session: Sample.sessions[1]) }
}
