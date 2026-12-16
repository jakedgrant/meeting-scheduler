import SwiftUI
import Shared

/// Shows which calendar events make a poll option busy, from the conflict line under it.
struct CalendarConflictsView: View {
    let option: PollTimeOption
    let pollTimeZone: String
    let sources: [CalendarSource]
    /// The window the check used, so the sheet explains nearby events as well as overlapping ones.
    let window: ConflictWindow
    let loadConflicts: () async -> [CalendarConflict]

    @Environment(\.dismiss) private var dismiss
    @State private var conflicts: [CalendarConflict] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            List {
                Section("Proposed time") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(option.displayDate(pollTimeZone: pollTimeZone), style: .date)
                            .font(.mfHeading)
                        Text(TimeOptionLabel.time(of: option))
                            .font(.mfSubheadline)
                            .foregroundStyle(Color.mfMuted)
                    }
                }
                if sources.contains(.appleCalendar) {
                    appleSection
                }
                if sources.contains(.googleCalendar) {
                    Section("Google Calendar (primary calendar)") {
                        Text(googleExplanation)
                            .font(.mfSubheadline)
                            .foregroundStyle(Color.mfMuted)
                    }
                }
            }
            .navigationTitle("Calendar Conflict")
            .meetfulBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if sources.contains(.appleCalendar) { conflicts = await loadConflicts() }
                isLoading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var googleExplanation: String {
        // The window never widens an all-day option.
        guard window != .none, !option.isAllDay else {
            return String(localized: "Google Calendar says you're busy during this time. It doesn't share which event.")
        }
        return String(
            localized: "Google Calendar says you're busy during this time or within \(window.label) of it. It doesn't share which event.",
            comment: "Conflict sheet text for Google Calendar. The argument is a duration such as 1 hour.")
    }

    @ViewBuilder
    private var appleSection: some View {
        Section("Apple Calendar") {
            if isLoading {
                ProgressView()
            } else if conflicts.isEmpty {
                Text("The conflicting event is no longer on your calendar.")
                    .font(.mfSubheadline)
                    .foregroundStyle(Color.mfMuted)
            } else {
                ForEach(conflicts) { conflict in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TimeOptionLabel.eventTitle(conflict))
                            .font(.mfHeading)
                        Text(timeText(of: conflict))
                            .font(.mfSubheadline)
                        Text(conflict.calendarName)
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfMuted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func timeText(of conflict: CalendarConflict) -> String {
        if conflict.isAllDay { return String(localized: "All day") }
        let sameDay = Calendar.current.isDate(conflict.start, inSameDayAs: conflict.end)
        let start = conflict.start.formatted(date: .abbreviated, time: .shortened)
        let end = conflict.end.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        return "\(start) - \(end)"
    }
}

#Preview("Apple and Google") {
    let start = Date()
    return CalendarConflictsView(
        option: PollTimeOption(
            id: UUID(), pollId: UUID(), startTime: start, endTime: start.addingTimeInterval(3600),
            isAllDay: false, createdAt: start),
        pollTimeZone: "UTC",
        sources: [.appleCalendar, .googleCalendar],
        window: .oneHour,
        loadConflicts: {
            [CalendarConflict(
                title: "Design review", calendarName: "Work", start: start.addingTimeInterval(-900),
                end: start.addingTimeInterval(1800), isAllDay: false)]
        }
    )
}
