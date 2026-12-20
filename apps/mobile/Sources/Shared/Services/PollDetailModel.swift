import Foundation

/// Where one participant stands on one time option in the results.
public enum ResponseOutcome: Hashable, Sendable {
    case answered(AvailabilityStatus)
    /// The participant left the option blank.
    case noResponse
}

/// Where a poll's participants stand on one time option.
public struct ResponseSummary: Equatable, Sendable {
    public let available: Int
    public let maybe: Int
    public let unavailable: Int
    /// Participants who left the option blank, including those who answered nothing.
    public let noResponse: Int

    public init(available: Int, maybe: Int, unavailable: Int, noResponse: Int) {
        self.available = available
        self.maybe = maybe
        self.unavailable = unavailable
        self.noResponse = noResponse
    }

    /// Counts `participants` for `optionId`: each falls in exactly one bucket, so the four counts
    /// add up to the participant count. Responses from anyone not among them are ignored, and a
    /// participant's last response wins.
    public init(optionId: UUID, participants: [PollParticipant], responses: [AvailabilityResponse]) {
        let roster = Set(participants.map(\.id))
        let answers = Self.answers(to: optionId, from: roster, responses: responses)
        let count = { (status: AvailabilityStatus) in answers.values.count { $0 == status } }
        self.init(
            available: count(.available),
            maybe: count(.maybe),
            unavailable: count(.unavailable),
            noResponse: roster.count - answers.count
        )
    }

    /// Each of `roster`'s answers to `optionId`, by participant. A participant's last response wins.
    static func answers(to optionId: UUID, from roster: Set<UUID>, responses: [AvailabilityResponse]) -> [UUID: AvailabilityStatus] {
        Dictionary(
            responses
                .filter { $0.timeOptionId == optionId && roster.contains($0.participantId) }
                .map { ($0.participantId, $0.status) },
            uniquingKeysWith: { _, last in last })
    }
}

/// How close a poll's response deadline is.
public enum ResponseDeadlineStatus: Equatable, Sendable {
    case open
    case closingSoon
    case pastDue
}

/// Progress of adding a finalized poll's meeting to the device calendar.
public enum CalendarAddState: Equatable, Sendable {
    case idle
    case adding
    /// Stays until the screen acknowledges it with `acknowledgeCalendarAdd()`.
    case finished(DeviceCalendarAddResult)
}

/// One visit to a poll's detail screen: it loads the poll for the signed-in account, edits that
/// account's availability, checks the device and Google calendars, runs the join, save, close
/// and finalize commands, and adds the final time to the device calendar.
///
/// A load that proceeds starts a new visit and `suspend()` ends one. A result applies only while the
/// visit and account that started it are still current, so a reply that arrives after the
/// account changes or the screen leaves is dropped.
@MainActor
@Observable
public final class PollDetailModel {
    public static let maxCommentLength = 500

    public let pollId: UUID
    public let editor = AvailabilityEditor()
    public private(set) var poll: Poll?
    public private(set) var timeOptions: [PollTimeOption] = []
    public private(set) var participants: [PollParticipant] = []
    public private(set) var responses: [AvailabilityResponse] = []
    public private(set) var actionError: String?
    public private(set) var editError: String?
    public private(set) var commentError: String?
    public private(set) var calendarAdd = CalendarAddState.idle
    public private(set) var calendarCheck = CalendarCheckResult.none
    /// The device calendar events behind each busy option, for the conflict line under it.
    public private(set) var conflictEvents: [UUID: [CalendarConflict]] = [:]
    public private(set) var isCheckingCalendar = false
    public private(set) var requiresMembership = false
    public private(set) var isLoading = true
    public private(set) var isSelectingFinalDate = false
    public private(set) var isChangingPoll = false
    /// Set once the account leaves a poll it does not own. The poll drops out of its list, so
    /// the screen closes.
    public private(set) var hasLeftPoll = false
    /// Why the last leave failed, shown with the Leave Poll button rather than with other commands.
    public private(set) var leaveError: String?
    public private(set) var isLeaving = false
    /// The options answered in the stack on this visit, most recent last, for Undo.
    public private(set) var answerHistory: [UUID] = []
    /// Whether the stack was finished on this visit, rather than answers coming back saved.
    public private(set) var finishedThisVisit = false

