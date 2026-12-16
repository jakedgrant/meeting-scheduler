import Shared
import SwiftUI

/// Picks the account's calendar conflict window and saves it to the profile, so every device
/// flags the same nearby events.
struct ConflictWindowPicker: View {
    @Environment(\.authService) private var authService
    /// The choice being saved; the profile's window shows otherwise.
    @State private var saving: ConflictWindow?
    @State private var saveFailed = false

    private var selection: Binding<ConflictWindow> {
        // A closure, not the `save` method itself: Swift 6.3 crashes building the thunk for a
        // method reference here.
        Binding(
            get: { saving ?? authService.profile?.conflictWindow ?? .none },
            set: { save($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Conflict window", selection: selection) {
                ForEach(ConflictWindow.allCases) { window in
                    Text(window.label).tag(window)
                }
            }
            .disabled(authService.profile == nil || saving != nil)
            Text("Also flag calendar events that start or end this close to a poll time, except all-day times. Applies on every device.")
                .font(.mfCaption)
                .foregroundStyle(Color.mfMuted)
            if saveFailed {
                Text("The conflict window couldn't be saved. Try again.")
                    .font(.mfCaption)
                    .foregroundStyle(Color.mfDanger)
            }
        }
    }

    private func save(_ window: ConflictWindow) {
        guard window != authService.profile?.conflictWindow else { return }
        saving = window
        saveFailed = false
        authService.performSessionTask(
            operation: { _ in try await authService.updateConflictWindow(window) },
            onFailure: { error in
                saveFailed = true
                FailureLog.auth.record("Failed to save the conflict window", error: error)
            },
            onCompletion: { saving = nil }
        )
    }
}

#Preview {
    List { ConflictWindowPicker() }
}
