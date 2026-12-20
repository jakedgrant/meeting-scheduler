import Foundation

/// What the Group results screen shows a participant: every option ranked, with the group's
/// tally, the viewer's own saved answer and the best day so far.
public struct GroupResults: Sendable {
    public struct Row: Identifiable, Sendable {
        public let option: PollTimeOption
        public let summary: ResponseSummary
        /// The viewer's saved answer to this option.
        public let mine: AvailabilityStatus?
        public let isBest: Bool
        /// Everyone who said yes, in roster order, for the best option's avatars.
        public let yesNames: [String]
        public var id: UUID { option.id }
    }

    public let poll: Poll
    public let rows: [Row]
    /// "7 of 9 answered".
    public let answeredLabel: String
    /// "Still waiting on Sam and Priya. Dana picks the final day."
    public let footer: String

    public init(detail: PollDetail, viewerParticipantId: UUID?) {
        poll = detail.poll
        let ranked = Self.rank(detail.timeOptions, participants: detail.participants, responses: detail.responses)
        let best = ranked.first.flatMap { $0.summary.available > 0 ? $0.option.id : nil }
        let roster = Set(detail.participants.map(\.id))
        rows = ranked.map { option, summary in
            let isBest = option.id == best
            let answers = ResponseSummary.answers(to: option.id, from: roster, responses: detail.responses)
            return Row(
                option: option,
                summary: summary,
                mine: viewerParticipantId.flatMap { answers[$0] },
                isBest: isBest,
                yesNames: isBest ? detail.participants.filter { answers[$0.id] == .available }.map(\.displayName) : [])
        }
        answeredLabel = PollResultsText.answeredLabel(detail.participants)
        let host = detail.participants.first { $0.userId == detail.poll.creatorId }?.displayName
            ?? String(localized: "The host", comment: "Group results footer, when the host's name is unknown")
        let picks = String(localized: "\(host) picks the final day.", comment: "Group results footer; the argument is the host's name")
        footer = PollResultsText.waitingLine(detail.participants).map { waiting in
            String(localized: "\(waiting). \(picks)", comment: "Group results footer: who is still to answer, then who picks the day")
        } ?? picks
    }

    /// Options with the most yes, then most maybe, then fewest no first, so a blank ranks above a
    /// conflict; ties go to the earliest start.
    public static func rank(
        _ options: [PollTimeOption], participants: [PollParticipant], responses: [AvailabilityResponse]
    ) -> [(option: PollTimeOption, summary: ResponseSummary)] {
        options
            .map { (option: $0, summary: ResponseSummary(optionId: $0.id, participants: participants, responses: responses)) }
            .sorted(by: ranksBefore)
    }

    /// Whether `a` ranks above `b` in the results: the order `rank` sorts by.
    public static func ranksBefore(
        _ a: (option: PollTimeOption, summary: ResponseSummary), _ b: (option: PollTimeOption, summary: ResponseSummary)
    ) -> Bool {
        let (aCounts, bCounts) = (rankCounts(a.summary), rankCounts(b.summary))
        return aCounts != bCounts ? aCounts > bCounts : a.option.startTime < b.option.startTime
    }

    /// The counts the results rank by, the larger first: yes, then maybe, then fewer no. Two
    /// options with equal keys tie until their start times break it.
    public static func rankCounts(_ summary: ResponseSummary) -> (yes: Int, maybe: Int, fewerNo: Int) {
        (summary.available, summary.maybe, -summary.unavailable)
    }
}
