import Foundation

/// The lines the poll screen's header and Results tab show about who has answered.
public enum PollResultsText {
    /// "Fri, Jan 9": the last day a deadline accepts answers. A deadline is the start of the next
    /// day in the poll's zone, so this names the day its last moment falls on.
    public static func dueDateLabel(_ closesAt: Date, pollTimeZone: String) -> String {
        let zone = TimeZone(identifier: pollTimeZone) ?? .gmt
        return CalendarDay.dueDate(for: closesAt, in: zone).pickerDate()
            .formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// How many ranked options the Results tab shows before folding the rest behind a disclosure.
    public static let leadingOptionCount = 4

    /// The disclosure under the leading results: "Show 3 more", or "Show fewer" once open.
    public static func moreOptionsLabel(hiddenCount: Int, isExpanded: Bool) -> String {
        isExpanded
            ? String(localized: "Show fewer", comment: "Folds the poll results back to the top options")
            : String(localized: "Show \(hiddenCount) more", comment: "Unfolds the poll results; the number of day options hidden")
    }

    /// "Still waiting on Sam and Priya", for the participants who have not sent answers. Past three
    /// names the rest are counted, so the line stays short. Nil once everyone has answered.
    public static func waitingLine(_ participants: [PollParticipant], locale: Locale = .current) -> String? {
        let names = participants.filter { $0.submittedAt == nil }.map(\.displayName)
        guard !names.isEmpty else { return nil }
        let shown = names.count > 3
            ? Array(names.prefix(2)) + [String(localized: "\(names.count - 2) others")]
            : names
        return String(localized: "Still waiting on \(shown.formatted(.list(type: .and).locale(locale)))")
    }

    /// "7 of 9 answered", counting the participants who have sent answers.
    public static func answeredLabel(_ participants: [PollParticipant]) -> String {
        let answered = participants.count { $0.submittedAt != nil }
        return String(localized: "\(answered) of \(participants.count) answered")
    }
}