    private let auth: any AuthServiceProtocol
    private let polls: any PollServiceProtocol
    private let calendar: any CalendarServiceProtocol
    private let clock: AppClock
    private var generation: UInt64 = 0
    private var myParticipantId: UUID?
    /// The account the displayed data belongs to; nil until cached detail is restored or a load starts.
    private var displayed: Visit?

    private struct Visit {
        let accountId: UUID?
    }

    public init(
        pollId: UUID, auth: any AuthServiceProtocol, polls: any PollServiceProtocol,
        calendar: any CalendarServiceProtocol, clock: AppClock
    ) {
        self.pollId = pollId
        self.auth = auth
        self.polls = polls
        self.calendar = calendar
        self.clock = clock
        if let cached = polls.cachedPollDetail(id: pollId) {
            displayed = Visit(accountId: auth.currentUserId)
            applyDetail(cached)
        }
    }

    // MARK: - Derived state

    /// Whether the loaded data belongs to the signed-in account.
    public var displaysCurrentAccount: Bool {
        guard let displayed else { return false }
        return displayed.accountId == auth.currentUserId
    }

    /// The account's calendar conflict window, from the profile every device shares.
    public var conflictWindow: ConflictWindow { auth.profile?.conflictWindow ?? .none }

    /// Whether the screen should show its loading state rather than poll content.
    public var showsLoading: Bool { (isLoading && poll == nil) || !displaysCurrentAccount }

    public var loadError: String? { polls.pollDetailErrors[pollId] }
    public var calendarError: String? { calendar.googleCalendarError }

    /// The signed-in account's entry in `participants`, once it has joined.
    public var myParticipant: PollParticipant? {
        myParticipantId.flatMap { id in participants.first { $0.id == id } }
    }

    /// The meeting to add to the device calendar, once the poll has a final time.
    public var finalEvent: DeviceCalendarEvent? {
        poll.flatMap { DeviceCalendarEvent(finalTimeOf: $0, options: timeOptions) }
    }

    /// The option the host picked, for its counts on the "It's set" card.
    public var finalOption: PollTimeOption? {
        guard let start = poll?.selectedStartTime, let end = poll?.selectedEndTime else { return nil }
        return timeOptions.first { $0.startTime == start && $0.endTime == end }
    }

    public var isCreator: Bool {
        poll?.creatorId == auth.currentUserId
    }

    /// Whether the poll still accepts availability: active, before its deadline and not
    /// reported closed by a save.
    public var acceptsResponses: Bool {
        guard let poll else { return false }
        return poll.status == .active && deadlineStatus != .pastDue && !editor.isClosed
    }

    /// Whether the signed-in participant can change their draft now.
    public var canEditAvailability: Bool {
        myParticipant != nil && editor.saved != nil && acceptsResponses && !isChangingPoll && !isLoading && !editor.isSaving && !editor.isLoading
    }

    public var canMutatePoll: Bool { !isLoading && !isChangingPoll && !editor.isSaving && displaysCurrentAccount }

    /// Only a participant of an open poll can leave it.
    public var offersLeave: Bool { myParticipant != nil && acceptsResponses && displaysCurrentAccount }

    /// Whether a leave can start now, rather than waiting for another command to finish.
    public var canLeave: Bool { offersLeave && canMutatePoll }

    /// Whether the draft answers at least one time option and differs from what is saved, so a
    /// submit would send something new. A save that failed leaves the draft unsaved, so a retry
    /// stays possible.
    public var hasResponseToSubmit: Bool {
        !editor.responses.isEmpty && !editor.isSaved
    }

    public var canSave: Bool {
        canEditAvailability && !editor.needsConflictReview && hasResponseToSubmit
    }

    /// Nil when the poll has no deadline. The deadline instant itself is past due, and closing
    /// soon means within 24 hours.
    public var deadlineStatus: ResponseDeadlineStatus? {
        guard let closesAt = poll?.closesAt else { return nil }
        let remaining = closesAt.timeIntervalSince(clock.now)
        if remaining <= 0 { return .pastDue }
        return remaining < 24 * 60 * 60 ? .closingSoon : .open
    }

    /// Time options with the most yes, then most maybe, then fewest no first, so a blank ranks
    /// above a conflict; ties go to the earliest start.
    public var rankedTimeOptions: [PollTimeOption] {
        GroupResults.rank(timeOptions, participants: participants, responses: responses).map(\.option)
    }

