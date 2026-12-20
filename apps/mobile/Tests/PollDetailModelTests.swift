import XCTest
@testable import Shared

@MainActor
final class PollDetailModelTests: XCTestCase {
    private let account = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Fixture {
        let model: PollDetailModel
        let auth: MockAuthService
        let polls: MockPollService
        let calendar: MockCalendarService
        let poll: Poll
        let options: [PollTimeOption]
        let participant: PollParticipant
    }

    private func fixture(
        closesAt: Date? = nil, status: PollStatus = .active, creatorId: UUID? = nil, allDay: Bool = false,
        finalized: Bool = false
    ) -> Fixture {
        var poll = Poll(
            creatorId: creatorId ?? UUID(), title: "Planning", description: "Agenda", location: "Room 4",
            status: status, timezone: "America/Chicago", closesAt: closesAt, shareCode: "ABC123")
        let options = (0..<3).map { index in
            PollTimeOption(
                pollId: poll.id, startTime: now.addingTimeInterval(Double(index + 1) * 86_400),
                endTime: now.addingTimeInterval(Double(index + 1) * 86_400 + 3_600), isAllDay: allDay)
        }
        if finalized {
            poll.selectedStartTime = options[0].startTime
            poll.selectedEndTime = options[0].endTime
        }
        let participant = PollParticipant(pollId: poll.id, userId: account)
        let other = PollParticipant(pollId: poll.id, anonymousName: "Guest")
        let polls = MockPollService(
            createdPolls: [poll], sampleTimeOptions: options, sampleParticipants: [participant, other],
            sampleResponses: [
                AvailabilityResponse(participantId: other.id, timeOptionId: options[2].id, status: .available),
                AvailabilityResponse(participantId: other.id, timeOptionId: options[1].id, status: .maybe),
            ])
        let auth = MockAuthService(isAuthenticated: true, currentUserId: account)
        let calendar = MockCalendarService(appleCalendarEnabled: true)
        let model = PollDetailModel(pollId: poll.id, auth: auth, polls: polls, calendar: calendar, clock: .fixed(now))
        return Fixture(
            model: model, auth: auth, polls: polls, calendar: calendar, poll: poll, options: options,
            participant: participant)
    }

    func testLinkRecipientCanJoinBeforeLoadingProtectedDetail() async {
        let fixture = fixture()
        var joined = false
        var checkedCalendar = false
        fixture.calendar.conflictChecker = { _, _ in checkedCalendar = true; return .none }
        fixture.polls.detailLoader = { _ in
            guard joined else { return nil }
            return PollDetail(poll: fixture.poll, timeOptions: fixture.options,
                              participants: [fixture.participant], responses: [])
        }
        fixture.polls.pollsRequiringMembership = [fixture.poll.id]
        fixture.polls.joiner = { id in
            XCTAssertEqual(id, fixture.poll.id)
            joined = true
            return fixture.participant
        }
        await fixture.model.load()
        XCTAssertNil(fixture.model.poll)
        XCTAssertTrue(fixture.model.requiresMembership)
        XCTAssertFalse(joined)
        await fixture.model.join()?.value
        XCTAssertEqual(fixture.model.poll?.id, fixture.poll.id)
        XCTAssertEqual(fixture.model.timeOptions.count, fixture.options.count)
        XCTAssertEqual(fixture.model.myParticipant?.id, fixture.participant.id)
        XCTAssertNotNil(fixture.model.editor.saved)
        XCTAssertFalse(fixture.model.requiresMembership)
        XCTAssertNil(fixture.model.actionError)
        XCTAssertTrue(checkedCalendar)
    }

    func testLinkJoinReportsClosedAndFullPollsAndAllowsRetry() async {
        for error in [PollError.notAcceptingParticipants, .capacityReached] {
            let fixture = fixture()
            fixture.polls.detailLoader = { _ in nil }
            fixture.polls.pollsRequiringMembership = [fixture.poll.id]
            fixture.polls.joiner = { _ in throw error }
            await fixture.model.load()
            await fixture.model.join()?.value
            XCTAssertNil(fixture.model.poll)
            XCTAssertTrue(fixture.model.requiresMembership)
            XCTAssertEqual(fixture.model.actionError, error.errorDescription)
            XCTAssertFalse(fixture.model.isChangingPoll)
            XCTAssertTrue(fixture.model.canMutatePoll)
        }
    }

