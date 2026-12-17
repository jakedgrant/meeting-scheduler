import SwiftUI
import Shared

/// The group's answers for a participant who isn't the host: every option ranked, the best day
/// so far and the participant's own saved answer. It reads the poll fresh each time it opens.
struct GroupResultsView: View {
    let pollId: UUID
    let viewerParticipantId: UUID?

    @Environment(\.pollService) private var pollService
    @Environment(\.appClock) private var clock
    @Environment(\.leaveSaves) private var leaveSaves
    @State private var results: GroupResults?
    @State private var failed = false

    var body: some View {
        Group {
            if let results {
                content(results)
            } else if failed {
                ContentUnavailableView {
                    Label("Results unavailable", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .leaveToast()
        .navigationTitle("Group results")
        .meetfulBackground()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .toolbarVisibility(.hidden, for: .tabBar)
        #endif
        // A leave save landing after this opened, or its Undo, changes the viewer's answers.
        .task(id: leaveSaves.savedCount) { await load() }
    }

    private func load() async {
        guard let detail = await pollService.loadPollDetail(id: pollId, forceRefresh: true) else {
            if results == nil { failed = true }
            return
        }
        failed = false
        results = GroupResults(detail: detail, viewerParticipantId: viewerParticipantId)
    }

    private func content(_ results: GroupResults) -> some View {
        List {
            Section {
            } header: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(metaLine(results))
                        .font(.mfSubheadline)
                        .foregroundStyle(Color.mfMuted)
                    legend
                }
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets())
            }
            ForEach(results.rows) { row in
                Section {
                    rowView(row, pollTimeZone: results.poll.timezone)
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: MeetfulRadius.card)
                                .fill(Color.mfCard)
                                .strokeBorder(row.isBest ? Color.mfMarigold : Color.clear, lineWidth: 2))
                } footer: {
                    if row.id == results.rows.last?.id { Text(results.footer) }
                }
            }
        }
        .refreshable { await load() }
    }

    /// "Book club · 7 of 9 answered · closes Fri, Jan 9".
    private func metaLine(_ results: GroupResults) -> String {
        let poll = results.poll
        let closes = poll.status == .active ? poll.closesAt.map { closes in
            let date = PollResultsText.dueDateLabel(closes, pollTimeZone: poll.timezone)
            // The screen reads the poll fresh each visit, so the time it opened is enough to tell past due.
            return closes <= clock.now ? String(localized: "closed \(date)") : String(localized: "closes \(date)")
        } : nil
        return [poll.title, results.answeredLabel, closes].compactMap { $0 }.joined(separator: " · ")
    }

    private var legend: some View {
        HStack(spacing: 12) {
            legendItem(.available, String(localized: "Yes"))
            legendItem(.maybe, String(localized: "Maybe"))
            legendItem(.unavailable, String(localized: "No"))
        }
        .font(.mfCaption)
        .foregroundStyle(Color.mfMuted)
        .accessibilityHidden(true)
    }

    private func legendItem(_ status: AvailabilityStatus, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(status.tint).frame(width: 8, height: 8)
            Text(label)
        }
    }

    private func rowView(_ row: GroupResults.Row, pollTimeZone: String) -> some View {
        let date = TimeOptionLabel.date(of: row.option, pollTimeZone: pollTimeZone, now: clock.now)
        let time = TimeOptionLabel.time(of: row.option)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(date).font(row.isBest ? .mfHeading : .mfBody).fontWeight(row.isBest ? .bold : .semibold)
                    Text(time).font(.mfSubheadline).foregroundStyle(Color.mfMuted)
                }
                Spacer()
                if row.isBest {
                    Text("Best so far")
                        .font(.mfCaption.weight(.bold))
                        .foregroundStyle(Color.mfInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.mfWarnBg, in: Capsule())
                }
            }
            ResponseTallyBar(summary: row.summary)
            HStack {
                Text(row.summary.countsLabel)
                    .font(.mfFootnote)
                    .foregroundStyle(Color.mfMuted)
                Spacer()
                if let mine = row.mine {
                    StatusPill(text: String(localized: "You: \(mine.swipeLabel)"), status: mine)
                }
            }
            if row.isBest, !row.yesNames.isEmpty {
                YesFaces(names: row.yesNames)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel(row, date: date, time: time)))
    }

    private func accessibilityLabel(_ row: GroupResults.Row, date: String, time: String) -> String {
        var parts = ["\(date), \(time)"]
        if row.isBest { parts.append(String(localized: "Best so far")) }
        parts.append(row.summary.countsLabel)
        if let mine = row.mine { parts.append(String(localized: "You: \(mine.swipeLabel)")) }
        if row.isBest, !row.yesNames.isEmpty {
            parts.append(String(localized: "Said yes: \(row.yesNames.formatted(.list(type: .and)))"))
        }
        return parts.joined(separator: ". ")
    }
}

// MARK: - LeaveToastOverlay

/// The dark toast that confirms a save made on leaving the poll, with Undo for 8 seconds.
extension View {
    /// Shows the leave save's toast at the bottom of this screen. As a safe-area inset it sits above
    /// the screen's bottom toolbar and the tab bar instead of covering them.
    func leaveToast() -> some View {
        modifier(LeaveToastInset())
    }
}

private struct LeaveToastInset: ViewModifier {
    @Environment(\.leaveSaves) private var leaveSaves

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { LeaveToastOverlay(center: leaveSaves) }
    }
}

private struct LeaveToastOverlay: View {
    let center: LeaveSaveCenter

    var body: some View {
        Group {
            if let toast = center.toast {
                HStack(spacing: 12) {
                    Text(message(toast))
                        .font(.mfSubheadline.weight(.semibold))
                        .foregroundStyle(Color.mfPaper)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if toast == .updated || toast == .undoFailed {
                        Button("Undo") { center.undo() }
                            .font(.mfSubheadline.weight(.bold))
                            .foregroundStyle(Color.mfMarigold)
                            .frame(minWidth: 44, minHeight: 44)
                            .disabled(center.isUndoing)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minHeight: 52)
                .background(Color.mfInk, in: Capsule())
                // Dark in both appearances, so the marigold Undo keeps its contrast.
                .environment(\.colorScheme, .light)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .task(id: center.toastId) {
                    let id = center.toastId
                    AccessibilityNotification.Announcement(message(toast)).post()
                    let seconds = toast == .undone ? LeaveSaveCenter.undoneDuration : LeaveSaveCenter.updatedDuration
                    try? await Task.sleep(for: .seconds(seconds))
                    withAnimation { center.dismiss(id) }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: center.toastId)
    }

    private func message(_ toast: LeaveSaveCenter.Toast) -> String {
        switch toast {
        case .updated: String(localized: "✓ Response updated")
        case .undone: String(localized: "Changes undone")
        case .failed: String(localized: "Couldn't save your changes")
        case .undoFailed: String(localized: "Couldn't undo. Try again")
        }
    }
}
