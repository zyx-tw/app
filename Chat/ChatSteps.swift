import SwiftUI
import ZyxUI

/// One step of Claude's work between its words: a tool it ran, or a thought.
public struct ChatStep: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable { case running, done, failed }

    public let id: String
    /// The tool's name, or the thought's title ("Thought for 4s").
    public var name: String
    /// What the tool was for, in one line: a command, a path, a pattern.
    public var detail: String
    public var state: State
    /// What opening the step shows: the tool's output, or the thought. Empty: the step does not open.
    public var body: String
    public var thinking: Bool

    public init(id: String, name: String, detail: String = "", state: State = .done, body: String = "", thinking: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.state = state
        self.body = body
        self.thinking = thinking
    }

    /// A line cut to `ChatMetrics.stepLine` CJK characters (a Latin letter or a digit counts half), with an ellipsis.
    public static func short(_ line: String, most: Int) -> String {
        let first = line.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var width = 0
        var kept = ""
        for c in first {
            width += c.isASCII ? 1 : 2
            if width > most * 2 { return kept.trimmingCharacters(in: .whitespaces) + "…" }
            kept.append(c)
        }
        return kept
    }

    /// A tool's one line as the iPhone reads it from the transcript: `Name: what it was for`.
    public init(id: String, line: String, state: State = .done) {
        let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        self.init(id: id, name: parts.first ?? line, detail: parts.count > 1 ? parts[1] : "", state: state)
    }
}

/// The status column of a row: two capitals wide and a line tall, the icon centred in it on both axes, so every
/// row's icon shares one centre and every label starts at one x (12-10: the mark sat left of the checks, and high).
public struct StatusSlot<Icon: View>: View {
    let icon: Icon

    public init(@ViewBuilder icon: () -> Icon) { self.icon = icon() }

    public var body: some View {
        Text("MM").hidden().overlay(alignment: .center) { icon }
    }
}

/// The icon column of a step.
private struct StepIcon: View {
    let step: ChatStep

    var body: some View {
        StatusSlot {
            if step.thinking {
                Mark(busy: step.state == .running)
            } else {
                Image(systemName: step.state == .failed ? "xmark" : step.state == .done ? "checkmark" : "ellipsis")
                    .fontWeight(.bold)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.variableColor.iterative, isActive: ChatMetrics.stateIconMoves && step.state == .running)
                    .foregroundStyle(step.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .layoutProbe("status.icon")
            }
        }
        .accessibilityHidden(true)
    }
}

/// A step on its own line, on Claude's side with its words' inset: the icon, the name, what it was for, and a
/// chevron when it opens to show more.
public struct StepRow: View {
    let step: ChatStep
    @State private var open = false

    public init(_ step: ChatStep) { self.step = step }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: Space.small) {
                    StepIcon(step: step)
                    Text(step.name).foregroundStyle(.secondary).shimmer(step.state == .running).lineLimit(1)
                        .contentTransition(.opacity)
                        .layoutProbe("status.label").baselineProbe("status.baseline")
                    Text(ChatStep.short(step.detail, most: ChatMetrics.stepLine)).foregroundStyle(.tertiary).lineLimit(1)
                    if !step.body.isEmpty {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(step.body.isEmpty)
            .animation(.snappy, value: step.state)
            .animation(.smooth, value: step.name)
            if open {
                ScrollView {
                    Text(step.body)
                        .foregroundStyle(step.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(Space.small)
                }
                .frame(maxHeight: ChatMetrics.stepsHeight)
                .background(.fill.quaternary, in: .rect(cornerRadius: Corner.inner))
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .padding(.horizontal, Space.large)
        .padding(.vertical, Space.tight)
    }
}

/// Steps in a row fold into one line that counts them by name ("Bash 6, Thought 3"). While one still runs it shows
/// under the line; a tap opens them all. `opened` opens them from outside, as a find does.
public struct StepsRow: View {
    let steps: [ChatStep]
    let opened: Bool
    @State private var open = false

    public init(_ steps: [ChatStep], opened: Bool = false) {
        self.steps = steps
        self.opened = opened
    }

    private var busy: Bool { steps.contains { $0.state == .running } }
    private var failed: Bool { steps.contains { $0.state == .failed } }

    /// Each name once, in order, with how many times it came.
    public static func counts(_ steps: [ChatStep]) -> String {
        var order: [String] = []
        var count: [String: Int] = [:]
        for step in steps {
            let name = step.thinking ? "Thought" : step.name
            if count[name] == nil { order.append(name) }
            count[name, default: 0] += 1
        }
        return order.map { count[$0]! > 1 ? "\($0) \(count[$0]!)" : $0 }.joined(separator: ", ")
    }

    public var body: some View {
        if steps.count == 1 {
            StepRow(steps[0])
        } else {
            let shown = open || opened
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    HStack(spacing: Space.small) {
                        StepIcon(step: ChatStep(id: "", name: "", state: busy ? .running : failed ? .failed : .done))
                        Text(Self.counts(steps)).foregroundStyle(.secondary).lineLimit(1).shimmer(busy)
                            .layoutProbe("status.label").baselineProbe("status.baseline")
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(shown ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Space.large)
                .padding(.vertical, Space.tight)
                .animation(.snappy, value: busy)
                if shown {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(steps) { StepRow($0) }
                    }
                    .padding(.leading, Space.large)
                    .transition(.opacity.combined(with: .offset(y: -4)))
                } else if busy, let last = steps.last {
                    StepRow(last).transition(.opacity)
                }
            }
        }
    }
}

/// Claude is at work and nothing shows yet: zyx's mark turning and a gloss over the words.
public struct WorkingRow: View {
    let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
        HStack(spacing: Space.small) {
            StatusSlot { Mark(busy: true) }
            Text(title).foregroundStyle(.secondary).shimmer(true).layoutProbe("status.label").baselineProbe("status.baseline")
        }
        .padding(.horizontal, Space.large)
        .padding(.vertical, Space.tight)
        .accessibilityElement(children: .combine)
    }
}
