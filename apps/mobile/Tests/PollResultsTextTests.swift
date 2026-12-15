import Foundation
import Shared
import Testing

@Suite("Poll results text")
struct PollResultsTextTests {
    private let pollId = UUID()

    private func person(_ name: String, answered: Bool) -> PollParticipant {
        var participant = PollParticipant(pollId: pollId, anonymousName: name)
        participant.submittedAt = answered ? Date(timeIntervalSince1970: 0) : nil
        return participant
    }

    @Test func theWaitingLineNamesWhoHasNotAnswered() {
        let people = [person("Dana", answered: true), person("Sam", answered: false), person("Priya", answered: false)]
        #expect(PollResultsText.waitingLine(people, locale: Locale(identifier: "en_US")) == "Still waiting on Sam and Priya")
        #expect(PollResultsText.waitingLine([person("Dana", answered: true)], locale: Locale(identifier: "en_US")) == nil)
    }

    @Test func theWaitingLineCountsPastThreeNames() {
        let people = ["A", "B", "C", "D", "E"].map { person($0, answered: false) }
        #expect(PollResultsText.waitingLine(people, locale: Locale(identifier: "en_US")) == "Still waiting on A, B, and 3 others")
    }

    @Test func theDisclosureNamesHowManyOptionsItHides() {
        #expect(PollResultsText.leadingOptionCount == 4)
        #expect(PollResultsText.moreOptionsLabel(hiddenCount: 3, isExpanded: false) == "Show 3 more")
        #expect(PollResultsText.moreOptionsLabel(hiddenCount: 3, isExpanded: true) == "Show fewer")
    }

    @Test func theAnsweredCountCountsSentAnswers() {
        let people = [person("Dana", answered: true), person("Sam", answered: false), person("Priya", answered: true)]
        #expect(PollResultsText.answeredLabel(people) == "2 of 3 answered")
    }

    @Test func countsReadYesMaybeNo() {
        #expect(ResponseSummary(available: 6, maybe: 1, unavailable: 0, noResponse: 2).countsLabel == "6 yes · 1 maybe · 0 no")
    }
}
