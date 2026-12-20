import SwiftUI
import Shared

struct PollDetailView: View {
    let pollId: UUID
    @Environment(\.authService) private var authService
    @Environment(\.pollService) private var pollService
    @Environment(\.calendarService) private var calendarService
    @Environment(\.appClock) private var clock

    var body: some View {
        // The screen keeps the first model it receives, so a new poll gets a new screen.
        PollDetailScreen(
            model: PollDetailModel(
                pollId: pollId, auth: authService, polls: pollService, calendar: calendarService, clock: clock))
            .id(pollId)
    }
}

private struct PollDetailScreen: View {
    private enum PollTab: Hashable {
        case answers, results
    }

    @State private var model: PollDetailModel
    @State private var showClosePollAlert = false
    @State private var showSelectFinalDateAlert = false
    @State private var finalTimeOption: PollTimeOption?
    @State private var selectedTimeOption: PollTimeOption?
    @State private var conflictOption: PollTimeOption?
    @State private var showParticipants = false
    @State private var showShareCode = false
    @State private var showEditPoll = false
    /// The tab the viewer picked; until then, someone who can answer starts on their answers.
    @State private var chosenTab: PollTab?
    /// The host reopened the results to pick another day.
    @State private var isChangingDay = false
    /// Whether the Results tab shows the options past the leading few.
    @State private var showsMoreResults = false
    /// List or heat map on the Results tab, kept on the device.
    @AppStorage("pollResultsLayout") private var resultsLayout = ResultsLayout.calendar
    /// The day the heat map's card shows, once the viewer taps one.
    @State private var selectedResultsDay: CalendarDay?
    @State private var showGroupResults = false
    /// Whether this visit loaded the poll, so returning from Group results doesn't reload it.
    @State private var hasLoaded = false
    /// "Response updated" shows for a moment after Update saves.
    @State private var showsUpdated = false
    /// What the bars show while answering, changed inside an animation so the items move in and out
    /// rather than pop. It follows `answerBarTarget`.
    @State private var answerBar = AnswerBar.none
    /// Bumped by Update and Discard, which close the open answer row and comment field.
    @State private var closedEdits = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.pollService) private var pollService
    @Environment(\.leaveSaves) private var leaveSaves

    init(model: PollDetailModel) {
        _model = State(initialValue: model)
    }

    private var tab: PollTab {
        guard model.showsTabs else { return .answers }
        return chosenTab ?? (model.isAnswering ? .answers : .results)
    }

    /// Whether the screen shows the stack, rather than the list.
    private var showsStack: Bool { model.isInStack && tab == .answers }

    private var editor: AvailabilityEditor { model.editor }
    private var pollId: UUID { model.pollId }
    private var poll: Poll? { model.poll }

    /// "Sat, Dec 5, 7–8:30 PM", as the results row the host tapped shows it.
    private var formattedSelectedOption: String {
        guard let option = finalTimeOption else { return "" }
        let date = TimeOptionLabel.date(of: option, pollTimeZone: poll?.timezone, now: model.now)
        return option.isAllDay
            ? date
            : String(localized: "\(date), \(TimeOptionLabel.time(of: option))", comment: "A time option's date and time")
    }

    /// What picking does: it closes an open poll; on a closed one it only replaces the day.
    private var pickEffect: String {
        poll?.status == .active
            ? String(localized: "This closes the poll to new answers.")
            : String(localized: "Everyone in the poll sees the new day.")
    }

    var body: some View {
        // Split from `screen` so CI's older compiler can type-check each chain in time.
        answeringLifecycle(screen)
    }

    /// Loading, leaving and backgrounding, and the answer bar's animated state.
    private func answeringLifecycle(_ content: some View) -> some View {
        content
            .onChange(of: answerBarTarget, initial: true) { old, new in
                withAnimation(old == new ? nil : .default) { answerBar = new }
            }
            // `ContentView`'s `.id` discards this screen and its state when the account changes, so
            // nothing here needs to watch the account.
            // Once per visit: coming back from Group results keeps the live answers and any save still running.
            .task {
                guard !hasLoaded else { return }
                hasLoaded = true
                await model.load()
            }
            .onDisappear {
                // Group results opens on top of this screen; seeResults already saved.
                guard !showGroupResults else { return }
                // Leaving with unsaved changes saves them, with an Undo on the next screen; nothing asks.
                saveOnLeave()
                model.suspend()
                hasLoaded = false
            }
            // "Response updated" shows for a moment; a second Update restarts the moment.
            .task(id: closedEdits) {
                guard showsUpdated else { return }
                // Cancelled by a newer Update, which starts its own moment.
                guard (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
                showsUpdated = false
            }
            // Closing or backgrounding the app saves too, without a toast.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, let save = model.leaveSave() {
                    leaveSaves.finish(save, announces: false, using: pollService)
                }
            }
    }

    private var screen: some View {
        Group {
            if model.showsLoading {
                ProgressView("Loading poll...")
            } else if let poll = poll {
                if showsStack {
                    stackContent(poll)
                } else {
                    pollContent(poll)
                }
            } else if model.requiresMembership {
                ContentUnavailableView {
                    Label("Join poll", systemImage: "person.badge.plus")
                } description: {
                    Text(model.actionError ?? String(localized: "Join this poll to view it and submit your availability."))
                } actions: {
                    joinButton
                }
            } else {
                ContentUnavailableView {
                    Label("Poll unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(model.loadError ?? String(localized: "This poll could not be found."))
                } actions: {
                    Button("Retry") { Task { await model.load() } }
                }
            }
        }
        // The system draws the large title and collapses it into the inline title as the list
        // scrolls under the bar.
        .navigationTitle(model.displaysCurrentAccount ? (poll?.title ?? "Poll") : "Poll")
        .meetfulBackground()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        // The bottom toolbar holds this screen's actions, so the tab bar would stack under it.
        .toolbarVisibility(.hidden, for: .tabBar)
        #endif
        .toolbar { toolbarContent }
        // The host's Results tab shows the toast of a save made on leaving their answers.
        .leaveToast()
        .navigationDestination(isPresented: $showGroupResults) {
            GroupResultsView(pollId: pollId, viewerParticipantId: model.myParticipant?.id)
        }
        // A window saved in Settings, or loaded from another device's change, asks a new question.
        // A change during a running check is picked up by that check.
        .onChange(of: model.conflictWindow) {
            Task { await model.retryCalendarCheck() }
        }
        // A poll the account left and does not own is no longer in its list, so close the screen.
        .onChange(of: model.hasLeftPoll) { _, hasLeft in
            guard hasLeft else { return }
            showParticipants = false
            dismiss()
        }
        .alert("Close Poll", isPresented: $showClosePollAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Close Poll", role: .destructive) {
                model.close()
            }
        } message: {
            Text("Are you sure you want to close this poll? Once closed, participants will no longer be able to submit or modify their availability.")
        }
        .alert("Pick This Day", isPresented: $showSelectFinalDateAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Pick") {
                if let finalTimeOption, let command = model.finalize(with: finalTimeOption) {
                    Task {
                        await command.value
                        if model.actionError == nil { isChangingDay = false }
                    }
                }
            }
        } message: {
            Text("Pick \(formattedSelectedOption)? \(pickEffect)")
        }
        .sheet(item: $conflictOption) { option in
            CalendarConflictsView(
                option: option,
                pollTimeZone: poll?.timezone ?? "UTC",
                sources: model.calendarCheck.busySources[option.id] ?? [],
                window: model.calendarCheck.window,
                loadConflicts: { await model.calendarConflicts(for: option) }
            )
        }
        .navigationDestination(item: $selectedTimeOption) { timeOption in
            TimeOptionResponsesView(pollId: pollId, timeOption: timeOption, pollTimeZone: poll?.timezone ?? "UTC")
        }
        .sheet(isPresented: $showParticipants) {
            // Built inside this body, so the sheet follows the model as participants join.
            ParticipantsSheet(
                participants: model.participants,
                isCurrentUser: model.isCurrentUser,
                leave: model.offersLeave
                    ? .init(isEnabled: model.canLeave, isLeaving: model.isLeaving, error: model.leaveError, perform: { model.leave() })
                    : nil
            )
        }
        .sheet(isPresented: $showEditPoll) {
            if let poll, model.isCreator, model.displaysCurrentAccount {
                EditPollView(poll: poll, model: model)
            }
        }
        .sheet(isPresented: $showShareCode) {
            if let poll {
                let pollURL = PollLink.shareURL(code: poll.shareCode)
                ShareCodeSheet(shareCode: poll.shareCode, pollURL: pollURL)
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.displaysCurrentAccount, let poll {
            // Shows the pill under the inline title once the large title collapses; the list header
            // shows it under the large title. Not `.largeSubtitle`: a custom view there makes the
            // screen open with the title already collapsed.
            ToolbarItem(placement: .subtitle) {
                StatusBadge(status: poll.status)
            }

            if poll.status == .active {
                ToolbarItem(placement: .topBarTrailing) {
                    shareMenu(poll)
                }
            }

            if model.isCreator {
                if poll.status == .active {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit Poll", systemImage: "pencil") {
                        model.clearEditError()
                        showEditPoll = true
                    }
                    .disabled(!model.canMutatePoll)
                }
            }

            // `axisBehavior` exists only in the iOS 27.1 SDK. `#available` gates it at run time, but an
            // older SDK, such as CI's Xcode 26.6, can't compile the call at all. Swift 6.4 ships with
            // Xcode 27, so the compiler check keeps the call out of older builds.
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                // Moves into the vertical bar on devices that have one, such as iPhone Duo, beside
                // the other bar buttons; elsewhere it stays at the leading end of the bottom bar.
                ToolbarItem(placement: .bottomBar) {
                    participantsButton
                }
                .axisBehavior(.verticalPreferred)
            } else {
                ToolbarItem(placement: .bottomBar) {
                    participantsButton
                }
            }
            #else
            ToolbarItem(placement: .bottomBar) {
                participantsButton
            }
            #endif

            ToolbarSpacer(.flexible, placement: .bottomBar)

            if model.myParticipant != nil {
                if tab == .answers && model.isAnswering {
                    answerToolbarItems
                }
            } else if poll.status == .active {
                ToolbarItem(placement: .bottomBar) {
                    joinButton
                }
            }
        }
    }

    private func shareMenu(_ poll: Poll) -> some View {
        Menu {
            let pollURL = PollLink.shareURL(code: poll.shareCode)
            ShareLink(item: pollURL, subject: Text(poll.title)) {
                Label("Share Link", systemImage: "link")
            }
            Button("Show Share Code", systemImage: "number") {
                showShareCode = true
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }

    private var participantsButton: some View {
        let count = model.participants.count
        return Button {
            showParticipants = true
        } label: {
            // A plain Label with the count as a badge, not a custom HStack: the bar redraws a
            // standard item when the window resizes, while the HStack came back blank after
            // iPhone Duo folded or unfolded.
            Label("Participants", systemImage: "person.2.fill")
        }
        .badge(count)
        .accessibilityLabel(Text("Participants"))
        .accessibilityValue(Text("\(count)"))
    }

    private var joinButton: some View {
        Button {
            model.join()
        } label: {
            if model.isChangingPoll {
                ProgressView()
            } else {
                Label("Join Poll", systemImage: "person.badge.plus")
            }
        }
        .accessibilityLabel(Text("Join Poll"))
        .disabled(!model.canMutatePoll)
    }

    /// Undo while answering the stack; afterwards Update and Discard once answers change.
    private enum AnswerBar { case none, stack, unsavedChanges, updated }

    private var answerBarTarget: AnswerBar {
        guard model.myParticipant != nil, tab == .answers, model.isAnswering else { return .none }
        if model.isInStack { return .stack }
        if model.unsavedChangeCount > 0 { return .unsavedChanges }
        return showsUpdated ? .updated : .none
    }

    @ToolbarContentBuilder
    private var answerToolbarItems: some ToolbarContent {
        if answerBar == .stack {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { undoAnswer() }
                    .labelStyle(.titleOnly)
                    .disabled(!model.canUndoAnswer)
                    .opacity(model.canUndoAnswer ? 1 : 0.4)
                    .accessibilityLabel(Text("Undo last answer"))
            }
        } else if answerBar == .unsavedChanges {
            // Discard sits beside Update as an undo, and Update keeps the bottom trailing spot.
            ToolbarItem(placement: .bottomBar) {
                Button("Discard changes", systemImage: "arrow.uturn.backward") { discardChanges() }
                    .disabled(editor.isSaving)
            }
            ToolbarItem(placement: .bottomBar) {
                Button {
                    updateResponse()
                } label: {
                    if editor.isSaving { ProgressView() } else { Label("Update response", systemImage: "arrow.up") }
                }
                // Prominent, so the bar draws it in the accent tint.
                .meetfulProminentButton()
                .disabled(!model.canUpdateResponse)
                .accessibilityLabel(Text("Update response"))
                .accessibilityValue(Text(UnsavedChanges.label(model.unsavedChangeCount)))
            }
        } else if answerBar == .updated {
            ToolbarItem(placement: .bottomBar) {
                Label("Response updated", systemImage: "checkmark")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Color.mfPine)
            }
        }
    }

    // MARK: - Answering

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private func spokenName(_ id: UUID?) -> String {
        guard let id, let option = model.timeOptions.first(where: { $0.id == id }) else { return "" }
        return SwipeCard(option: option, pollTimeZone: poll?.timezone, calendar: .hidden).spokenName
    }

    private func answerTop(_ status: AvailabilityStatus) {
        leaveSaves.dismissAll()
        let total = model.timeOptions.count
        guard let save = model.answerTop(status) else {
            if !model.stack.isEmpty {
                announce(String(localized: "\(status.swipeLabel). Next: \(spokenName(model.stack.first)). \(model.answeredCount) of \(total) answered."))
            }
            return
        }
        Task {
            await save.value
            announce(model.hasSavedResponse
                ? String(localized: "All \(total) answered. Your availability is saved.")
                : String(localized: "Couldn't save. Try again."))
        }
    }

    private func undoAnswer() {
        guard let id = model.undoLastAnswer() else { return }
        announce(String(localized: "Undid \(spokenName(id)). Answer it again."))
    }

    private func skipTop() {
        if model.skipTop() {
            announce(String(localized: "Skipped. Next: \(spokenName(model.stack.first))."))
        } else {
            announce(String(localized: "Last option"))
        }
    }

    private func updateResponse() {
        guard let save = model.updateResponse() else { return }
        Task {
            await save.value
            guard editor.didSave else { return }
            closedEdits += 1
            showsUpdated = true
            announce(String(localized: "Response updated."))
        }
    }

    /// Saves unsaved changes as the participant moves away from their answers, with an Undo on the
    /// next screen. Nothing asks.
    private func saveOnLeave() {
        if let save = model.leaveSave() { leaveSaves.finish(save, using: pollService) }
    }

    private func discardChanges() {
        model.discardChanges()
        closedEdits += 1
        announce(String(localized: "Changes discarded."))
    }

    /// The header, then the cards. Not a list: a list would take the cards' vertical drags.
    private func stackContent(_ poll: Poll) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerContent(poll)
                if model.showsTabs { tabPicker }
                Text("\(model.answeredCount) of \(model.timeOptions.count) answered")
                    .font(.mfSubheadline.weight(.semibold))
                    .foregroundStyle(Color.mfMuted)
                SwipeCardStack(
                    cards: model.stack.prefix(3).compactMap { id in
                        model.timeOptions.first { $0.id == id }.map {
                            SwipeCard(option: $0, pollTimeZone: poll.timezone, calendar: model.cardCalendar(for: id))
                        }
                    },
                    total: model.timeOptions.count,
                    position: { id in (model.timeOptions.firstIndex { $0.id == id } ?? 0) + 1 },
                    onAnswer: { answerTop($0) },
                    onSkip: { skipTop() }
                )
                .padding(.top, 8)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Main Content

    @ViewBuilder
    private func pollContent(_ poll: Poll) -> some View {
        List {
            pollHeader(poll)
            if let error = model.loadError {
                Text(error).font(.mfCaption).foregroundStyle(Color.mfMuted)
            }
            if let error = model.calendarError {
                Text(error).font(.mfCaption).foregroundStyle(Color.mfMuted)
            }
            responseFeedbackSection
            finalDaySection(poll)
            closedNoticeSection
            if model.showsTabs { tabPickerSection }
            switch tab {
            case .answers:
                if model.isAnswering {
                    answeringSections
                } else {
                    timeOptionsSection(poll)
                    commentSection
                }
            case .results:
                resultsSection(poll)
                closePollButtonSection(poll)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await model.load(forceRefresh: true) }
    }

    // MARK: - Sections

    /// The host, place, answers and deadline under the large title, then the description, with no
    /// inset beyond the list's margin so both line up with the title. A section header rather than
    /// a row: a row clips its content to its rounded shape even with a clear background, cutting
    /// off the corners.
    private func pollHeader(_ poll: Poll) -> some View {
        Section {
        } header: {
            headerContent(poll)
                .textCase(nil)
                .listRowInsets(EdgeInsets())
        }
    }

    private func headerContent(_ poll: Poll) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusBadge(status: poll.status)
                if poll.status == .active, model.deadlineStatus == .closingSoon {
                    Text("Closes soon")
                        .font(.mfCaption)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.mfInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.mfWarnBg, in: Capsule())
                }
            }
            Text(metaLine(poll))
                .font(.mfSubheadline)
                // A fixed color: the hierarchical `.secondary` would resolve against the
                // header's own secondary style and come out a step lighter.
                .foregroundStyle(Color.mfMuted)
            if let description = poll.description, !description.isEmpty {
                Text(description)
                    .font(.mfSubheadline)
                    .foregroundStyle(Color.mfMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "You host · Dana's house · 7 of 9 answered · closes Fri, Jan 9".
    private func metaLine(_ poll: Poll) -> String {
        let host = model.participants.first { $0.userId == poll.creatorId }
        let closes = poll.status == .active ? poll.closesAt : nil
        // Someone answering sees who asks and by when; the group's count waits on the results.
        let answeringGuest = model.isAnswering && !model.isCreator
        return [
            model.isCreator ? String(localized: "You host") : host.map { answeringGuest ? $0.displayName : String(localized: "Hosted by \($0.displayName)") },
            poll.location,
            model.participants.isEmpty || answeringGuest ? nil : PollResultsText.answeredLabel(model.participants),
            closes.map { closes in
                let date = PollResultsText.dueDateLabel(closes, pollTimeZone: poll.timezone)
                if model.deadlineStatus == .pastDue { return String(localized: "closed \(date)") }
                return answeringGuest ? String(localized: "answer by \(date)") : String(localized: "closes \(date)")
            },
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    /// "It's set" and what to do with the day, until the host reopens the results to change it.
    @ViewBuilder
    private func finalDaySection(_ poll: Poll) -> some View {
        if let event = model.finalEvent, !isChangingDay {
            Section {
                FinalDayCard(event: event, summary: model.finalOption.map { model.responseSummary(for: $0.id) }, now: model.now)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                AddToCalendarButton(
                    addState: model.calendarAdd,
                    onAdd: { model.addFinalTimeToCalendar() },
                    onAcknowledgeAdd: model.acknowledgeCalendarAdd
                )
                if model.canPickDay {
                    Button("Change the day", systemImage: "calendar") {
                        isChangingDay = true
                        chosenTab = .results
                    }
                    .disabled(!model.canMutatePoll)
                }
            } footer: {
                Text("Everyone in the poll sees the day picked when they open it.")
            }
        }
    }

    /// Leaving the results also leaves a day change, so the "It's set" card comes back.
    private func selectTab(_ tab: PollTab) {
        // The host leaving their answers with changes saves them, as leaving the screen does.
        if tab != .answers { saveOnLeave() }
        chosenTab = tab
        if tab == .answers { isChangingDay = false }
    }

    /// The two views of the poll: the viewer's own answers, and everyone's results.
    private var tabPickerSection: some View {
        Section {
            tabPicker
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }

    private var tabPicker: some View {
        // A closure, not the `selectTab` method itself: Swift 6.3 crashes building the thunk for
        // a method reference here.
        Picker("Poll views", selection: Binding(get: { tab }, set: { selectTab($0) })) {
            Text("Your answers").tag(PollTab.answers)
            Text("Results").tag(PollTab.results)
        }
        .pickerStyle(.segmented)
    }

    /// The answers once the stack is done, or while they load.
    @ViewBuilder
    private var answeringSections: some View {
        if editor.saved != nil {
            FinishedAnswersSections(model: model, closedEdits: closedEdits) {
                saveOnLeave()
                showGroupResults = true
            }
        } else if editor.isLoading || model.isLoading {
            Section { ProgressView().frame(maxWidth: .infinity) }
        }
    }

    /// The heat map or the ranked list, with the pills to switch between them when every option
    /// fits on one day. The host picks the day here.
    @ViewBuilder
    private func resultsSection(_ poll: Poll) -> some View {
        let canPick = model.canPickDay && (model.finalEvent == nil || isChangingDay)
        if isChangingDay {
            Section {
                Button("Keep It") { isChangingDay = false }
            } footer: {
                Text("Pick a new day below to replace the one picked.")
            }
        }
        let results = model.resultsCalendar()
        if results != nil {
            // Headers rather than rows: a row clips its content to its rounded shape even with a
            // clear background, which would cut off the corners and the selected day's ring.
            Section {
            } header: {
                ResultsLayoutPicker(layout: $resultsLayout)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
        }
        if let results, resultsLayout == .calendar {
            heatMapSections(results, poll: poll, canPick: canPick)
        } else {
            rankedSections(poll, canPick: canPick)
        }
    }

    /// The heat map, then a card for the day picked on it: at first the day of the best option.
    @ViewBuilder
    private func heatMapSections(_ results: ResultsCalendar, poll: Poll, canPick: Bool) -> some View {
        let day = selectedResultsDay.flatMap(results.day(on:)) ?? results.initialDay
        Section {
        } header: {
            ResultsHeatMap(results: results, selection: Binding(get: { day.date }, set: { selectedResultsDay = $0 }))
                .foregroundStyle(Color.mfInk)
                .textCase(nil)
                .listRowInsets(EdgeInsets())
        }
        Section {
            ResultsDayCard(
                day: day,
                isTiedBest: results.hasTiedBestDays,
                pollTimeZone: poll.timezone,
                now: model.now,
                onPick: canPick ? { option in
                    finalTimeOption = option
                    showSelectFinalDateAlert = true
                } : nil,
                isPickDisabled: !model.canMutatePoll,
                onShowResponses: { selectedTimeOption = $0 }
            )
            .listRowBackground(resultBackground(isBest: day.isBest))
        } footer: {
            waitingFooter
        }
    }

    /// The best day in a card of its own, then the other options in one card: the leading few,
    /// then the rest behind a disclosure.
    @ViewBuilder
    private func rankedSections(_ poll: Poll, canPick: Bool) -> some View {
        let ranked = model.rankedTimeOptions
        // The best day, when there is one, ranks first.
        let best = ranked.first.flatMap { $0.id == model.bestOptionId ? $0 : nil }
        let others = Array(ranked.dropFirst(best == nil ? 0 : 1))
        // The leading count includes the best day, so the results show as many days as before.
        let leading = Array(others.prefix(PollResultsText.leadingOptionCount - (best == nil ? 0 : 1)))
        let rest = Array(others.dropFirst(leading.count))
        if let best {
            Section {
                resultRow(best, poll: poll, canPick: canPick)
            } footer: {
                if others.isEmpty { waitingFooter }
            }
        }
        if !others.isEmpty {
            Section {
                ForEach(leading) { option in
                    resultRow(option, poll: poll, canPick: canPick)
                }
                if showsMoreResults {
                    ForEach(rest) { option in
                        resultRow(option, poll: poll, canPick: canPick)
                    }
                }
                if !rest.isEmpty {
                    Button {
                        withAnimation { showsMoreResults.toggle() }
                    } label: {
                        HStack {
                            Text(PollResultsText.moreOptionsLabel(hiddenCount: rest.count, isExpanded: showsMoreResults))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .rotationEffect(.degrees(showsMoreResults ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityValue(showsMoreResults ? Text("Expanded") : Text("Collapsed"))
                    .listRowBackground(Color.mfCard)
                }
            } footer: {
                waitingFooter
            }
        }
    }

    /// One ranked option.
    private func resultRow(_ option: PollTimeOption, poll: Poll, canPick: Bool) -> some View {
        let isBest = option.id == model.bestOptionId
        return PollResultRow(
            option: option,
            pollTimeZone: poll.timezone,
            now: model.now,
            summary: model.responseSummary(for: option.id),
            isBest: isBest,
            yesNames: isBest ? model.yesNames(for: option.id) : [],
            onPick: canPick ? {
                finalTimeOption = option
                showSelectFinalDateAlert = true
            } : nil,
            isPickDisabled: !model.canMutatePoll,
            onShowResponses: { selectedTimeOption = option }
        )
        .listRowBackground(resultBackground(isBest: isBest))
    }

    /// A result's card, outlined in marigold on the best day. The outline sits inset from the
    /// row's edges with corners that fit inside the section's: the section clips row backgrounds
    /// to its own rounded shape (about 26 points on iOS 26), which cut the corners of a flush
    /// outline.
    private func resultBackground(isBest: Bool) -> some View {
        Color.mfCard.overlay {
            if isBest {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.mfMarigold, lineWidth: 2)
                    .padding(6)
            }
        }
    }

    /// "Still waiting on Sam and Priya" under whatever ends the results. Nudging people to answer
    /// only helps while the poll still takes answers.
    @ViewBuilder
    private var waitingFooter: some View {
        if model.acceptsResponses, let waiting = PollResultsText.waitingLine(model.participants) {
            Text(waiting)
        }
    }

    /// Names failed sources with a retry, otherwise what the last check read (F16).
    @ViewBuilder
    private var calendarCoverageSection: some View {
        if !model.calendarCheck.failedSources.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(sourceNames(model.calendarCheck.failedSources)) couldn't be checked. Options marked \"Couldn't check\" may still conflict.")
                    .font(.mfCaption)
                Button("Retry calendar check") {
                    Task { await model.retryCalendarCheck() }
                }
                .font(.mfCaption)
                .disabled(model.isCheckingCalendar)
            }
        } else if !model.calendarCheck.checkedSources.isEmpty {
            Text(checkedCaption(model.calendarCheck))
                .font(.mfCaption)
                .foregroundStyle(Color.mfMuted)
        }
    }

    private func checkedCaption(_ check: CalendarCheckResult) -> String {
        let sources = sourceNames(check.checkedSources)
        // The window never widens all-day options, so an all-day poll's check didn't use it.
        guard check.window != .none, model.timeOptions.contains(where: { !$0.isAllDay }) else {
            return String(localized: "Checked \(sources).")
        }
        return String(
            localized: "Checked \(sources), including events within \(check.window.label).",
            comment: "Calendar check caption. The first argument lists calendars; the second is a duration such as 1 hour.")
    }

    private func sourceNames(_ sources: [CalendarSource]) -> String {
        sources.map { source in
            switch source {
            case .appleCalendar: String(localized: "Apple Calendar")
            case .googleCalendar: String(localized: "Google Calendar (primary calendar)")
            }
        }.formatted(.list(type: .and))
    }

    private func timeOptionsSection(_ poll: Poll) -> some View {
        Section {
            ForEach(model.timeOptions) { option in
                TimeOptionRow(
                    option: option,
                    pollTimeZone: poll.timezone,
                    now: model.now,
                    calendarStatus: calendarStatus(of: option),
                    responses: model.responseSummary(for: option.id),
                    // No poll setting hides the tally yet, so every viewer sees it as before.
                    showsResponseTallies: true,
                    response: editor.responses[option.id],
                    onRespond: model.canEditAvailability ? { model.setResponse($0, for: option.id) } : nil,
                    onShowResponses: { selectedTimeOption = option },
                    onShowConflicts: { conflictOption = option }
                )
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            }
        } header: {
            Text("Time options")
        } footer: {
            calendarCoverageSection
        }
    }

    private func calendarStatus(of option: PollTimeOption) -> TimeOptionRow.CalendarStatus {
        if model.calendarCheck.busyIds.contains(option.id) { return .busy(model.conflictEvents[option.id] ?? []) }
        if model.calendarCheck.uncheckedIds.contains(option.id) { return .unchecked }
        return .free
    }

    @ViewBuilder
    private var commentSection: some View {
        if model.myParticipant != nil {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Note for the group (optional)")
                            .font(.mfSubheadline)
                            .foregroundStyle(Color.mfMuted)
                        Spacer()
                        Text("\(editor.comment.count)/\(PollDetailModel.maxCommentLength)")
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfMuted)
                    }
                    TextField(
                        "I can bring snacks",
                        text: Binding(get: { editor.comment }, set: { model.updateComment($0) }),
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                    .disabled(!model.canEditAvailability)
                    if let commentError = model.commentError {
                        Text(commentError)
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfDanger)
                    }
                }
            }
        }
    }

    /// Why a participant's answers can no longer be saved. Once a day is picked, the "It's set"
    /// card says so instead.
    @ViewBuilder
    private var closedNoticeSection: some View {
        if model.myParticipant != nil && !model.acceptsResponses && model.finalEvent == nil {
            Section {
                Text("This poll is closed. Your draft is retained.").font(.mfCaption).foregroundStyle(Color.mfMuted)
            }
        }
    }

    @ViewBuilder
    private var responseFeedbackSection: some View {
        if let actionError = model.actionError {
            Section { Text(actionError).foregroundStyle(Color.mfDanger).accessibilityIdentifier("poll-action-error") }
        }
        if model.isAnswering, editor.needsConflictReview {
            Section {
                Text("Your answers changed on another device")
                    .font(.mfBody.weight(.semibold))
                    .accessibilityIdentifier("availability-save-error")
                Button("Keep mine") { model.keepMine() }
                    .disabled(editor.isLoading || editor.isSaving)
                Button("Use the latest") { model.useLatest() }
                    .disabled(editor.isLoading || editor.isSaving)
            }
        } else if model.isAnswering, editor.saved != nil, editor.errorMessage != nil {
            // The finished screen reports a failed first save itself.
            if model.hasSavedResponse {
                Section {
                    Text("Couldn't save. Try again")
                        .foregroundStyle(Color.mfDanger)
                        .accessibilityIdentifier("availability-save-error")
                }
            }
        } else if let message = editor.errorMessage {
            Section {
                Text(message).foregroundStyle(Color.mfDanger).accessibilityIdentifier("availability-save-error")
                if model.myParticipant != nil, editor.saved == nil || editor.needsConflictReview {
                    Button(editor.needsConflictReview ? "Load Latest Saved Responses" : "Retry Loading Responses") {
                        model.reloadSavedResponses()
                    }
                    .disabled(editor.isLoading || editor.isSaving)
                }
            }
        }
        if editor.didSave && editor.isSaved && !model.isAnswering {
            Section { Label("Responses saved", systemImage: "checkmark.circle").foregroundStyle(Color.mfPine) }
        }
    }

    @ViewBuilder
    private func closePollButtonSection(_ poll: Poll) -> some View {
        if model.isCreator && poll.status == .active {
            Section {
                Button(action: { showClosePollAlert = true }) {
                    HStack {
                        Spacer()
                        Text("Close Poll Without Picking a Day")
                            .foregroundStyle(Color.mfDanger)
                        Spacer()
                    }
                }
                .disabled(!model.canMutatePoll)
            }
        }
    }
}

// MARK: - ParticipantRow

struct ParticipantRow: View {
    let participant: PollParticipant
    let isCurrentUser: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(participant.displayName)
                if isCurrentUser {
                    Text("You")
                        .font(.mfCaption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .fontWeight(.semibold)
                        .background(Color.mfPine)
                        .foregroundStyle(Color.mfOnPine)
                        .clipShape(Capsule())
                }
            }
            Group {
                if let submittedAt = participant.submittedAt {
                    Text("Submitted \(submittedAt.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("Not submitted")
                }
            }
            .font(.mfCaption)
            .foregroundStyle(Color.mfMuted)
            if let comment = participant.comment, !comment.isEmpty {
                Text(comment)
                    .font(.mfCaption)
                    .foregroundStyle(Color.mfMuted)
                    .italic()
            }
        }
    }
}