    func testAccountChangeWhileLoadingJoinedDetailCannotPublishIt() async {
        let fixture = fixture()
        fixture.polls.detailLoader = { _ in nil }
        fixture.polls.pollsRequiringMembership = [fixture.poll.id]
        fixture.polls.joiner = { _ in fixture.participant }
        await fixture.model.load()
        var release: CheckedContinuation<PollDetail?, Never>?
        let started = expectation(description: "Joined detail dispatched")
        fixture.polls.detailLoader = { _ in
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        let joining = fixture.model.join()
        await fulfillment(of: [started], timeout: 5)
        fixture.auth.currentUserId = UUID()
        release?.resume(returning: PollDetail(poll: fixture.poll, timeOptions: fixture.options,
                                              participants: [fixture.participant], responses: []))
        await joining?.value
        XCTAssertNil(fixture.model.poll)
        XCTAssertNil(fixture.model.myParticipant)
        XCTAssertFalse(fixture.model.displaysCurrentAccount)
    }

    func testOwnerAndExistingParticipantLoadWithoutJoining() async {
        for owner in [false, true] {
            let fixture = fixture(creatorId: owner ? account : UUID())
            fixture.polls.joiner = { _ in XCTFail("A member must not be joined automatically"); return fixture.participant }
            await fixture.model.load()
            XCTAssertNotNil(fixture.model.poll)
            XCTAssertFalse(fixture.model.requiresMembership)
        }
    }

    func testLeavingDuringInvitationJoinCannotPublishItsDetail() async {
        let fixture = fixture()
        fixture.polls.detailLoader = { _ in nil }
        fixture.polls.pollsRequiringMembership = [fixture.poll.id]
        var release: CheckedContinuation<PollParticipant, Error>?
        let started = expectation(description: "Join dispatched")
        fixture.polls.joiner = { _ in
            try await withCheckedThrowingContinuation { release = $0; started.fulfill() }
        }
        await fixture.model.load()
        let joining = fixture.model.join()
        await fulfillment(of: [started], timeout: 5)
        XCTAssertNil(fixture.model.join(), "A second tap must not dispatch another join")
        fixture.model.suspend()
        release?.resume(returning: fixture.participant)
        await joining?.value
        XCTAssertNil(fixture.model.poll)
        XCTAssertNil(fixture.model.myParticipant)
    }

    func testOwnerEditsDetailsWithoutLosingAvailabilityDraftOrOptions() async throws {
        let fixture = fixture(creatorId: account)
        await fixture.model.load()
        fixture.model.setResponse(.maybe, for: fixture.options[0].id)
        let responses = fixture.model.editor.responses
        var draft = PollEditDraft(poll: fixture.poll)
        draft.title = "Updated planning"
        draft.description = "New agenda"
        draft.location = "Room 8"
        draft.closesAt = now.addingTimeInterval(3_600)
        var saved = false
        let task = try XCTUnwrap(fixture.model.updatePoll(draft) { saved = true })
        XCTAssertTrue(fixture.model.isChangingPoll)
        XCTAssertNil(fixture.model.close())
        await task.value
        XCTAssertTrue(saved)
        XCTAssertFalse(fixture.model.isChangingPoll)
        XCTAssertEqual(fixture.model.poll?.title, "Updated planning")
        XCTAssertEqual(fixture.model.poll?.description, "New agenda")
        XCTAssertEqual(fixture.model.poll?.location, "Room 8")
        XCTAssertEqual(fixture.model.poll?.closesAt, draft.closesAt)
        XCTAssertEqual(fixture.model.timeOptions.map(\.id), fixture.options.map(\.id))
        XCTAssertEqual(fixture.model.editor.responses, responses)
        XCTAssertEqual(fixture.model.participants.count, 2)
    }

    func testExtendingOrRemovingDeadlineRestoresResponsesAfterAClosedSave() async throws {
        for deadline: Date? in [nil, now.addingTimeInterval(7_200)] {
            let fixture = fixture(closesAt: now.addingTimeInterval(60), creatorId: account)
            await fixture.model.load()
            fixture.model.setResponse(.available, for: fixture.options[0].id)
            var rejected: SaveAvailabilityRequest?
            fixture.polls.availabilitySaver = { request in
                rejected = request
                throw AvailabilityCommandError.closed
            }
            await fixture.model.save()?.value
            XCTAssertTrue(fixture.model.editor.isClosed)
            XCTAssertFalse(fixture.model.acceptsResponses)
            let responses = fixture.model.editor.responses
            var draft = PollEditDraft(poll: fixture.poll)
            draft.closesAt = deadline
            await fixture.model.updatePoll(draft) {}?.value
            XCTAssertFalse(fixture.model.editor.isClosed)
            XCTAssertNil(fixture.model.editor.errorMessage)
            XCTAssertEqual(fixture.model.editor.responses, responses)
            XCTAssertTrue(fixture.model.canSave)
            fixture.polls.availabilitySaver = { request in
                XCTAssertEqual(request.requestId, rejected?.requestId)
                return AvailabilitySnapshot(participantId: fixture.participant.id, pollId: fixture.poll.id,
                    version: 1, comment: nil, responses: [])
            }
            await fixture.model.save()?.value
            XCTAssertTrue(fixture.model.editor.didSave)
        }
    }

    func testEditingClosedPollDoesNotReopenResponses() async throws {
        let fixture = fixture(status: .closed, creatorId: account, finalized: true)
        await fixture.model.load()
        var draft = PollEditDraft(poll: fixture.poll)
        draft.title = "Edited final meeting"
        draft.closesAt = now.addingTimeInterval(7_200)
        await fixture.model.updatePoll(draft) {}?.value
        XCTAssertEqual(fixture.model.poll?.title, draft.title)
        XCTAssertEqual(fixture.model.poll?.status, .closed)
        XCTAssertEqual(fixture.model.poll?.selectedStartTime, fixture.poll.selectedStartTime)
        XCTAssertFalse(fixture.model.acceptsResponses)
        XCTAssertFalse(fixture.model.canSave)
    }

    func testEditingIsOwnerOnlyAndValidatesBeforeDispatch() async throws {
        let member = fixture()
        await member.model.load()
        var draft = PollEditDraft(poll: member.poll)
        draft.title = "Changed"
        XCTAssertNil(member.model.updatePoll(draft) {})

        let owner = fixture(creatorId: account)
        await owner.model.load()
        var calls = 0
        owner.polls.pollUpdater = { _ in calls += 1; return owner.poll }
        draft = PollEditDraft(poll: owner.poll)
        XCTAssertNil(owner.model.updatePoll(draft) {})
        draft.title = "   "
        XCTAssertNil(owner.model.updatePoll(draft) {})
        XCTAssertNotNil(owner.model.editError)
        XCTAssertEqual(calls, 0)
    }

    func testFailedEditRetainsPollAndAllowsTheSameDraftToRetry() async throws {
        let fixture = fixture(creatorId: account)
        await fixture.model.load()
        var draft = PollEditDraft(poll: fixture.poll)
        draft.location = "New location"
        fixture.polls.pollUpdater = { _ in throw URLError(.notConnectedToInternet) }
        var saved = false
        await fixture.model.updatePoll(draft) { saved = true }?.value
        XCTAssertFalse(saved)
        XCTAssertEqual(fixture.model.poll?.location, fixture.poll.location)
        XCTAssertNotNil(fixture.model.editError)
        XCTAssertFalse(fixture.model.isChangingPoll)
        fixture.polls.pollUpdater = nil
        await fixture.model.updatePoll(draft) { saved = true }?.value
        XCTAssertTrue(saved)
        XCTAssertNil(fixture.model.editError)
        XCTAssertEqual(fixture.model.poll?.location, "New location")
    }

    func testLateEditDoesNotPublishAfterAccountChangeOrScreenDeparture() async throws {
        for leaveScreen in [false, true] {
            let fixture = fixture(creatorId: account)
            await fixture.model.load()
            var draft = PollEditDraft(poll: fixture.poll)
            draft.title = "Obsolete title"
            let started = expectation(description: "edit started")
            var reply: CheckedContinuation<Poll, any Error>?
            fixture.polls.pollUpdater = { _ in
                try await withCheckedThrowingContinuation { reply = $0; started.fulfill() }
            }
            var saved = false
            let task = try XCTUnwrap(fixture.model.updatePoll(draft) { saved = true })
            await fulfillment(of: [started], timeout: 5)
            if leaveScreen { fixture.model.suspend() }
            else { fixture.auth.currentUserId = UUID() }
            var result = fixture.poll
            result.title = draft.title
            reply?.resume(returning: result)
            await task.value
            XCTAssertFalse(saved)
            XCTAssertEqual(fixture.model.poll?.title, fixture.poll.title)
        }
    }

    func testDeadlineAndResponseWindowAreJudgedAgainstTheInjectedClock() async {
        let cases: [(Date?, ResponseDeadlineStatus?, Bool)] = [
            (nil, nil, true),
            (now.addingTimeInterval(2 * 86_400), .open, true),
            (now.addingTimeInterval(3_600), .closingSoon, true),
            (now, .pastDue, false),
            (now.addingTimeInterval(-1), .pastDue, false),
        ]
        for (closesAt, status, accepts) in cases {
            let fixture = fixture(closesAt: closesAt)
            await fixture.model.load()
            XCTAssertEqual(fixture.model.deadlineStatus, status, "\(String(describing: closesAt))")
            XCTAssertEqual(fixture.model.acceptsResponses, accepts, "\(String(describing: closesAt))")
            XCTAssertEqual(fixture.model.canEditAvailability, accepts)
        }
    }

    func testLoadShowsTheAccountsDetailAndRanksOptionsByAvailability() async {
        let fixture = fixture()
        XCTAssertTrue(fixture.model.showsLoading)
        await fixture.model.load()

        XCTAssertFalse(fixture.model.showsLoading)
        XCTAssertTrue(fixture.model.displaysCurrentAccount)
        XCTAssertEqual(fixture.model.poll?.id, fixture.poll.id)
        XCTAssertEqual(fixture.model.myParticipant?.id, fixture.participant.id)
        XCTAssertNotNil(fixture.model.editor.saved)
        XCTAssertEqual(fixture.model.rankedTimeOptions.map(\.id), [2, 1, 0].map { fixture.options[$0].id })
        XCTAssertEqual(
            fixture.model.responseSummary(for: fixture.options[1].id),
            ResponseSummary(available: 0, maybe: 1, unavailable: 0, noResponse: 1))
    }

    func testResultsNameTheBestDayAndWhoSaidYes() async {
        let fixture = fixture()
        await fixture.model.load()
        XCTAssertEqual(fixture.model.bestOptionId, fixture.options[2].id)
        XCTAssertEqual(fixture.model.yesNames(for: fixture.options[2].id), ["Guest"])
        XCTAssertEqual(fixture.model.yesNames(for: fixture.options[1].id), [])
    }

    func testTheResultsCalendarShadesEachOptionsDayFromThePollsCounts() async throws {
        let fixture = fixture()
        await fixture.model.load()
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = TimeZone(identifier: "America/Chicago")!

        let results = try XCTUnwrap(fixture.model.resultsCalendar(calendar: chicago))
        XCTAssertEqual(results.rosterCount, 2)
        XCTAssertEqual(results.days.map(\.best.option.id), fixture.options.map(\.id))
        // The list's first option holds the day the card opens on: one yes of two.
        XCTAssertEqual(results.initialDay.best.option.id, fixture.model.rankedTimeOptions.first?.id)
        XCTAssertEqual(results.initialDay.level, .some)
        XCTAssertEqual(results.bestDays.map(\.date), [results.initialDay.date])
    }

    func testTheFinalOptionIsTheOneWithThePickedInterval() async {
        let open = fixture()
        await open.model.load()
        XCTAssertNil(open.model.finalOption)
        let finalized = fixture(status: .closed, creatorId: account, finalized: true)
        await finalized.model.load()
        XCTAssertEqual(finalized.model.finalOption?.id, finalized.options[0].id)
    }

    func testNoOptionIsTheBestDayWithoutAYes() async {
        let fixture = fixture()
        let other = fixture.polls.sampleParticipants[1]
        fixture.polls.sampleResponses = [
            AvailabilityResponse(participantId: other.id, timeOptionId: fixture.options[0].id, status: .maybe)
        ]
        await fixture.model.load()
        XCTAssertNil(fixture.model.bestOptionId)
    }

    func testOnlyTheHostPicksTheDayOfAnOpenOrClosedPoll() async {
        for (status, creator, expected) in [
            (PollStatus.active, account, true), (.closed, account, true), (.archived, account, false), (.active, UUID(), false),
        ] {
            let fixture = fixture(status: status, creatorId: creator)
            await fixture.model.load()
            XCTAssertEqual(fixture.model.canPickDay, expected, "\(status)")
        }
    }

    func testRankingPutsBlanksAboveConflictsAndBreaksTiesByStart() async {
        let fixture = fixture()
        let other = fixture.polls.sampleParticipants[1]
        // Option 0 has a "no"; options 1 and 2 are blank for everyone.
        fixture.polls.sampleResponses = [
            AvailabilityResponse(participantId: other.id, timeOptionId: fixture.options[0].id, status: .unavailable)
        ]
        await fixture.model.load()
        XCTAssertEqual(fixture.model.rankedTimeOptions.map(\.id), [1, 2, 0].map { fixture.options[$0].id })
        XCTAssertEqual(
            fixture.model.responseSummary(for: fixture.options[2].id),
            ResponseSummary(available: 0, maybe: 0, unavailable: 0, noResponse: 2))
    }

    func testReopeningShowsCachedDetailBeforeRefreshCompletes() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.suspend()
        let reopened = PollDetailModel(pollId: fixture.poll.id, auth: fixture.auth, polls: fixture.polls,
                                       calendar: fixture.calendar, clock: .fixed(now))
        XCTAssertFalse(reopened.showsLoading)
        XCTAssertEqual(reopened.timeOptions.map(\.id), fixture.options.map(\.id))
        XCTAssertFalse(reopened.canEditAvailability)
        var release: CheckedContinuation<PollDetail?, Never>?
        let started = expectation(description: "detail refresh started")
        fixture.polls.detailLoader = { _ in
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        let loading = Task { await reopened.load(forceRefresh: true) }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(reopened.showsLoading)
        XCTAssertEqual(reopened.poll?.title, "Planning")
        XCTAssertFalse(reopened.canMutatePoll)
        XCTAssertNil(reopened.close())
        XCTAssertNil(reopened.join())
        XCTAssertNil(reopened.finalize(with: fixture.options[0]))
        var updated = fixture.poll
        updated.title = "Updated planning"
        release?.resume(returning: PollDetail(poll: updated, timeOptions: fixture.options,
                                              participants: [fixture.participant], responses: []))
        await loading.value
        XCTAssertEqual(reopened.poll?.title, "Updated planning")
    }

    func testDetailIsVisibleWhileSavedAvailabilityIsLoading() async {
        let fixture = fixture()
        var release: CheckedContinuation<AvailabilitySnapshot, Error>?
        let started = expectation(description: "availability read started")
        fixture.polls.availabilityLoader = { _, _, _ in
            try await withCheckedThrowingContinuation { release = $0; started.fulfill() }
        }
        let loading = Task { await fixture.model.load() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(fixture.model.showsLoading)
        XCTAssertTrue(fixture.model.editor.isLoading)
        XCTAssertFalse(fixture.model.canEditAvailability)
        release?.resume(returning: AvailabilitySnapshot(participantId: fixture.participant.id,
            pollId: fixture.poll.id, version: 0, comment: nil, responses: []))
        await loading.value
        XCTAssertTrue(fixture.model.canEditAvailability)
    }

    func testAccountChangeWhileFinalizingCanLoadTheNewAccountsVisit() async {
        let fixture = fixture(status: .closed, creatorId: account)
        await fixture.model.load()
        var release: CheckedContinuation<Poll, Error>?
        let started = expectation(description: "finalization started")
        fixture.polls.finalizer = { _, _ in
            try await withCheckedThrowingContinuation { release = $0; started.fulfill() }
        }
        let command = fixture.model.finalize(with: fixture.options[0])
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(fixture.model.isChangingPoll)
        fixture.auth.currentUserId = UUID()
        var newPoll = fixture.poll
        newPoll.title = "New account visit"
        fixture.polls.detailLoader = { _ in
            PollDetail(poll: newPoll, timeOptions: fixture.options, participants: [], responses: [])
        }
        await fixture.model.load()
        XCTAssertFalse(fixture.model.isChangingPoll)
        XCTAssertTrue(fixture.model.displaysCurrentAccount)
        release?.resume(returning: fixture.poll)
        await command?.value
        XCTAssertEqual(fixture.model.poll?.title, "New account visit")
    }

    func testUnavailableRefreshRemovesPreviouslyDisplayedDetail() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.polls.detailLoader = { _ in nil }
        await fixture.model.load(forceRefresh: true)
        XCTAssertNil(fixture.model.poll)
        XCTAssertTrue(fixture.model.timeOptions.isEmpty)
        XCTAssertFalse(fixture.model.showsLoading)
    }

    func testSignedOutVisitWaitsForTheFirstLoadBeforeShowingContent() async {
        let fixture = fixture()
        fixture.auth.currentUserId = nil
        XCTAssertTrue(fixture.model.showsLoading)
        await fixture.model.load()
        XCTAssertFalse(fixture.model.showsLoading)
        XCTAssertNil(fixture.model.myParticipant)
    }

    func testBusyOptionsAreInformationAndNeverAnswerForTheParticipant() async {
        let fixture = fixture()
        let busy: Set<UUID> = [fixture.options[0].id, fixture.options[1].id]
        fixture.calendar.conflictChecker = { options, zone in
            XCTAssertEqual(zone, "America/Chicago")
            return CalendarCheckResult(
                optionIds: Set(options.map(\.id)), sources: [(.appleCalendar, busy), (.googleCalendar, nil)])
        }
        fixture.polls.sampleResponses.append(
            AvailabilityResponse(participantId: fixture.participant.id, timeOptionId: fixture.options[1].id, status: .available))

        await fixture.model.load()

        XCTAssertEqual(fixture.model.calendarCheck.busyIds, busy)
        XCTAssertEqual(fixture.model.calendarCheck.uncheckedIds, [fixture.options[2].id])
        XCTAssertNil(fixture.model.editor.responses[fixture.options[0].id])
        XCTAssertEqual(fixture.model.editor.responses[fixture.options[1].id], .available)
        XCTAssertNil(fixture.model.editor.responses[fixture.options[2].id])
    }

    func testCalendarConflictsAreLoadedForOneOptionInThePollZone() async {
        let fixture = fixture()
        let conflict = CalendarConflict(
            title: "Dentist", calendarName: "Home", start: Date(), end: Date().addingTimeInterval(3600), isAllDay: false)
        fixture.calendar.deviceConflictLoader = { option, zone in
            XCTAssertEqual(option.id, fixture.options[1].id)
            XCTAssertEqual(zone, "America/Chicago")
            return [conflict]
        }
        await fixture.model.load()

        let conflicts = await fixture.model.calendarConflicts(for: fixture.options[1])

        XCTAssertEqual(conflicts, [conflict])
    }

    func testCalendarChecksUseTheProfileConflictWindow() async {
        let fixture = fixture()
        fixture.auth.profile = Profile(id: account, email: "a@example.test", conflictWindow: .thirtyMinutes)
        fixture.calendar.conflictChecker = { options, _ in
            CalendarCheckResult(
                optionIds: Set(options.map(\.id)), sources: [(.appleCalendar, [options[0].id])], window: .thirtyMinutes)
        }

        await fixture.model.load()
        _ = await fixture.model.calendarConflicts(for: fixture.options[0])

        // The check, the conflict line's events and the conflict sheet's events all use it.
        XCTAssertEqual(fixture.calendar.requestedWindows, [.thirtyMinutes, .thirtyMinutes, .thirtyMinutes])
        XCTAssertEqual(fixture.model.calendarCheck.window, .thirtyMinutes)
    }

    func testAWindowChangedDuringACheckIsCheckedAgain() async {
        let fixture = fixture()
        let auth = fixture.auth
        let account = account
        fixture.calendar.conflictChecker = { options, _ in
            // Another device's change arrives while the first check is out; the view's request for it
            // is dropped because a check is already running.
            if auth.profile?.conflictWindow != .oneHour {
                auth.profile = Profile(id: account, email: "a@example.test", conflictWindow: .oneHour)
            }
            return CalendarCheckResult(optionIds: Set(options.map(\.id)), sources: [(.googleCalendar, [])])
        }

        await fixture.model.load()

        XCTAssertEqual(fixture.calendar.requestedWindows, [.none, .oneHour])
    }

    func testBusyDeviceOptionsLoadTheirEventsForTheConflictLine() async {
        let fixture = fixture()
        let conflict = CalendarConflict(
            title: "Dentist", calendarName: "Home", start: Date(), end: Date().addingTimeInterval(3600), isAllDay: false)
        fixture.calendar.conflictChecker = { options, _ in
            CalendarCheckResult(optionIds: Set(options.map(\.id)), sources: [
                (.appleCalendar, [options[0].id]), (.googleCalendar, [options[1].id])])
        }
        var loaded: [UUID] = []
        fixture.calendar.deviceConflictLoader = { option, _ in
            loaded.append(option.id)
            return [conflict]
        }

        await fixture.model.load()

        // Google never names its events, so only the device-busy option is read.
        XCTAssertEqual(loaded, [fixture.options[0].id])
        XCTAssertEqual(fixture.model.conflictEvents, [fixture.options[0].id: [conflict]])
    }

    func testCalendarResultAfterAnAccountChangeIsDropped() async {
        let fixture = fixture()
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "calendar check started")
        fixture.calendar.conflictChecker = { options, _ in
            await withCheckedContinuation {
                release = $0
                started.fulfill()
            }
            return CalendarCheckResult(optionIds: Set(options.map(\.id)), sources: [(.appleCalendar, [options[0].id])])
        }
        let loading = Task { await fixture.model.load() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(fixture.model.showsLoading)
        fixture.auth.currentUserId = UUID()
        XCTAssertNotNil(release)
        release?.resume()
        await loading.value

        XCTAssertEqual(fixture.model.calendarCheck, .none)
        XCTAssertNil(fixture.model.editor.responses[fixture.options[0].id])
        XCTAssertFalse(fixture.model.displaysCurrentAccount)
        XCTAssertTrue(fixture.model.showsLoading)
    }

    func testSaveAppliesTheCommandResultToTheDisplayedResponses() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.setResponse(.available, for: fixture.options[0].id)
        fixture.model.updateComment("Works for me")

        await fixture.model.save()?.value

        XCTAssertTrue(fixture.model.editor.didSave)
        XCTAssertEqual(fixture.model.responseSummary(for: fixture.options[0].id).available, 1)
        XCTAssertEqual(fixture.model.myParticipant?.comment, "Works for me")
    }

