import AVFAudio
import Speech
import SwiftUI

/// Voice input: while the person holds the microphone, what they say becomes words in the field, on the phone alone.
/// The recognizer is Apple's on-device `SpeechTranscriber` in Traditional Chinese; its model comes from Apple once.
/// No recording is kept, and neither the sound nor the words are logged.
@Observable @MainActor
final class Voice {
    enum State { case idle, listening, finishing }
    private(set) var state: State = .idle
    /// A finger holds the microphone in some conversation: the screen's own drags wait (`ZyxApp`).
    private(set) static var held = false

    private var microphone: Microphone?

    /// The finger came down. `heard` gets everything said so far, again each time it changes; `problem` one sentence.
    func press(heard: @escaping (String) -> Void, problem: @escaping (String) -> Void) {
        guard state == .idle else { return }
        if RemoteAPI.sample { return pretend(heard) }
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            // The system's question takes the finger's touch away: the next hold is the first that listens. The
            // model comes meanwhile.
            Task { if await AVAudioApplication.requestRecordPermission() { try? await Recognizer.prepare() } }
        case .granted:
            listen(heard, problem)
        default:
            problem("麥克風沒有打開：到「設定」的 Kilo 裡打開")
        }
    }

    /// The finger went up: the last words still come, then it is idle again.
    func release() {
        Self.held = false
        guard state == .listening else { return }
        state = .finishing
        microphone?.stop()
    }

    private func listen(_ heard: @escaping (String) -> Void, _ problem: @escaping (String) -> Void) {
        begin()
        let microphone = Microphone()
        self.microphone = microphone
        Task {
            do {
                // The sound waits in the stream while the model loads, so the first words are not lost.
                for try await words in Recognizer.words(from: microphone.start()) { heard(words) }
            } catch is Microphone.Silent {
                problem("麥克風現在不能用，請再試一次")
            } catch {
                problem("聽不成：語音辨識還沒準備好，請連上網路再試一次")
            }
            microphone.stop()
            self.microphone = nil
            end()
        }
    }

    private func begin() {
        state = .listening
        Self.held = true
    }

    private func end() {
        // It also ends by itself, on an error, with the finger still down.
        Self.held = false
        state = .idle
    }

    /// `-remoteSampleVoice <words>`: the simulator has no recognizer, so the words come as if said, a few at a time.
    private func pretend(_ heard: @escaping (String) -> Void) {
        let said = UserDefaults.standard.string(forKey: "remoteSampleVoice") ?? "明天下午三點提醒我開會"
        begin()
        Task {
            for count in stride(from: 2, to: said.count, by: 2) where state == .listening {
                heard(String(said.prefix(count)))
                try? await Task.sleep(for: .milliseconds(100))
            }
            while state == .listening { try? await Task.sleep(for: .milliseconds(50)) }
            heard(said)
            end()
        }
    }
}

