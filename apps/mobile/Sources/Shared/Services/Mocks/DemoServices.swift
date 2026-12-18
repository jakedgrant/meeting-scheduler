#if DEBUG
import Foundation

/// Signed-in mocks holding sample polls, for running the app without an account or a backend.
/// Launch a debug build with `-demo` to use them. Nothing is saved between launches.
///
/// The polls cover the poll screen's main states:
/// - "Team dinner": you host it, five of six people answered, and it has more options than the
///   results show before "Show more".
/// - "Book club": Dana hosts it and you've answered every option.
/// - "Climbing trip": Sam hosts it and you haven't answered, so it opens on the card stack.
@MainActor
public struct DemoServices {
    public let auth: MockAuthService
    public let polls: MockPollService
    public let calendar = MockCalendarService.disabled
    public let purchases = MockPurchaseService.free

    /// Dates the sample polls from `now`, so they stay upcoming whenever the demo runs.
    public init(now: Date) {
        let me = UUID()
        auth = MockAuthService(
            profile: Profile(id: me, email: "demo@example.com", displayName: "Alex Rivera", timezone: TimeZone.current.identifier),
            isAuthenticated: true, currentUserId: me, currentUserEmail: "demo@example.com")

        var builder = Builder(me: me, now: now)
        builder.addDinner()
        builder.addBookClub()
        builder.addClimbingTrip()
        polls = MockPollService(
            createdPolls: builder.created, joinedPolls: builder.joined, sampleTimeOptions: builder.options,
            sampleParticipants: builder.participants, sampleResponses: builder.responses)
    }

    private struct Builder {
        let me: UUID
        let now: Date
        var created: [Poll] = []
        var joined: [Poll] = []
        var options: [PollTimeOption] = []
        var participants: [PollParticipant] = []
        var responses: [AvailabilityResponse] = []

        private let calendar = Calendar.current
        private var timezone: String { TimeZone.current.identifier }

        init(me: UUID, now: Date) {
            self.me = me
            self.now = now
        }

        /// 6–8 PM local time, `days` from today.
        private func evening(_ days: Int, pollId: UUID) -> PollTimeOption {
            let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))!
            return PollTimeOption(
                pollId: pollId, startTime: calendar.date(byAdding: .hour, value: 18, to: day)!,
                endTime: calendar.date(byAdding: .hour, value: 20, to: day)!)
        }

        private func days(_ count: Int) -> Date {
            calendar.date(byAdding: .day, value: count, to: now)!
        }

        /// Adds a participant with one answer per option, in option order; nil skips that option.
        private mutating func addParticipant(
            pollId: UUID, userId: UUID? = nil, name: String?, answers: [AvailabilityStatus?], comment: String? = nil,
            pollOptions: [PollTimeOption]
        ) {
            let answered = answers.contains { $0 != nil }
            let participant = PollParticipant(
                pollId: pollId, userId: userId, anonymousName: userId == nil ? name : nil, comment: comment,
                submittedAt: answered ? days(-2) : nil,
                profiles: userId == nil ? nil : PollParticipant.ParticipantProfile(displayName: name))
            participants.append(participant)
            for (option, status) in zip(pollOptions, answers) {
                guard let status else { continue }
                responses.append(AvailabilityResponse(
                    participantId: participant.id, timeOptionId: option.id, status: status, updatedAt: days(-2)))
            }
        }

        mutating func addDinner() {
            let poll = Poll(
                creatorId: me, title: "Team dinner",
                description: "Bring your appetite. We'll pick the restaurant once the day is set.",
                location: "Dana's house", status: .active, timezone: timezone, closesAt: days(9), shareCode: "DEMO01")
            let pollOptions = [16, 18, 20, 25, 27, 32].map { evening($0, pollId: poll.id) }
            created.append(poll)
            options += pollOptions
            let y = AvailabilityStatus.available, m = AvailabilityStatus.maybe, n = AvailabilityStatus.unavailable
            addParticipant(pollId: poll.id, userId: me, name: "Alex Rivera", answers: [y, y, m, y, n, y], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Dana Lee", answers: [y, y, y, m, n, m], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Sam Patel", answers: [y, m, y, n, y, n], comment: "Any day but Thursdays", pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Priya Shah", answers: [y, y, n, y, m, y], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Jordan Kim", answers: [m, y, y, n, n, y], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Chris Wu", answers: [nil, nil, nil, nil, nil, nil], pollOptions: pollOptions)
        }

        mutating func addBookClub() {
            let host = UUID()
            let poll = Poll(
                creatorId: host, title: "Book club",
                description: "We're reading the next one in the series. Finish it if you can.",
                location: "The Corner Café", status: .active, timezone: timezone, closesAt: days(6), shareCode: "DEMO02")
            let pollOptions = [10, 12, 17].map { evening($0, pollId: poll.id) }
            joined.append(poll)
            options += pollOptions
            addParticipant(pollId: poll.id, userId: host, name: "Dana Lee", answers: [.available, .maybe, .available], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, userId: me, name: "Alex Rivera", answers: [.available, .unavailable, .maybe], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, name: "Priya Shah", answers: [nil, nil, nil], pollOptions: pollOptions)
        }

        mutating func addClimbingTrip() {
            let host = UUID()
            let poll = Poll(
                creatorId: host, title: "Climbing trip", description: "A day at the crag. Carpool from Sam's.",
                location: "Red Rock", status: .active, timezone: timezone, closesAt: days(12), shareCode: "DEMO03")
            let pollOptions = [21, 22, 28].map { evening($0, pollId: poll.id) }
            joined.append(poll)
            options += pollOptions
            addParticipant(pollId: poll.id, userId: host, name: "Sam Patel", answers: [.available, .available, .maybe], pollOptions: pollOptions)
            addParticipant(pollId: poll.id, userId: me, name: "Alex Rivera", answers: [nil, nil, nil], pollOptions: pollOptions)
        }
    }
}
#endif