    func testSubmissionTimestampChangesOnlyAfterASuccessfulSave() async throws {
        let fixture = fixture()
        await fixture.model.load()
        XCTAssertNil(fixture.model.myParticipant?.submittedAt)
        fixture.model.setResponse(.unavailable, for: fixture.options[0].id)
        fixture.model.updateComment("Cannot attend")
        XCTAssertNil(fixture.model.myParticipant?.submittedAt, "A local draft is not a submission")

        fixture.polls.availabilitySaver = { _ in throw AvailabilityCommandError.transport }
        await fixture.model.save()?.value
        XCTAssertNil(fixture.model.myParticipant?.submittedAt, "A failed save is not a submission")

        let submittedAt = now
        fixture.polls.availabilitySaver = { request in
            AvailabilitySnapshot(
                participantId: request.participantId, pollId: request.pollId, version: 1,
                comment: request.comment,
                responses: [SavedAvailabilityAnswer(timeOptionId: request.responses[0].timeOptionId,
                    status: .unavailable, updatedAt: submittedAt.addingTimeInterval(-60))],
                submittedAt: submittedAt, savedAt: submittedAt)
        }
        await fixture.model.save()?.value
        XCTAssertEqual(fixture.model.myParticipant?.submittedAt, submittedAt,
                       "Use the server submission time rather than an individual answer or the client clock")
        fixture.model.updateComment("Edited locally")
        XCTAssertEqual(fixture.model.myParticipant?.submittedAt, submittedAt)
    }