    public func responseSummary(for optionId: UUID) -> ResponseSummary {
        ResponseSummary(optionId: optionId, participants: participants, responses: responses)
    }

    /// The option the results call the best day: the first ranked, as long as someone can make
    /// it. With no yes anywhere there is no best day to point at.
    public var bestOptionId: UUID? {
        guard let first = rankedTimeOptions.first, responseSummary(for: first.id).available > 0 else { return nil }
        return first.id
    }

    /// The Results tab's heat map, laid out from `calendar`'s first weekday and zone. Nil when there
    /// are no options, or when an option runs past midnight there, so only the list can show it.
    public func resultsCalendar(calendar: Calendar = .current) -> ResultsCalendar? {
        ResultsCalendar(
            entries: timeOptions.map { ResultsCalendar.Entry(option: $0, summary: responseSummary(for: $0.id)) },
            rosterCount: participants.count,
            pollTimeZone: poll?.timezone,
            calendar: calendar)
    }

    /// Everyone who said yes to an option, in roster order.
    public func yesNames(for optionId: UUID) -> [String] {
        let answers = ResponseSummary.answers(to: optionId, from: Set(participants.map(\.id)), responses: responses)
        return participants.filter { answers[$0.id] == .available }.map(\.displayName)
    }

    /// Whether the host may pick the day, or pick another: their own poll, while it is open or
    /// closed. Picking closes the poll.
    public var canPickDay: Bool {
        guard let status = poll?.status else { return false }
        return isCreator && displaysCurrentAccount && (status == .active || status == .closed)
    }

    public func isCurrentUser(_ participant: PollParticipant) -> Bool {
        participant.userId == auth.currentUserId
    }

    // MARK: - Visit lifecycle

    /// Shows the account's complete persisted detail immediately, then refreshes stale data,
    /// loads saved availability and checks calendars without hiding the poll.
    public func load(forceRefresh: Bool = false) async {
        guard !displaysCurrentAccount || (!isChangingPoll && !editor.isSaving) else { return }
        isChangingPoll = false
        requiresMembership = false
        generation &+= 1
        let generation = generation
        let account = auth.currentUserId
        displayed = Visit(accountId: account)
        editor.selectAccount(account, pollId: pollId)
        poll = nil; timeOptions = []; participants = []; responses = []; myParticipantId = nil
        calendarCheck = .none; conflictEvents = [:]; isCheckingCalendar = false; actionError = nil; commentError = nil
        leaveError = nil
        calendarAdd = .idle
        isSelectingFinalDate = false
        if let cached = polls.cachedPollDetail(id: pollId) { applyDetail(cached) }
        isLoading = true
        defer { if generation == self.generation { isLoading = false } }
        let detail = await polls.loadPollDetail(id: pollId, forceRefresh: forceRefresh)
        guard isCurrent(generation, account) else { return }
        guard let detail else {
            requiresMembership = polls.pollsRequiringMembership.contains(pollId)
            poll = nil; timeOptions = []; participants = []; responses = []; myParticipantId = nil
            return
        }
        applyDetail(detail)
        isLoading = false
        if let participant = myParticipant {
            await editor.load(pollId: pollId, participantId: participant.id, using: polls)
            guard isCurrent(generation, account) else { return }
            applySavedSnapshot()
        }
        await calendar.refreshGoogleCalendarConnection()
        guard isCurrent(generation, account) else { return }
        await checkCalendar(generation: generation, account: account)
    }

    private func applyDetail(_ detail: PollDetail) {
        poll = detail.poll
        timeOptions = detail.timeOptions
        participants = detail.participants
        responses = detail.responses
        myParticipantId = auth.currentUserId.flatMap { account in
            participants.first { $0.userId == account }?.id
        }
    }

    /// Ends the visit. The editor keeps its draft for the next one.
    public func suspend() {
        isChangingPoll = false
        isLeaving = false
        editor.suspend()
        generation &+= 1
    }

    // MARK: - Editing

    public func setResponse(_ status: AvailabilityStatus, for optionId: UUID) {
        editor.responses[optionId] = status
    }

    /// The current time, for labels that depend on it such as a date's year.
    public var now: Date { clock.now }

    /// Keeps the comment within the length limit; a longer value is rejected with an error.
    public func updateComment(_ value: String) {
        if value.count <= Self.maxCommentLength {
            editor.comment = value
            commentError = nil
        } else {
            commentError = Self.commentTooLong
        }
    }

