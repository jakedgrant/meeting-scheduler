import Foundation
import Shared
import Testing

@Suite("Response summary")
struct ResponseSummaryTests {
    private let pollId = UUID()
    private let option = UUID()
    private let otherOption = UUID()

    private func participants(_ count: Int) -> [PollParticipant] {
        (0..<count).map { PollParticipant(pollId: pollId, anonymousName: "Guest \($0)") }
    }

    @Test func everyParticipantLandsInExactlyOneBucket() {
        let people = participants(5)
        let responses = [
            AvailabilityResponse(participantId: people[0].id, timeOptionId: option, status: .available),
            AvailabilityResponse(participantId: people[1].id, timeOptionId: option, status: .available),
            AvailabilityResponse(participantId: people[2].id, timeOptionId: option, status: .unavailable),
            // Another option's answer leaves this one blank.
            AvailabilityResponse(participantId: people[3].id, timeOptionId: otherOption, status: .maybe),
        ]
        #expect(ResponseSummary(optionId: option, participants: people, responses: responses)
            == ResponseSummary(available: 2, maybe: 0, unavailable: 1, noResponse: 2))
    }

    @Test func someoneWhoAnsweredNothingCountsAsNoResponse() {
        #expect(ResponseSummary(optionId: option, participants: participants(3), responses: [])
            == ResponseSummary(available: 0, maybe: 0, unavailable: 0, noResponse: 3))
    }

    @Test func aRepeatedAnswerCountsItsParticipantOnceLastAnswerWinning() {
        let people = participants(1)
        let responses = [
            AvailabilityResponse(participantId: people[0].id, timeOptionId: option, status: .unavailable),
            AvailabilityResponse(participantId: people[0].id, timeOptionId: option, status: .available),
        ]
        #expect(ResponseSummary(optionId: option, participants: people, responses: responses)
            == ResponseSummary(available: 1, maybe: 0, unavailable: 0, noResponse: 0))
    }

    @Test func responsesFromOutsideTheRosterAreIgnored() {
        let people = participants(1)
        let departed = AvailabilityResponse(participantId: UUID(), timeOptionId: option, status: .available)
        #expect(ResponseSummary(optionId: option, participants: people, responses: [departed])
            == ResponseSummary(available: 0, maybe: 0, unavailable: 0, noResponse: 1))
    }
}
