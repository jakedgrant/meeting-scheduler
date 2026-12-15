import SwiftUI
import Shared

// MARK: - ParticipantsSheet

/// The poll's participant list, opened from the poll detail toolbar. A participant of an open
/// poll can leave it from here.
struct ParticipantsSheet: View {
    let participants: [PollParticipant]
    let isCurrentUser: (PollParticipant) -> Bool
    var leave: LeaveAction?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsLeave = false

    /// Present only while the viewer can leave the poll.
    struct LeaveAction {
        let isEnabled: Bool
        let isLeaving: Bool
        let error: String?
        let perform: () -> Void
    }

    private var submittedCount: Int {
        participants.filter { $0.submittedAt != nil }.count
    }

    var body: some View {
        NavigationStack {
            List {
                if participants.isEmpty {
                    Text("No participants yet")
                        .foregroundStyle(Color.mfMuted)
                } else {
                    Section {
                        ForEach(participants) { participant in
                            ParticipantRow(
                                participant: participant,
                                isCurrentUser: isCurrentUser(participant)
                            )
                        }
                    } header: {
                        Text("\(submittedCount) of \(participants.count) submitted")
                    }
                }
                if let leave {
                    Section {
                        Button("Leave Poll", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            confirmsLeave = true
                        }
                        .disabled(!leave.isEnabled)
                    } footer: {
                        if let error = leave.error {
                            Text(error)
                                .foregroundStyle(Color.mfDanger)
                                .accessibilityIdentifier("poll-leave-error")
                        } else {
                            Text("Leaving removes your availability and comment.")
                        }
                    }
                }
            }
            // Closing the sheet mid-leave would hide whether it worked.
            .interactiveDismissDisabled(leave?.isLeaving ?? false)
            .confirmationDialog("Leave this poll?", isPresented: $confirmsLeave, titleVisibility: .visible) {
                Button("Leave Poll", role: .destructive) { leave?.perform() }
            } message: {
                Text("Your availability and comment will be removed. This can't be undone.")
            }
            .navigationTitle("Participants")
            .meetfulBackground()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .disabled(leave?.isLeaving ?? false)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - ShareCodeSheet

/// A QR code that opens the poll, and its share code large enough to read out.
struct ShareCodeSheet: View {
    let shareCode: String
    private let qrCode: QRCodeImage
    @Environment(\.dismiss) private var dismiss

    /// `pollURL` is the poll's web link, which the QR code encodes so any camera can open it.
    init(shareCode: String, pollURL: URL) {
        self.shareCode = shareCode
        qrCode = QRCodeImage(url: pollURL, accessibilityLabel: Text("QR code that opens the poll"))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Shrinks on shorter iPhones so everything fits the medium detent.
                qrCode
                    .frame(maxWidth: 228, maxHeight: 228)

                Text(shareCode)
                    .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                    .foregroundStyle(.tint)
                    .textSelection(.enabled)
                    // Read one character at a time rather than as a word.
                    .accessibilityLabel(Text(shareCode.map(String.init).joined(separator: " ")))

                Text("Scan the QR code, or enter this code, to join")
                    .font(.mfSubheadline)
                    .foregroundStyle(Color.mfMuted)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Share Code")
            .meetfulBackground()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

#Preview("Participants") {
    let pollId = UUID()
    let me = UUID()
    ParticipantsSheet(
        participants: [
            PollParticipant(pollId: pollId, userId: me, submittedAt: Date(timeIntervalSince1970: 1_800_000_000)),
            PollParticipant(pollId: pollId, anonymousName: "Guest"),
        ],
        isCurrentUser: { $0.userId == me },
        leave: .init(isEnabled: true, isLeaving: false, error: nil, perform: {})
    )
}

#Preview("Share Code") {
    ShareCodeSheet(shareCode: "ABC123", pollURL: URL(string: "https://meetful.app/join/ABC123")!)
}