    func testLoadingSavedAvailabilityAppliesItsSubmissionTimestamp() async {
        let fixture = fixture()
        let submittedAt = now
        let optionId = fixture.options[0].id
        fixture.polls.availabilityLoader = { pollId, participantId, _ in
            AvailabilitySnapshot(participantId: participantId, pollId: pollId, version: 1, comment: nil,
                responses: [SavedAvailabilityAnswer(timeOptionId: optionId, status: .maybe)],
                submittedAt: submittedAt)
        }
        await fixture.model.load()
        XCTAssertEqual(fixture.model.myParticipant?.submittedAt, submittedAt)
    }

    func testSubmitNeedsAnAnswerThatIsNotAlreadySaved() async {
        let fixture = fixture()
        await fixture.model.load()
        XCTAssertTrue(fixture.model.canEditAvailability)
        XCTAssertFalse(fixture.model.canSave, "Nothing answered yet")
        XCTAssertNil(fixture.model.save())

        fixture.model.updateComment("Only a comment")
        XCTAssertFalse(fixture.model.canSave, "A comment alone does not answer any time option")

        fixture.model.setResponse(.available, for: fixture.options[0].id)
        XCTAssertTrue(fixture.model.canSave)

        await fixture.model.save()?.value
        XCTAssertTrue(fixture.model.editor.isSaved)
        XCTAssertFalse(fixture.model.canSave, "The saved draft has nothing new to submit")

        fixture.model.setResponse(.maybe, for: fixture.options[0].id)
        XCTAssertTrue(fixture.model.canSave)
    }

