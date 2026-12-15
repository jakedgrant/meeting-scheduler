import SwiftUI
import Shared

struct TimeOptionResponsesView: View {
    let pollId: UUID
    let timeOption: PollTimeOption
    let pollTimeZone: String
    @Environment(\.pollService) var pollService
    @State private var loadError: String?
    @State private var loadGeneration: UInt64 = 0

    @State var participants: [PollParticipant] = []
    @State var responses: [AvailabilityResponse] = []
    @State var isLoading = true

    /// Everyone in the poll by their answer to this option, sorted by name within each group.
    private var groupedResponses: GroupedResponses {
        // A participant's last response wins, as in `ResponseSummary`.
        let answers = Dictionary(
            responses.filter { $0.timeOptionId == timeOption.id }.map { ($0.participantId, $0) },
            uniquingKeysWith: { _, last in last })

        let sortedItems = participants
            .map { participant in
                let response = answers[participant.id]
                return ResponseItem(
                    id: participant.id,
                    participantName: participant.displayName,
                    outcome: response.map { ResponseOutcome.answered($0.status) } ?? .noResponse,
                    note: response?.note
                )
            }
            .sorted { $0.participantName < $1.participantName }

        return GroupedResponses(
            available: sortedItems.filter { $0.outcome == .answered(.available) },
            maybe: sortedItems.filter { $0.outcome == .answered(.maybe) },
            unavailable: sortedItems.filter { $0.outcome == .answered(.unavailable) },
            noResponse: sortedItems.filter { $0.outcome == .noResponse }
        )
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading responses...")
            } else if let loadError {
                ContentUnavailableView {
                    Label("Responses unavailable", systemImage: "exclamationmark.triangle")
                } description: { Text(loadError) } actions: {
                    Button("Retry") { Task { await loadData() } }
                }
            } else {
                responsesList
            }
        }
        .navigationTitle("Responses")
        .meetfulBackground()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await loadData() }
        .onDisappear { loadGeneration &+= 1 }
    }

    // MARK: - Main Content

    private var responsesList: some View {
        List {
            timeOptionInfoSection
            responseSections
        }
    }

    // MARK: - Sections

    private var timeOptionInfoSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(timeOption.displayDate(pollTimeZone: pollTimeZone), style: .date)
                    .font(.mfHeading)
                if timeOption.isAllDay {
                    Text("All day")
                        .font(.mfSubheadline)
                        .foregroundStyle(Color.mfMuted)
                } else {
                    Text("\(timeOption.startTime, style: .time) - \(timeOption.endTime, style: .time)")
                        .font(.mfSubheadline)
                        .foregroundStyle(Color.mfMuted)
                }
            }
        }
    }

    @ViewBuilder
    private var responseSections: some View {
        let grouped = groupedResponses

        if participants.isEmpty {
            Section {
                Text("No participants yet")
                    .foregroundStyle(Color.mfMuted)
            }
        } else {
            responseSection(grouped.available, outcome: .answered(.available)) {
                Text("Available (\($0))")
            }
            responseSection(grouped.maybe, outcome: .answered(.maybe)) {
                Text("Tentative (\($0))")
            }
            responseSection(grouped.unavailable, outcome: .answered(.unavailable)) {
                Text("Not Available (\($0))")
            }
            responseSection(grouped.noResponse, outcome: .noResponse) {
                Text("No Response (\($0))")
            }
        }
    }

    /// One answer's group, hidden when nobody gave it. `title` receives the group's size.
    @ViewBuilder
    private func responseSection(
        _ items: [ResponseItem], outcome: ResponseOutcome, title: (Int) -> Text
    ) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    ResponseRow(item: item)
                }
            } header: {
                HStack {
                    ResponseCount(symbol: outcome.symbolName, outcome: outcome)
                    title(items.count)
                }
                .foregroundStyle(Color.mfInk)
            }
        }
    }

    // MARK: - Data Loading

    private func loadData() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        loadError = nil
        participants = []; responses = []
        let detail = await pollService.loadPollDetail(id: pollId)
        guard generation == loadGeneration, !Task.isCancelled else { return }
        if let detail {
            participants = detail.participants
            responses = detail.responses
        } else {
            loadError = pollService.pollDetailErrors[pollId] ?? String(localized: "Responses could not be loaded. Please retry.")
        }

    }
}

// MARK: - Supporting Types

/// One participant's answer to the option.
struct ResponseItem: Identifiable {
    /// The participant's ID.
    let id: UUID
    let participantName: String
    let outcome: ResponseOutcome
    let note: String?
}

struct GroupedResponses {
    let available: [ResponseItem]
    let maybe: [ResponseItem]
    let unavailable: [ResponseItem]
    let noResponse: [ResponseItem]
}

// MARK: - ResponseRow

struct ResponseRow: View {
    let item: ResponseItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.participantName)
                .font(.mfBody)
            if let note = item.note, !note.isEmpty {
                Text(note)
                    .font(.mfCaption)
                    .foregroundStyle(Color.mfMuted)
                    .italic()
            }
        }
    }
}

#Preview {
    NavigationStack {
        TimeOptionResponsesView(
            pollId: UUID(),
            timeOption: PollTimeOption(
                id: UUID(),
                pollId: UUID(),
                startTime: Date(),
                endTime: Date().addingTimeInterval(3600),
                isAllDay: false,
                createdAt: Date()
            ),
            pollTimeZone: "UTC"
        )
    }
    .previewServices(polls: MockPollService.withSamplePolls)
}
