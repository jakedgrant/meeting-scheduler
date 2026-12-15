import Foundation

/// The lines the poll screen's header and Results tab show about who has answered.
public enum PollResultsText {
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