// MARK: - AddToCalendarButton

/// Adds the day picked to the device calendar, after a confirmation, and reports how it went.
struct AddToCalendarButton: View {
    let addState: CalendarAddState
    let onAdd: () -> Void
    let onAcknowledgeAdd: () -> Void

    @State private var showAddToCalendarAlert = false

    private var addResult: DeviceCalendarAddResult? {
        if case .finished(let result) = addState { result } else { nil }
    }

    var body: some View {
        Button("Add it to your calendar", systemImage: "calendar.badge.plus") {
            showAddToCalendarAlert = true
        }
        .disabled(addState == .adding)
        .alert("Add to Calendar", isPresented: $showAddToCalendarAlert) {
            Button("Add Event", role: nil, action: onAdd)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Add this meeting to your calendar?")
        }
        .alert(
            addResultText.title,
            isPresented: .init(get: { addResult != nil }, set: { if !$0 { onAcknowledgeAdd() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(addResultText.message)
        }
    }

    private var addResultText: (title: LocalizedStringKey, message: LocalizedStringKey) {
        switch addResult {
        case .added, nil: ("Success", "Event added to your calendar successfully!")
        case .accessDenied: ("Calendar Access Needed", "Allow calendar access for Meetful in Settings, then try again.")
        case .failed: ("Event Not Added", "The event couldn't be saved to your calendar. Try again.")
        }
    }
}

// MARK: - ResponseCount

/// An answer's icon in that answer's color. No response is a dashed outline.
struct ResponseCount: View {
    let outcome: ResponseOutcome

    @ScaledMetric(relativeTo: .caption) private var diameter = 24.0

    init(iconFor outcome: ResponseOutcome) {
        self.outcome = outcome
    }

    var body: some View {
        Text(Image(systemName: outcome.symbolName))
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 4)
            .frame(minWidth: diameter, minHeight: diameter)
            .foregroundStyle(foreground)
            .background {
                switch outcome {
                case .answered(let status): Capsule().fill(status.tint)
                case .noResponse: Capsule().strokeBorder(Color.mfNo, style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                }
            }
    }

    private var foreground: Color {
        switch outcome {
        case .answered(let status): status.onTint
        case .noResponse: .mfMuted
        }
    }
}

#Preview("Loading") {
    NavigationStack {
        PollDetailView(pollId: UUID())
    }
    .previewServices(auth: MockAuthService.signedIn, polls: MockPollService.empty, calendar: MockCalendarService.disabled)
}

#Preview("With Data") {
    let mock = MockPollService.withSamplePolls
    return NavigationStack {
        PollDetailView(pollId: mock.myPolls.first?.id ?? UUID())
    }
    .previewServices(auth: MockAuthService.signedIn, polls: mock, calendar: MockCalendarService.disabled)
}
