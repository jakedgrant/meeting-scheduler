import Foundation

/// The rules behind answering a poll by swiping a stack of cards, one per time option.
///
/// Right is Available, left Unavailable and up Maybe. Up is checked first, so a diagonal fling
/// toward the top counts as Maybe. Anything short of the threshold springs back.
public enum SwipePoll {
    /// How far a card travels, in points, before letting go records an answer.
    public static let threshold: Double = 90
    /// How far a card travels before its stamp starts to show which answer it leans toward.
    public static let leadDistance: Double = 8
    /// How far a card travels before the card behind it is fully promoted.
    public static let promoteDistance: Double = 120

    /// The answer a release at this offset records, or nil to spring back.
    public static func answer(dx: Double, dy: Double) -> AvailabilityStatus? {
        if dy <= -threshold { return .maybe }
        if dx >= threshold { return .available }
        if dx <= -threshold { return .unavailable }
        return nil
    }

    /// The answer the card leans toward while it is dragged, for its stamp and tint.
    public static func leading(dx: Double, dy: Double) -> AvailabilityStatus? {
        if -dy > abs(dx), -dy > leadDistance { return .maybe }
        if dx > leadDistance { return .available }
        if dx < -leadDistance { return .unavailable }
        return nil
    }

    /// How strongly the stamp shows, how strongly the card is tinted, and how far the card
    /// behind is promoted, each from 0 to 1.
    public static func progress(dx: Double, dy: Double) -> (stamp: Double, tint: Double, promote: Double) {
        let travel = leading(dx: dx, dy: dy) == .maybe ? -dy : abs(dx)
        let stamp = min(1, max(0, travel) / threshold)
        let distance = (dx * dx + dy * dy).squareRoot()
        return (stamp, stamp * 0.12, min(1, distance / promoteDistance))
    }

    /// The order of the cards still to answer: a stored order first, for the options it still
    /// holds, then any unanswered options in poll order.
    public static func stackOrder(options: [UUID], answered: Set<UUID>, stored: [UUID]?) -> [UUID] {
        let open = options.filter { !answered.contains($0) }
        guard let stored else { return open }
        let remaining = Set(open)
        let kept = stored.filter { remaining.contains($0) }
        let keptSet = Set(kept)
        return kept + open.filter { !keptSet.contains($0) }
    }

    /// Moves the top card to the bottom. With one card left there is nothing to move.
    public static func skipped(_ stack: [UUID]) -> [UUID] {
        guard stack.count > 1, let first = stack.first else { return stack }
        return Array(stack.dropFirst()) + [first]
    }

    /// How many answers and comment differ from what is saved: each changed, added or removed
    /// answer is one change, and a changed comment is one more.
    public static func unsavedChangeCount(
        draft: [UUID: AvailabilityStatus], saved: [UUID: AvailabilityStatus], draftComment: String, savedComment: String?
    ) -> Int {
        let ids = Set(draft.keys).union(saved.keys)
        let answers = ids.count { draft[$0] != saved[$0] }
        return answers + (commentChanged(draftComment, savedComment) ? 1 : 0)
    }

    /// Whether the comment as typed differs from the saved one, ignoring surrounding spaces.
    public static func commentChanged(_ draft: String, _ saved: String?) -> Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines) != (saved ?? "")
    }

    /// How many answers have each status, in the order the finished screen lists them.
    public static func counts(_ responses: [UUID: AvailabilityStatus]) -> [(status: AvailabilityStatus, count: Int)] {
        [AvailabilityStatus.available, .maybe, .unavailable]
            .map { status in (status, responses.values.count { $0 == status }) }
            .filter { $0.count > 0 }
    }

    /// "1 hr 30 min", "45 min", "2 hr".
    public static func durationLabel(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start) / 60))
        let hours = minutes / 60, rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return String(localized: "\(rest) min", comment: "A duration under an hour")
        case (_, 0): return String(localized: "\(hours) hr", comment: "A duration in whole hours")
        default: return String(localized: "\(hours) hr \(rest) min", comment: "A duration in hours and minutes")
        }
    }

    /// "Dana" → "D", "Dana Lee" → "DL": the initials an avatar shows.
    public static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}

/// What a card's calendar section shows for one time option.
public enum CardCalendar: Equatable, Sendable {
    /// No calendar is connected, so the section is hidden.
    case hidden
    /// The check is still running.
    case loading
    /// A source failed and could not cover this option.
    case unchecked
    /// Nothing on any checked calendar overlaps the option.
    case free
    /// Each overlapping event, as its card row shows it.
    case busy([Row])

    public struct Row: Equatable, Sendable {
        /// The event's title, or "Busy" for a Google Calendar interval.
        public let title: String
        /// Which calendar, with the time range when it is known.
        public let detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }
}