    // MARK: - Answering by swiping

    /// Whether the viewer answers this poll now: a participant while the poll takes answers.
    public var isAnswering: Bool { myParticipant != nil && acceptsResponses && displaysCurrentAccount }

    /// Only the host switches between answers and results; anyone else who answers gets the
    /// stack, then their answers, with the group results a screen away.
    public var showsTabs: Bool { isCreator || !isAnswering }

    /// Whether the participant has answers saved from an earlier visit or this one.
    public var hasSavedResponse: Bool { !(editor.saved?.responses.isEmpty ?? true) }

    /// The options still to answer, top card first.
    public var stack: [UUID] {
        SwipePoll.stackOrder(
            options: timeOptions.map(\.id), answered: Set(editor.responses.keys), stored: editor.stackOrder)
    }

    /// Whether the screen shows the card stack: there are options to answer and saved answers
    /// have loaded, so finishing can save.
    public var isInStack: Bool { isAnswering && editor.saved != nil && !stack.isEmpty }

    /// Coming back to answers saved on an earlier visit, rather than finishing the stack now.
    public var isReturning: Bool { hasSavedResponse && !finishedThisVisit }

    public var answeredCount: Int { timeOptions.count { editor.responses[$0.id] != nil } }

    /// How many answers and comment differ from what is saved, once there is a saved response.
    public var unsavedChangeCount: Int {
        guard hasSavedResponse, let saved = editor.saved else { return 0 }
        return SwipePoll.unsavedChangeCount(
            draft: editor.responses, saved: editor.savedResponses, draftComment: editor.comment, savedComment: saved.comment)
    }

    /// Whether the participant can change answers now. Edits made while a save runs stay a draft.
    public var canChangeAnswers: Bool {
        isAnswering && editor.saved != nil && !editor.isLoading && !isChangingPoll && !isLoading
    }

    /// Whether Update can send the draft now.
    public var canUpdateResponse: Bool {
        canChangeAnswers && !editor.isSaving && !editor.needsConflictReview && unsavedChangeCount > 0
    }

    /// Whether the last answer in the stack can be taken back.
    public var canUndoAnswer: Bool { isInStack && !answerHistory.isEmpty }

    /// The host's name, for the comment field and the results footer.
    public var hostName: String {
        participants.first { $0.userId == poll?.creatorId }?.displayName ?? String(localized: "the host")
    }

    /// Records the top card's answer. Answering the last card saves the whole response in one
    /// call, with no submit step, and returns that save.
    @discardableResult
    public func answerTop(_ status: AvailabilityStatus) -> Task<Void, Never>? {
        guard canChangeAnswers, let top = stack.first else { return nil }
        editor.responses[top] = status
        editor.stackOrder = stack
        answerHistory.append(top)
        guard stack.isEmpty else { return nil }
        finishedThisVisit = true
        return save()
    }

    /// Takes back the last answer, putting its card back on top. Returns that option.
    @discardableResult
    public func undoLastAnswer() -> UUID? {
        guard canUndoAnswer, let last = answerHistory.popLast() else { return nil }
        let rest = stack
        editor.responses[last] = nil
        editor.stackOrder = [last] + rest
        return last
    }

    /// Moves the top card to the bottom. Returns false when it is the last card.
    @discardableResult
    public func skipTop() -> Bool {
        let order = stack
        guard isInStack, order.count > 1 else { return false }
        editor.stackOrder = SwipePoll.skipped(order)
        return true
    }

    /// Changes one answer on the finished screen; the change stays a draft until Update.
    public func pick(_ status: AvailabilityStatus, for optionId: UUID) {
        guard canChangeAnswers else { return }
        editor.responses[optionId] = status
    }

    /// Sends the draft as one call. The view shows "Response updated" once it saves.
    @discardableResult
    public func updateResponse() -> Task<Void, Never>? {
        guard canUpdateResponse else { return nil }
        return save()
    }

    /// Drops the draft's changes. Nothing is sent.
    public func discardChanges() { editor.revert() }

