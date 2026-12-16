import XCTest
@testable import Shared

@MainActor
final class SwipePollTests: XCTestCase {
    private let account = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var originalDefaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "swipe-poll-tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        originalDefaults = AvailabilityEditor.recoveryDefaults
        AvailabilityEditor.recoveryDefaults = defaults
    }

    override func tearDown() async throws {
        AvailabilityEditor.recoveryDefaults = originalDefaults
        defaults.removePersistentDomain(forName: suiteName)
    }

    private struct Fixture {
        let model: PollDetailModel
        let polls: MockPollService
        let calendar: MockCalendarService
        let poll: Poll
        let options: [PollTimeOption]
        let participant: PollParticipant
        let host: PollParticipant
    }

    private func fixture(asHost: Bool = false, saved: [AvailabilityStatus] = []) -> Fixture {
        let hostAccount = asHost ? account : UUID()
        let poll = Poll(
            creatorId: hostAccount, title: "Planning", description: nil, location: "Room 4",
            status: .active, timezone: "America/Chicago", closesAt: nil, shareCode: "ABC123")
        let options = (0..<3).map { index in
            PollTimeOption(
                pollId: poll.id, startTime: now.addingTimeInterval(Double(index + 1) * 86_400),
                endTime: now.addingTimeInterval(Double(index + 1) * 86_400 + 5_400), isAllDay: false)
        }
        let participant = PollParticipant(pollId: poll.id, userId: account)
        let host = asHost ? participant : PollParticipant(pollId: poll.id, userId: hostAccount, anonymousName: "Dana Lee")
        let roster = asHost ? [participant] : [host, participant]
        let polls = MockPollService(
            createdPolls: [poll], sampleTimeOptions: options, sampleParticipants: roster,
            sampleResponses: zip(options, saved).map { option, status in
                AvailabilityResponse(participantId: participant.id, timeOptionId: option.id, status: status)
            })
        let auth = MockAuthService(isAuthenticated: true, currentUserId: account)
        let calendar = MockCalendarService()
        let model = PollDetailModel(pollId: poll.id, auth: auth, polls: polls, calendar: calendar, clock: .fixed(now))
        return Fixture(
            model: model, polls: polls, calendar: calendar, poll: poll, options: options, participant: participant,
            host: host)
    }

    // MARK: - Gesture rules

    func testUpIsCheckedFirstAndShortReleasesSpringBack() {
        XCTAssertEqual(SwipePoll.answer(dx: 90, dy: 0), .available)
        XCTAssertEqual(SwipePoll.answer(dx: -90, dy: 0), .unavailable)
        XCTAssertEqual(SwipePoll.answer(dx: 120, dy: -95), .maybe, "a diagonal toward the top counts as Maybe")
        XCTAssertNil(SwipePoll.answer(dx: 89, dy: -89))
        XCTAssertNil(SwipePoll.answer(dx: 0, dy: 200), "down records nothing")
    }

    func testDragProgressDrivesTheStampTintAndPromotion() {
        XCTAssertEqual(SwipePoll.leading(dx: 5, dy: 0), nil)
        XCTAssertEqual(SwipePoll.leading(dx: 20, dy: -40), .maybe)
        let half = SwipePoll.progress(dx: 45, dy: 0)
        XCTAssertEqual(half.stamp, 0.5, accuracy: 0.001)
        XCTAssertEqual(half.tint, 0.06, accuracy: 0.001)
        XCTAssertEqual(half.promote, 0.375, accuracy: 0.001)
        let far = SwipePoll.progress(dx: 300, dy: 0)
        XCTAssertEqual(far.stamp, 1)
        XCTAssertEqual(far.promote, 1)
    }

    func testStackKeepsAStoredOrderThenAddsNewOptions() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertEqual(SwipePoll.stackOrder(options: [a, b, c], answered: [b], stored: nil), [a, c])
        XCTAssertEqual(SwipePoll.stackOrder(options: [a, b, c, d], answered: [a], stored: [c, b, a]), [c, b, d])
        XCTAssertEqual(SwipePoll.skipped([a, b, c]), [b, c, a])
        XCTAssertEqual(SwipePoll.skipped([a]), [a], "skipping the last card does nothing")
    }

    func testUnsavedChangesCountAnswersAndTheComment() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(
            SwipePoll.unsavedChangeCount(
                draft: [a: .maybe, b: .available], saved: [a: .available, b: .available], draftComment: " Late ",
                savedComment: "Late"),
            1)
        XCTAssertEqual(
            SwipePoll.unsavedChangeCount(draft: [a: .maybe], saved: [a: .available], draftComment: "Hi", savedComment: nil), 2)
        XCTAssertEqual(SwipePoll.counts([a: .maybe, b: .maybe]).map(\.count), [2], "zero counts are hidden")
    }

    func testLabels() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(SwipePoll.durationLabel(from: start, to: start.addingTimeInterval(5_400)), "1 hr 30 min")
        XCTAssertEqual(SwipePoll.durationLabel(from: start, to: start.addingTimeInterval(2_700)), "45 min")
        XCTAssertEqual(SwipePoll.durationLabel(from: start, to: start.addingTimeInterval(7_200)), "2 hr")
    }

    // MARK: - The stack

    func testAGuestAnswersEveryCardAndTheLastOneSavesInOneCall() async {
        let fixture = fixture()
        var saves: [SaveAvailabilityRequest] = []
        let polls = fixture.polls
        polls.availabilitySaver = nil
        await fixture.model.load()

        XCTAssertTrue(fixture.model.isInStack)
        XCTAssertFalse(fixture.model.showsTabs, "only the host keeps the tabs")
        XCTAssertFalse(fixture.model.canUndoAnswer)
        XCTAssertEqual(fixture.model.stack, fixture.options.map(\.id))

        XCTAssertNil(fixture.model.answerTop(.available))
        XCTAssertTrue(fixture.model.canUndoAnswer)
        XCTAssertTrue(fixture.model.skipTop())
        XCTAssertEqual(fixture.model.stack, [fixture.options[2].id, fixture.options[1].id])
        XCTAssertNil(fixture.model.answerTop(.unavailable))
        XCTAssertFalse(fixture.model.skipTop(), "the last card can't be skipped")
        XCTAssertEqual(fixture.model.answeredCount, 2)

        polls.availabilitySaver = { request in
            saves.append(request)
            return AvailabilitySnapshot(
                participantId: request.participantId, pollId: request.pollId, version: 1, comment: request.comment,
                responses: request.responses.map { SavedAvailabilityAnswer(timeOptionId: $0.timeOptionId, status: $0.status) })
        }
        await fixture.model.answerTop(.maybe)?.value

        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: saves[0].responses.map { ($0.timeOptionId, $0.status) }),
            [fixture.options[0].id: .available, fixture.options[1].id: .maybe, fixture.options[2].id: .unavailable])
        XCTAssertFalse(fixture.model.isInStack)
        XCTAssertTrue(fixture.model.finishedThisVisit)
        XCTAssertFalse(fixture.model.isReturning)
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
    }

    func testUndoPutsTheLastCardBackOnTop() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.answerTop(.available)
        fixture.model.answerTop(.maybe)
        XCTAssertEqual(fixture.model.undoLastAnswer(), fixture.options[1].id)
        XCTAssertEqual(fixture.model.stack, [fixture.options[1].id, fixture.options[2].id])
        XCTAssertNil(fixture.model.editor.responses[fixture.options[1].id])
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .available)
    }

    func testLeavingMidStackKeepsAnswersAndOrderAndSendsNothing() async {
        let fixture = fixture()
        var sent = false
        fixture.polls.availabilitySaver = { _ in sent = true; throw URLError(.timedOut) }
        await fixture.model.load()
        fixture.model.answerTop(.available)
        fixture.model.skipTop()
        XCTAssertNil(fixture.model.leaveSave(), "nothing is sent mid-stack")
        fixture.model.suspend()

        let reopened = PollDetailModel(
            pollId: fixture.poll.id, auth: MockAuthService(isAuthenticated: true, currentUserId: account),
            polls: fixture.polls, calendar: fixture.calendar, clock: .fixed(now))
        await reopened.load()
        XCTAssertFalse(sent)
        XCTAssertEqual(reopened.editor.responses[fixture.options[0].id], .available)
        XCTAssertEqual(reopened.stack, [fixture.options[2].id, fixture.options[1].id])
    }

    func testTheHostKeepsTheTabs() async {
        let fixture = fixture(asHost: true)
        await fixture.model.load()
        XCTAssertTrue(fixture.model.isInStack)
        XCTAssertTrue(fixture.model.showsTabs)
    }

    // MARK: - Changing saved answers

    func testComingBackEditsADraftUntilUpdateOrDiscard() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        XCTAssertFalse(fixture.model.isInStack)
        XCTAssertTrue(fixture.model.isReturning)

        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        fixture.model.updateComment("Late")
        XCTAssertEqual(fixture.model.unsavedChangeCount, 2)
        fixture.model.discardChanges()
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .available)

        fixture.model.pick(.maybe, for: fixture.options[0].id)
        await fixture.model.updateResponse()?.value
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
        XCTAssertEqual(fixture.model.editor.saved?.responses.first { $0.timeOptionId == fixture.options[0].id }?.status, .maybe)
    }

    func testLeavingWithChangesSavesWithAnUndoToast() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        guard let save = fixture.model.leaveSave() else { return XCTFail("expected a leave save") }
        fixture.model.suspend()

        let center = LeaveSaveCenter()
        await center.finish(save, using: fixture.polls).value
        XCTAssertEqual(center.toast, .updated)
        XCTAssertEqual(
            AvailabilityEditor.recovery(accountId: account, pollId: fixture.poll.id)?.responses[fixture.options[0].id],
            .unavailable, "the next visit opens on the saved answers")
        XCTAssertNil(AvailabilityEditor.recovery(accountId: account, pollId: fixture.poll.id)?.pending)

        var undoRequest: SaveAvailabilityRequest?
        let saver = fixture.polls
        saver.availabilitySaver = { request in
            undoRequest = request
            return AvailabilitySnapshot(
                participantId: request.participantId, pollId: request.pollId, version: request.expectedVersion + 1,
                comment: request.comment,
                responses: request.responses.map { SavedAvailabilityAnswer(timeOptionId: $0.timeOptionId, status: $0.status) })
        }
        await center.undo()?.value
        XCTAssertEqual(center.toast, .undone)
        XCTAssertEqual(center.savedCount, 2, "the leave save, then its Undo")
        XCTAssertEqual(undoRequest?.expectedVersion, 1, "the undo builds on the leave save")
        XCTAssertEqual(undoRequest?.responses.first { $0.timeOptionId == fixture.options[0].id }?.status, .available)
        XCTAssertEqual(
            AvailabilityEditor.recovery(accountId: account, pollId: fixture.poll.id)?.responses[fixture.options[0].id],
            .available)
    }

    func testAFailedLeaveSaveKeepsTheDraftToRetry() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        guard let save = fixture.model.leaveSave() else { return XCTFail("expected a leave save") }
        fixture.model.suspend()
        fixture.polls.availabilitySaver = { _ in throw URLError(.notConnectedToInternet) }

        let center = LeaveSaveCenter()
        await center.finish(save, using: fixture.polls).value
        XCTAssertEqual(center.toast, .failed(pollId: fixture.poll.id))
        XCTAssertNil(center.undo())
        XCTAssertEqual(
            AvailabilityEditor.recovery(accountId: account, pollId: fixture.poll.id)?.pending?.requestId,
            save.request.requestId, "a retry reuses the identity")
    }

    func testADraftOlderThanTheSavedAnswersAsksWhichToKeep() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        fixture.model.suspend()
        // Another device saves while this draft waits.
        let other = SaveAvailabilityRequest(
            pollId: fixture.poll.id,
            responses: fixture.options.map { AvailabilityAnswer(timeOptionId: $0.id, status: .maybe) },
            comment: nil, expectedVersion: 0, participantId: fixture.participant.id)
        _ = try? await fixture.polls.saveAvailability(other)

        await fixture.model.load()
        XCTAssertTrue(fixture.model.editor.needsConflictReview)
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .unavailable, "the draft is kept")

        await fixture.model.useLatest()?.value
        XCTAssertFalse(fixture.model.editor.needsConflictReview)
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .maybe)
    }

    func testAKeptDraftWithoutChangesGivesWayToNewerSavedAnswers() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.suspend()
        let other = SaveAvailabilityRequest(
            pollId: fixture.poll.id,
            responses: fixture.options.map { AvailabilityAnswer(timeOptionId: $0.id, status: .maybe) },
            comment: nil, expectedVersion: 0, participantId: fixture.participant.id)
        _ = try? await fixture.polls.saveAvailability(other)

        await fixture.model.load()
        XCTAssertFalse(fixture.model.editor.needsConflictReview)
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .maybe)
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
        XCTAssertNil(fixture.model.leaveSave(), "nothing to send over the newer answers")
    }

    func testALeaveSaveUpdatesTheScreenStillOpenUnderGroupResults() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        guard let save = fixture.model.leaveSave() else { return XCTFail("expected a leave save") }
        XCTAssertNil(fixture.model.leaveSave(), "no second save while the first runs")
        XCTAssertFalse(fixture.model.canUpdateResponse)

        await LeaveSaveCenter().finish(save, using: fixture.polls).value
        XCTAssertFalse(fixture.model.editor.isSaving)
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
        XCTAssertEqual(fixture.model.editor.saved?.responses.first { $0.timeOptionId == fixture.options[0].id }?.status, .unavailable)
    }

    func testReopeningDuringALeaveSaveWaitsForItInsteadOfSendingItAgain() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        guard let save = fixture.model.leaveSave() else { return XCTFail("expected a leave save") }
        fixture.model.suspend()

        var sent = 0
        let release = AsyncStream.makeStream(of: Void.self)
        let polls = fixture.polls
        polls.availabilitySaver = { request in
            sent += 1
            for await _ in release.stream { break }
            // Then the mock's own save, which keeps what it returns for the next read.
            polls.availabilitySaver = nil
            defer { polls.availabilitySaver = { _ in sent += 1; throw AvailabilityCommandError.transport } }
            return try await polls.saveAvailability(request)
        }
        let leaving = LeaveSaveCenter().finish(save, using: fixture.polls)
        while sent == 0 { await Task.yield() }

        let reopened = Task { await fixture.model.load() }
        for _ in 0..<20 { await Task.yield() }
        release.continuation.yield()
        await leaving.value
        await reopened.value

        XCTAssertEqual(sent, 1, "the reopened screen waits for the running save")
        XCTAssertNil(AvailabilityEditor.recovery(accountId: account, pollId: fixture.poll.id)?.pending)
        XCTAssertEqual(fixture.model.unsavedChangeCount, 0)
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[0].id], .unavailable)
    }

    func testKeepMineSavesTheDraftOverTheLatest() async {
        let fixture = fixture(saved: [.available, .maybe, .unavailable])
        await fixture.model.load()
        fixture.model.pick(.unavailable, for: fixture.options[0].id)
        fixture.model.suspend()
        let other = SaveAvailabilityRequest(
            pollId: fixture.poll.id,
            responses: fixture.options.map { AvailabilityAnswer(timeOptionId: $0.id, status: .maybe) },
            comment: nil, expectedVersion: 0, participantId: fixture.participant.id)
        _ = try? await fixture.polls.saveAvailability(other)
        await fixture.model.load()

        await fixture.model.keepMine()?.value
        XCTAssertFalse(fixture.model.editor.needsConflictReview)
        XCTAssertEqual(fixture.model.editor.saved?.version, 2)
        XCTAssertEqual(fixture.model.editor.saved?.responses.first { $0.timeOptionId == fixture.options[0].id }?.status, .unavailable)
    }

    // MARK: - Calendar on cards

    func testCardsShowAppleEventsAndGoogleBusyTimes() async {
        let fixture = fixture()
        fixture.calendar.appleCalendarEnabled = true
        fixture.calendar.googleCalendarEnabled = true
        let busy = fixture.options[0]
        let interval = DateInterval(start: busy.startTime, end: busy.startTime.addingTimeInterval(1_800))
        fixture.calendar.conflictChecker = { options, _ in
            CalendarCheckResult(
                optionIds: Set(options.map(\.id)),
                sources: [(.appleCalendar, [busy.id]), (.googleCalendar, [busy.id])],
                googleBusy: [busy.id: [interval]])
        }
        fixture.calendar.deviceConflictLoader = { _, _ in
            [CalendarConflict(title: "Dentist", calendarName: "Home", start: busy.startTime, end: busy.endTime, isAllDay: false)]
        }
        await fixture.model.load()

        guard case .busy(let rows) = fixture.model.cardCalendar(for: busy.id) else { return XCTFail("expected busy") }
        XCTAssertEqual(rows.map(\.title), ["Dentist", "Busy"])
        XCTAssertTrue(rows[0].detail.hasPrefix("Apple Calendar · "))
        XCTAssertTrue(rows[1].detail.hasPrefix("Google Calendar · "))
        XCTAssertEqual(fixture.model.cardCalendar(for: fixture.options[1].id), .free)
        XCTAssertNil(fixture.model.editor.responses[busy.id], "conflicts never answer")
    }

    func testCardsHideTheCalendarWithNoneConnected() async {
        let fixture = fixture()
        await fixture.model.load()
        XCTAssertEqual(fixture.model.cardCalendar(for: fixture.options[0].id), .hidden)
    }

    // MARK: - Group results

    func testGroupResultsRankOptionsAndShowTheViewersAnswer() {
        let poll = Poll(
            creatorId: UUID(), title: "Planning", description: nil, location: nil, status: .active,
            timezone: "UTC", closesAt: nil, shareCode: "ABC123")
        let early = PollTimeOption(pollId: poll.id, startTime: now, endTime: now.addingTimeInterval(3_600), isAllDay: false)
        let late = PollTimeOption(
            pollId: poll.id, startTime: now.addingTimeInterval(86_400), endTime: now.addingTimeInterval(90_000), isAllDay: false)
        var host = PollParticipant(pollId: poll.id, userId: poll.creatorId, anonymousName: "Dana Lee")
        var viewer = PollParticipant(pollId: poll.id, userId: account)
        let waiting = PollParticipant(pollId: poll.id, anonymousName: "Sam")
        host.submittedAt = now
        viewer.submittedAt = now
        let detail = PollDetail(
            poll: poll, timeOptions: [early, late], participants: [host, viewer, waiting],
            responses: [
                AvailabilityResponse(participantId: viewer.id, timeOptionId: early.id, status: .maybe),
                AvailabilityResponse(participantId: viewer.id, timeOptionId: late.id, status: .available),
                AvailabilityResponse(participantId: host.id, timeOptionId: late.id, status: .available),
            ])
        let results = GroupResults(detail: detail, viewerParticipantId: viewer.id)
        XCTAssertEqual(results.rows.map(\.id), [late.id, early.id])
        XCTAssertTrue(results.rows[0].isBest)
        XCTAssertFalse(results.rows[1].isBest)
        XCTAssertEqual(results.rows[0].mine, .available)
        XCTAssertEqual(results.rows[1].mine, .maybe)
        XCTAssertEqual(results.rows[0].yesNames.count, 2)
        XCTAssertEqual(results.answeredLabel, "2 of 3 answered")
        XCTAssertEqual(results.footer, "Still waiting on Sam. Dana Lee picks the final day.")
    }
}
