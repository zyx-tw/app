import SwiftUI
import ZyxUI

/// The answers of one form, from kilod's `answers` block: one row per question (its title, the answer), and the
/// time the form was answered, in the device's own zone and clock.
public struct FormAnswers: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let title: String
        public let answer: String
    }

    public let icon: String?
    public let at: Date?
    public let rows: [Row]

    /// The block's fields, or nil for any other block.
    public init?(_ json: JSON) {
        guard case .object(let fields) = json, fields["type"] == .string("answers"),
              case .array(let items)? = fields["items"] else { return nil }
        rows = items.compactMap { item in
            guard case .object(let row) = item, case .string(let title)? = row["title"],
                  case .string(let answer)? = row["answer"] else { return nil }
            return Row(title: title, answer: answer)
        }
        guard !rows.isEmpty else { return nil }
        if case .string(let name)? = fields["icon"] { icon = name } else { icon = nil }
        if case .number(let ms)? = fields["at"] { at = Date(timeIntervalSince1970: ms / 1000) } else { at = nil }
    }

    /// The time as the device shows a time: its zone, and its 12 or 24 hour clock.
    public static func clock(_ date: Date, locale: Locale = .autoupdatingCurrent, zone: TimeZone = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.timeZone = zone
        return date.formatted(style)
    }
}

/// One card for one form: the icon and the time on the first row, then each question's title and answer, one row
/// each, with a line between them.
struct FormAnswersCard: View {
    let answers: FormAnswers

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            if let symbol = PageIcon.symbol(answers.icon) {
                Image(systemName: symbol).font(.title3).frame(width: Control.field)
            }
            VStack(alignment: .leading, spacing: Space.medium) {
                ForEach(Array(answers.rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                        VStack(alignment: .leading, spacing: Space.hairline) {
                            Text(row.title).font(.body.weight(.semibold))
                            Text(row.answer).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: Space.small)
                        if index == 0, let at = answers.at {
                            Text(FormAnswers.clock(at)).font(.body.weight(.semibold)).monospacedDigit()
                        }
                    }
                }
            }
        }
        .padding(Space.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: Corner.bubble))
        .accessibilityElement(children: .combine)
    }
}