    /// After answers changed on another device: saves this device's draft over them.
    @discardableResult
    public func keepMine() -> Task<Void, Never>? {
        guard let participant = myParticipant else { return nil }
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in
                await self.editor.load(
                    pollId: self.pollId, participantId: participant.id, preservingDraft: true, using: self.polls)
                guard generation == self.generation, self.editor.saved != nil, !self.editor.needsConflictReview else { return }
                await self.editor.save(pollId: self.pollId, participantId: participant.id, using: self.polls)
            },
            onSuccess: { _ in self.applySavedSnapshot() },
            isCurrent: { generation == self.generation }
        )
    }

    /// After answers changed on another device: drops this device's draft for them.
    @discardableResult
    public func useLatest() -> Task<Void, Never>? {
        guard let participant = myParticipant else { return nil }
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in
                await self.editor.load(pollId: self.pollId, participantId: participant.id, using: self.polls)
                guard generation == self.generation else { return }
                self.editor.revert()
            },
            onSuccess: { _ in self.applySavedSnapshot() },
            isCurrent: { generation == self.generation }
        )
    }

    /// The save leaving the screen starts when the participant has unsaved changes, for the app
    /// to finish after the screen is gone. Nil when there is nothing to save.
    public func leaveSave() -> LeaveSave? {
        guard isAnswering, !isInStack, unsavedChangeCount > 0, !editor.isSaving, !editor.needsConflictReview,
            let previous = editor.saved, let participant = myParticipant, let account = auth.currentUserId,
            let request = editor.saveRequest(pollId: pollId, participantId: participant.id)
        else { return nil }
        let identity = editor.beginLeaveSave()
        return LeaveSave(request: request, previous: previous, accountId: account) { [weak self] result in
            guard let self else { return }
            editor.finishLeaveSave(result, sent: request, identity: identity)
            applySavedSnapshot()
        }
    }

    /// The card shown for an option's calendar: hidden with no calendar connected.
    public func cardCalendar(for optionId: UUID) -> CardCalendar {
        guard calendar.isEnabled else { return .hidden }
        if isCheckingCalendar && calendarCheck == .none { return .loading }
        if calendarCheck.busyIds.contains(optionId) {
            let apple = (conflictEvents[optionId] ?? []).map { event in
                CardCalendar.Row(
                    title: event.title,
                    detail: String(localized: "Apple Calendar · \(Self.range(event.start, event.end, allDay: event.isAllDay))"))
            }
            let google = (calendarCheck.googleBusy[optionId] ?? []).map { interval in
                CardCalendar.Row(
                    title: String(localized: "Busy"),
                    detail: String(localized: "Google Calendar · \(Self.range(interval.start, interval.end, allDay: false))"))
            }
            let googleBusy = calendarCheck.busySources[optionId]?.contains(.googleCalendar) == true
            let rows = apple + (google.isEmpty && googleBusy
                ? [CardCalendar.Row(title: String(localized: "Busy"), detail: String(localized: "Google Calendar"))] : google)
            return .busy(rows)
        }
        if calendarCheck.uncheckedIds.contains(optionId) { return .unchecked }
        if !calendarCheck.checkedSources.isEmpty { return .free }
        // No result yet: shimmer only while one is on its way, never for a check that won't come.
        return isCheckingCalendar || isLoading ? .loading : .hidden
    }

    /// "7 – 8:30 PM" in the device's zone, or "All day".
    private static func range(_ start: Date, _ end: Date, allDay: Bool) -> String {
        allDay ? String(localized: "All day") : (start..<max(start, end)).formatted(.interval.hour().minute())
    }

    // MARK: - Commands

    public func retryCalendarCheck() async {
        await checkCalendar(generation: generation, account: auth.currentUserId)
    }

    /// Reloads the participant's saved availability, keeping the current draft.
    @discardableResult
    public func reloadSavedResponses() -> Task<Void, Never>? {
        guard let participant = myParticipant else { return nil }
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in
                await self.editor.load(
                    pollId: self.pollId, participantId: participant.id, preservingDraft: true, using: self.polls)
            },
            onSuccess: { _ in self.applySavedSnapshot() },
            isCurrent: { generation == self.generation && self.displaysCurrentAccount }
        )
    }

    @discardableResult
    public func join() -> Task<Void, Never>? {
        guard canMutatePoll else { return nil }
        isChangingPoll = true
        let generation = generation
        return auth.performSessionTask(
            operation: { scope in
                let participant = try await self.polls.joinPoll(pollId: self.pollId, anonymousName: nil)
                try scope.checkCancellation()
                let needsDetail = self.poll == nil
                if needsDetail {
                    let detail = await self.polls.loadPollDetail(id: self.pollId, forceRefresh: true)
                    try scope.checkCancellation()
                    guard let detail else { throw PollError.pollNotFound }
                    self.applyDetail(detail)
                    self.requiresMembership = false
                }
                if !self.participants.contains(where: { $0.id == participant.id }) {
                    self.participants.append(participant)
                }
                self.myParticipantId = participant.id
                await self.editor.load(pollId: self.pollId, participantId: participant.id, using: self.polls)
                if needsDetail {
                    try scope.checkCancellation()
                    await self.calendar.refreshGoogleCalendarConnection()
                    try scope.checkCancellation()
                    await self.checkCalendar(generation: generation, account: self.auth.currentUserId)
                }
            },
            onSuccess: { _ in
                self.applySavedSnapshot()
                self.actionError = nil
            },
            onFailure: { error in
                self.actionError = (error as? PollError)?.errorDescription
                    ?? String(localized: "The poll could not be joined. Reload the poll and try again.")
            },
            onCompletion: { self.isChangingPoll = false },
            isCurrent: { generation == self.generation }
        )
    }

    /// Removes the account's membership with its answers and comment. The owner stays on the
    /// poll and can rejoin; for anyone else the poll drops out of their list and `hasLeftPoll`
    /// closes the screen.
    @discardableResult
    public func leave() -> Task<Void, Never>? {
        guard canLeave, let participant = myParticipant, let account = auth.currentUserId else { return nil }
        isChangingPoll = true
        isLeaving = true
        leaveError = nil
        let generation = generation
        let ownsPoll = isCreator
        return auth.performSessionTask(
            operation: { _ in
                try await self.polls.leavePoll(pollId: self.pollId, participantId: participant.id)
                // The screen may have closed while waiting; its stored draft must not outlive the leave.
                AvailabilityEditor.forgetRecovery(accountId: account, pollId: self.pollId)
            },
            onSuccess: { _ in
                self.editor.discard()
                self.participants.removeAll { $0.id == participant.id }
                self.responses.removeAll { $0.participantId == participant.id }
                self.myParticipantId = nil
                if !ownsPoll { self.hasLeftPoll = true }
            },
            onFailure: { error in
                self.leaveError = (error as? PollError)?.errorDescription
                    ?? String(localized: "Leaving could not be confirmed. Tap Leave Poll to try again.")
            },
            onCompletion: { self.isChangingPoll = false; self.isLeaving = false },
            isCurrent: { generation == self.generation }
        )
    }

    @discardableResult
    public func save() -> Task<Void, Never>? {
        guard canSave, let participant = myParticipant, validateComment(), acceptsResponses else { return nil }
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in
                await self.editor.save(pollId: self.pollId, participantId: participant.id, using: self.polls)
            },
            onSuccess: { _ in if self.editor.didSave { self.applySavedSnapshot() } },
            isCurrent: { generation == self.generation }
        )
    }

    public func clearEditError() { editError = nil }

    @discardableResult
    public func updatePoll(_ draft: PollEditDraft, onSaved: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard canMutatePoll, isCreator, draft.pollId == pollId, draft.creatorId == auth.currentUserId,
              draft.hasChanges else { return nil }
        editError = draft.validationError(now: clock.now)
        guard editError == nil else { return nil }
        isChangingPoll = true
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in try await self.polls.updatePoll(draft) },
            onSuccess: { poll in
                self.poll = poll
                if poll.status == .active, poll.closesAt.map({ $0 > self.clock.now }) ?? true {
                    self.editor.resumeResponses()
                }
                self.actionError = nil
                onSaved()
            },
            onFailure: { _ in
                self.editError = String(localized: "Your changes could not be saved. Try again, or cancel and reload the poll.")
            },
            onCompletion: { self.isChangingPoll = false },
            isCurrent: { generation == self.generation }
        )
    }

    @discardableResult
    public func close() -> Task<Void, Never>? {
        guard canMutatePoll else { return nil }
        isChangingPoll = true
        let generation = generation
        return auth.performSessionTask(
            operation: { _ in try await self.polls.updatePollStatus(pollId: self.pollId, status: .closed) },
            onSuccess: { _ in
                self.poll?.status = .closed
                self.actionError = nil
            },
            onFailure: { _ in self.actionError = "The poll status could not be changed. Try again." },
            onCompletion: { self.isChangingPoll = false },
            isCurrent: { generation == self.generation }
        )
    }

    @discardableResult
    public func finalize(with option: PollTimeOption) -> Task<Void, Never>? {
        guard canMutatePoll, !isSelectingFinalDate else { return nil }
        isChangingPoll = true
        let generation = generation
        isSelectingFinalDate = true
        return auth.performSessionTask(
            operation: { _ in try await self.polls.finalizePoll(pollId: self.pollId, timeOptionId: option.id) },
            onSuccess: { finalized in
                self.poll = finalized
                self.actionError = nil
            },
            onFailure: { _ in
                self.actionError = "The day could not be picked. Reload the poll and try again."
            },
            onCompletion: { self.isSelectingFinalDate = false; self.isChangingPoll = false },
            isCurrent: { generation == self.generation }
        )
    }

    /// Adds `finalEvent` to the device calendar. Does nothing before the poll has a final time
    /// or while an earlier add is still running.
    @discardableResult
    public func addFinalTimeToCalendar() -> Task<Void, Never>? {
        guard let event = finalEvent, calendarAdd != .adding else { return nil }
        let generation = generation
        calendarAdd = .adding
        return auth.performSessionTask(
            operation: { _ in await self.calendar.addEventToCalendar(event) },
            onSuccess: { result in self.calendarAdd = .finished(result) },
            onCompletion: { if self.calendarAdd == .adding { self.calendarAdd = .idle } },
            isCurrent: { generation == self.generation }
        )
    }

    /// Clears a finished add once the screen has shown its result.
    public func acknowledgeCalendarAdd() {
        if case .finished = calendarAdd { calendarAdd = .idle }
    }

    /// The device calendar events behind a busy option, for the conflict screen.
    public func calendarConflicts(for option: PollTimeOption) async -> [CalendarConflict] {
        await calendar.deviceConflicts(for: option, pollTimeZone: poll?.timezone, window: calendarCheck.window)
    }

    // MARK: - Private

    private static var commentTooLong: String {
        "Comment must be \(maxCommentLength) characters or less"
    }

    private func isCurrent(_ generation: UInt64, _ account: UUID?) -> Bool {
        generation == self.generation && account == auth.currentUserId && !Task.isCancelled
    }

    private func checkCalendar(generation: UInt64, account: UUID?) async {
        // The service returns an empty result when no source is enabled, which clears a stale banner on retry.
        guard let poll, !timeOptions.isEmpty, !isCheckingCalendar else { return }
        isCheckingCalendar = true
        defer { if generation == self.generation { isCheckingCalendar = false } }
        // The guard above drops a request made during this check, so a window that changed while it
        // ran is checked here instead of left on the old answer.
        var window: ConflictWindow
        repeat {
            window = conflictWindow
            guard await checkCalendar(poll: poll, window: window, generation: generation, account: account)
            else { return }
        } while window != conflictWindow
    }

    /// Returns false when the screen moved on to another poll load or account before the check finished.
    private func checkCalendar(poll: Poll, window: ConflictWindow, generation: UInt64, account: UUID?) async -> Bool {
        let result = await calendar.checkConflicts(for: timeOptions, pollTimeZone: poll.timezone, window: window)
        guard isCurrent(generation, account) else { return false }
        calendarCheck = result
        var conflicts: [UUID: [CalendarConflict]] = [:]
        for option in timeOptions where result.busySources[option.id]?.contains(.appleCalendar) == true {
            conflicts[option.id] = await calendar.deviceConflicts(
                for: option, pollTimeZone: poll.timezone, window: window)
            guard isCurrent(generation, account) else { return false }
        }
        // Conflicts are information on the cards; they never answer for the participant.
        conflictEvents = conflicts
        return true
    }

    private func applySavedSnapshot() {
        guard let snapshot = editor.saved, snapshot.pollId == pollId else { return }
        responses.removeAll { $0.participantId == snapshot.participantId }
        responses += snapshot.availabilityResponses
        if let index = participants.firstIndex(where: { $0.id == snapshot.participantId }) {
            participants[index].comment = snapshot.comment
            participants[index].submittedAt = snapshot.submittedAt
        }
    }

    private func validateComment() -> Bool {
        if editor.comment.count > Self.maxCommentLength {
            commentError = Self.commentTooLong
            return false
        }
        commentError = nil
        return true
    }
}