    func testSaveResultAfterTheScreenLeavesIsNotApplied() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.setResponse(.available, for: fixture.options[0].id)
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "save started")
        fixture.polls.availabilitySaver = { request in
            await withCheckedContinuation {
                release = $0
                started.fulfill()
            }
            return AvailabilitySnapshot(
                participantId: request.participantId, pollId: request.pollId, version: 1, comment: nil,
                responses: request.responses.map { SavedAvailabilityAnswer(timeOptionId: $0.timeOptionId, status: $0.status) })
        }
        guard let task = fixture.model.save() else { return XCTFail("Save did not start") }
        await fulfillment(of: [started], timeout: 5)
        fixture.model.suspend()
        XCTAssertNotNil(release)
        release?.resume()
        await task.value

        XCTAssertEqual(fixture.model.responseSummary(for: fixture.options[0].id).available, 0)
    }

    func testCommentOverTheLimitIsRejected() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.updateComment(String(repeating: "a", count: PollDetailModel.maxCommentLength))
        XCTAssertNil(fixture.model.commentError)
        fixture.model.updateComment(String(repeating: "a", count: PollDetailModel.maxCommentLength + 1))
        XCTAssertNotNil(fixture.model.commentError)
        XCTAssertEqual(fixture.model.editor.comment.count, PollDetailModel.maxCommentLength)
    }

    func testFinalizeAppliesTheFinalizedPollAndReportsFailure() async {
        let fixture = fixture(status: .closed, creatorId: account)
        await fixture.model.load()
        XCTAssertTrue(fixture.model.isCreator)

        fixture.polls.finalizer = { _, _ in throw PollError.pollNotFound }
        await fixture.model.finalize(with: fixture.options[0])?.value
        XCTAssertNotNil(fixture.model.actionError)
        XCTAssertFalse(fixture.model.isSelectingFinalDate)
        XCTAssertNil(fixture.model.poll?.selectedStartTime)

        fixture.polls.finalizer = nil
        await fixture.model.finalize(with: fixture.options[0])?.value
        XCTAssertNil(fixture.model.actionError)
        XCTAssertEqual(fixture.model.poll?.selectedStartTime, fixture.options[0].startTime)
        XCTAssertFalse(fixture.model.isSelectingFinalDate)
    }

    func testCloseMarksThePollClosed() async {
        let fixture = fixture(creatorId: account)
        await fixture.model.load()
        await fixture.model.close()?.value
        XCTAssertEqual(fixture.model.poll?.status, .closed)
        XCTAssertFalse(fixture.model.acceptsResponses)
    }

    // MARK: - Device calendar

    /// A loaded fixture poll that was finalized on the first option, which starts at
    /// 2027-01-16T08:00:00Z: 02:00 on January 16 in Chicago. The poll is stored finalized so a
    /// later `load()` keeps its final time.
    private func finalizedFixture(allDay: Bool = false) async -> Fixture {
        let fixture = fixture(status: .closed, creatorId: account, allDay: allDay, finalized: true)
        await fixture.model.load()
        return fixture
    }

    func testFinalEventIsTheFinalizedTimeWithThePollsDetails() async {
        let fixture = fixture(status: .closed, creatorId: account)
        await fixture.model.load()
        XCTAssertNil(fixture.model.finalEvent)
        XCTAssertNil(fixture.model.addFinalTimeToCalendar())

        await fixture.model.finalize(with: fixture.options[0])?.value
        XCTAssertEqual(
            fixture.model.finalEvent,
            DeviceCalendarEvent(
                title: "Planning", start: fixture.options[0].startTime, end: fixture.options[0].endTime,
                allDayDate: nil, notes: "Agenda", location: "Room 4"))
    }

    func testAllDayFinalEventUsesTheDateInThePollsZone() async {
        let fixture = await finalizedFixture(allDay: true)
        XCTAssertEqual(fixture.model.finalEvent?.allDayDate, CalendarDay("2027-01-16"))
    }

    func testAddingToTheCalendarReportsEachOutcomeUntilAcknowledged() async throws {
        let fixture = await finalizedFixture()
        await fixture.model.addFinalTimeToCalendar()?.value
        XCTAssertEqual(fixture.model.calendarAdd, .finished(.added))
        XCTAssertEqual(fixture.calendar.addedEvents, [try XCTUnwrap(fixture.model.finalEvent)])

        fixture.model.acknowledgeCalendarAdd()
        XCTAssertEqual(fixture.model.calendarAdd, .idle)

        for result in [DeviceCalendarAddResult.accessDenied, .failed] {
            fixture.calendar.eventAdder = { _ in result }
            await fixture.model.addFinalTimeToCalendar()?.value
            XCTAssertEqual(fixture.model.calendarAdd, .finished(result))
            fixture.model.acknowledgeCalendarAdd()
        }
    }

    func testAddRunsOnceAtATimeAndItsResultIsDroppedAfterTheScreenLeaves() async {
        let fixture = await finalizedFixture()
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "add started")
        fixture.calendar.eventAdder = { _ in
            await withCheckedContinuation {
                release = $0
                started.fulfill()
            }
            return .added
        }
        guard let task = fixture.model.addFinalTimeToCalendar() else { return XCTFail("Add did not start") }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(fixture.model.calendarAdd, .adding)
        XCTAssertNil(fixture.model.addFinalTimeToCalendar())

        fixture.model.suspend()
        XCTAssertNotNil(release)
        release?.resume()
        await task.value

        // The stale task neither reports its result nor clears the state; the next visit does.
        XCTAssertEqual(fixture.model.calendarAdd, .adding)
        fixture.calendar.eventAdder = nil
        await fixture.model.load()
        XCTAssertEqual(fixture.model.calendarAdd, .idle)
        await fixture.model.addFinalTimeToCalendar()?.value
        XCTAssertEqual(fixture.model.calendarAdd, .finished(.added))
    }

    // MARK: - Leaving

    func testMemberLeavesAnOpenPollAndItsAnswersAndDraftAreGone() async {
        let fixture = fixture()
        var left: [UUID] = []
        fixture.polls.leaver = { left.append($0) }
        await fixture.model.load()
        XCTAssertTrue(fixture.model.offersLeave)
        fixture.model.setResponse(.available, for: fixture.options[0].id)
        fixture.model.updateComment("Unsent draft")

        await fixture.model.leave()?.value

        XCTAssertEqual(left, [fixture.poll.id])
        XCTAssertTrue(fixture.model.hasLeftPoll)
        XCTAssertNil(fixture.model.myParticipant)
        XCTAssertFalse(fixture.model.participants.contains { $0.id == fixture.participant.id })
        XCTAssertFalse(fixture.model.responses.contains { $0.participantId == fixture.participant.id })
        XCTAssertTrue(fixture.model.editor.responses.isEmpty)
        XCTAssertEqual(fixture.model.editor.comment, "")
        XCTAssertFalse(fixture.model.offersLeave)
        XCTAssertFalse(fixture.model.isChangingPoll)

        // A later visit must not restore the discarded draft.
        fixture.model.suspend()
        let reopened = PollDetailModel(pollId: fixture.poll.id, auth: fixture.auth, polls: fixture.polls,
                                       calendar: fixture.calendar, clock: .fixed(now))
        await reopened.load()
        XCTAssertNil(reopened.editor.responses[fixture.options[0].id])
        XCTAssertEqual(reopened.editor.comment, "")
    }

    func testOwnerLeavesAsAParticipantAndKeepsThePoll() async {
        let fixture = fixture(creatorId: account)
        fixture.polls.leaver = { _ in }
        await fixture.model.load()
        await fixture.model.leave()?.value
        XCTAssertFalse(fixture.model.hasLeftPoll)
        XCTAssertEqual(fixture.model.poll?.id, fixture.poll.id)
        XCTAssertNil(fixture.model.myParticipant)
        XCTAssertTrue(fixture.model.isCreator)
    }

    func testClosedAndPastDuePollsCannotBeLeft() async {
        for fixture in [fixture(status: .closed), fixture(closesAt: now.addingTimeInterval(-60)),
                        fixture(status: .closed, finalized: true)] {
            fixture.polls.leaver = { _ in XCTFail("A closed poll must not be left") }
            await fixture.model.load()
            XCTAssertNotNil(fixture.model.myParticipant)
            XCTAssertFalse(fixture.model.offersLeave)
            XCTAssertNil(fixture.model.leave())
        }
    }

    func testRejectedLeaveKeepsTheMembershipAndExplainsWhy() async {
        let fixture = fixture()
        fixture.polls.leaver = { _ in throw PollError.cannotLeaveClosedPoll }
        await fixture.model.load()
        await fixture.model.leave()?.value
        XCTAssertEqual(fixture.model.leaveError, PollError.cannotLeaveClosedPoll.errorDescription)
        XCTAssertNil(fixture.model.actionError, "A leave failure must not read as another command's failure")
        XCTAssertEqual(fixture.model.myParticipant?.id, fixture.participant.id)
        XCTAssertFalse(fixture.model.hasLeftPoll)
        XCTAssertFalse(fixture.model.isChangingPoll)

        fixture.polls.leaver = { _ in throw URLError(.notConnectedToInternet) }
        await fixture.model.leave()?.value
        XCTAssertEqual(fixture.model.leaveError, "Leaving could not be confirmed. Tap Leave Poll to try again.")
        XCTAssertTrue(fixture.model.canLeave)

        fixture.polls.leaver = { _ in }
        await fixture.model.leave()?.value
        XCTAssertNil(fixture.model.leaveError)
    }

    func testASecondTapWhileLeavingSendsNothingAndALateResultIsDropped() async {
        let fixture = fixture()
        var release: CheckedContinuation<Void, Error>?
        let started = expectation(description: "Leave dispatched")
        fixture.polls.leaver = { _ in try await withCheckedThrowingContinuation { release = $0; started.fulfill() } }
        await fixture.model.load()
        let leaving = fixture.model.leave()
        await fulfillment(of: [started], timeout: 5)
        XCTAssertNil(fixture.model.leave(), "A second tap must not dispatch another leave")
        XCTAssertNil(fixture.model.save())
        XCTAssertTrue(fixture.model.isLeaving)
        fixture.model.suspend()
        XCTAssertFalse(fixture.model.isLeaving)
        release?.resume()
        await leaving?.value
        XCTAssertFalse(fixture.model.hasLeftPoll)
    }

    func testALeaveThatCommitsAfterTheScreenClosesStillForgetsTheDraft() async {
        let fixture = fixture()
        var release: CheckedContinuation<Void, Error>?
        let started = expectation(description: "Leave dispatched")
        fixture.polls.leaver = { _ in try await withCheckedThrowingContinuation { release = $0; started.fulfill() } }
        await fixture.model.load()
        fixture.model.setResponse(.available, for: fixture.options[0].id)
        fixture.model.updateComment("Unsent draft")
        let leaving = fixture.model.leave()
        await fulfillment(of: [started], timeout: 5)
        fixture.model.suspend()
        release?.resume()
        await leaving?.value

        let reopened = PollDetailModel(pollId: fixture.poll.id, auth: fixture.auth, polls: fixture.polls,
                                       calendar: fixture.calendar, clock: .fixed(now))
        await reopened.load()
        XCTAssertNil(reopened.editor.responses[fixture.options[0].id])
        XCTAssertEqual(reopened.editor.comment, "")
    }

    func testARetryLeftFromAnEarlierMembershipDoesNotAttachToTheRejoinedOne() async {
        let fixture = fixture()
        await fixture.model.load()
        fixture.model.setResponse(.available, for: fixture.options[0].id)
        fixture.polls.availabilitySaver = { _ in throw URLError(.networkConnectionLost) }
        await fixture.model.save()?.value
        fixture.model.suspend()

        // The membership ended elsewhere (for example a leave whose reply was lost), then the
        // account rejoined with a new participant row.
        let rejoined = PollParticipant(pollId: fixture.poll.id, userId: account)
        fixture.polls.detailLoader = { _ in
            PollDetail(poll: fixture.poll, timeOptions: fixture.options, participants: [rejoined], responses: [])
        }
        fixture.polls.availabilityLoader = { pollId, participantId, _ in
            AvailabilitySnapshot(participantId: participantId, pollId: pollId, version: 1, comment: nil, responses: [], submittedAt: nil)
        }
        let reopened = PollDetailModel(pollId: fixture.poll.id, auth: fixture.auth, polls: fixture.polls,
                                       calendar: fixture.calendar, clock: .fixed(now))
        await reopened.load()
        XCTAssertEqual(reopened.myParticipant?.id, rejoined.id)
        XCTAssertEqual(reopened.editor.saved?.participantId, rejoined.id)
        XCTAssertNil(reopened.editor.responses[fixture.options[0].id])
        XCTAssertTrue(reopened.editor.isSaved)
    }
}