/// The phone's microphone as a stream of sound. Starting and stopping block, so they run on a queue of their own, in
/// the order they were asked for.
private final class Microphone: @unchecked Sendable {
    struct Silent: Error {}
    /// A piece of sound, handed from the audio thread to the one reader of the stream.
    struct Sound: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    private let queue = DispatchQueue(label: "tw.zyx.app.microphone", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private var sound: AsyncThrowingStream<Sound, Error>.Continuation?

    func start() -> AsyncThrowingStream<Sound, Error> {
        let (stream, sound) = AsyncThrowingStream.makeStream(of: Sound.self)
        queue.async { [self] in
            self.sound = sound
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record)
                try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try session.setActive(true)
                let format = engine.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw Silent() }
                engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                    sound.yield(Sound(buffer: buffer))
                }
                engine.prepare()
                try engine.start()
            } catch {
                sound.finish(throwing: Silent())
                close()
            }
        }
        return stream
    }

    func stop() {
        queue.async { [self] in
            guard let sound else { return }
            sound.finish()
            close()
        }
    }

    private func close() {
        sound = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // What was playing before goes on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Apple's on-device speech recognition, from sound to words.
private enum Recognizer {
    struct Unavailable: Error {}

    private static func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: "zh-TW"), preset: .progressiveTranscription)
    }

    /// Brings the model to the phone when it is not there yet. The system keeps it and shares it between apps.
    static func prepare() async throws { try await install(for: transcriber()) }

    private static func install(for transcriber: SpeechTranscriber) async throws {
        guard SpeechTranscriber.isAvailable else { throw Unavailable() }
        try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
    }

    /// Everything said so far, again each time the recognizer adds to it or thinks better of it.
    static func words(from sound: AsyncThrowingStream<Microphone.Sound, Error>) -> AsyncThrowingStream<String, Error> {
        let (words, out) = AsyncThrowingStream.makeStream(of: String.self)
        Task.detached {
            do {
                let transcriber = transcriber()
                try await install(for: transcriber)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Unavailable() }
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        var settled = ""
                        for try await result in transcriber.results {
                            let text = String(result.text.characters)
                            if result.isFinal { settled += text }
                            out.yield(result.isFinal ? settled : settled + text)
                        }
                    }
                    group.addTask {
                        if let last = try await analyzer.analyzeSequence(inputs) {
                            try await analyzer.finalizeAndFinish(through: last)
                        } else {
                            await analyzer.cancelAndFinishNow()
                        }
                    }
                    group.addTask {
                        defer { feed.finish() }
                        var converter: AVAudioConverter?
                        for try await piece in sound {
                            if converter == nil {
                                converter = AVAudioConverter(from: piece.buffer.format, to: format)
                                // No priming: the first samples are the person's first sound.
                                converter?.primeMethod = .none
                            }
                            guard let converter else { throw Unavailable() }
                            if let ready = convert(piece, with: converter) { feed.yield(AnalyzerInput(buffer: ready)) }
                        }
                    }
                    try await group.waitForAll()
                }
                out.finish()
            } catch {
                out.finish(throwing: error)
            }
        }
        return words
    }

    private static func convert(_ piece: Microphone.Sound, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let room = AVAudioFrameCount((Double(piece.buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let ready = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: room) else { return nil }
        // Called in step by `convert`, never after it returns.
        nonisolated(unsafe) var given = false
        converter.convert(to: ready, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : piece.buffer
        }
        return ready.frameLength > 0 ? ready : nil
    }
}

/// The microphone at the end of the field: held, it listens, and the words land in the field to be read and changed
/// before they go.
struct HoldToTalk: View {
    let voice: Voice
    @Binding var draft: String
    @Binding var problem: String?

    /// Back to false by itself when the system takes the touch away, as its own alert does.
    @GestureState private var down = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if voice.state == .finishing {
                ProgressView()
            } else {
                Image(systemName: voice.state == .listening ? "mic.fill" : "mic")
                    .foregroundStyle(voice.state == .listening ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .symbolEffect(.variableColor.iterative, isActive: voice.state == .listening)
            }
        }
        .frame(width: ChatMetrics.send, height: ChatMetrics.send)
        .contentShape(.circle)
        .gesture(DragGesture(minimumDistance: 0).updating($down) { _, down, _ in down = true })
        .onChange(of: down) { if down { press() } else { voice.release() } }
        .onChange(of: phase) { if phase != .active { voice.release() } }
        .onDisappear { voice.release() }
        .sensoryFeedback(.impact(weight: .light), trigger: voice.state == .listening) { _, listening in listening }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("語音輸入")
        .accessibilityValue(voice.state == .idle ? "" : "正在聽")
        // VoiceOver cannot hold: a double tap starts it, another ends it.
        .accessibilityAction { if voice.state == .listening { voice.release() } else { press() } }
    }

    private func press() {
        let before = draft
        voice.press { draft = SpokenWords.join(before, $0) } problem: { problem = $0 }
    }
}
