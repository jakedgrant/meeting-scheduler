import SwiftUI
import Shared

struct ContentView: View {
    @Environment(\.authService) var authService
    @Binding var pendingPollLink: PollLink?

    var body: some View {
        Group {
            if authService.isLoading {
                loadingView
            } else if authService.isAuthenticated {
                // `AuthService` bumps `sessionGeneration` whenever the account changes, so this
                // replaces every signed-in screen and its state, and screens don't need to watch the
                // account. A task that outlives its screen must check the session before writing
                // anywhere else, as `performSessionTask` does.
                signedInView
                    .id(authService.sessionGeneration)
            } else {
                AuthView()
            }
        }
    }

    // MARK: - Subviews

    private var loadingView: some View {
        ProgressView("Loading...")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.mfPaper)
    }

    /// Onboarding comes before the Meets tab. A poll link opened meanwhile waits for the tab.
    @ViewBuilder
    private var signedInView: some View {
        switch authService.onboardingStatus {
        case .undetermined: loadingView
        case .required: OnboardingView()
        case .notRequired: MainTabView(pendingPollLink: $pendingPollLink)
        }
    }
}

// MARK: - MainTabView

struct MainTabView: View {
    private enum MainTab { case meets, settings }

    @Binding var pendingPollLink: PollLink?
    @State private var selectedTab = MainTab.meets
    /// Finishes saves made on leaving a poll and shows their Undo toast over whichever screen is next.
    @State private var leaveSaves = LeaveSaveCenter()

    var body: some View {
        TabView(selection: $selectedTab) {
            PollListView(pendingPollLink: $pendingPollLink)
                .tabItem {
                    Label("Meets", systemImage: "list.bullet")
                }
                .tag(MainTab.meets)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
                .tag(MainTab.settings)
        }
        .overlay(alignment: .bottom) { LeaveToastOverlay(center: leaveSaves) }
        .environment(leaveSaves)
        // The Meets tab opens the poll; this only brings that tab forward.
        .onChange(of: pendingPollLink, initial: true) {
            if pendingPollLink != nil { selectedTab = .meets }
        }
    }
}

#Preview("Signed In") {
    ContentView(pendingPollLink: .constant(nil))
        .previewServices(auth: MockAuthService.signedIn)
}

#Preview("First Sign-In") {
    ContentView(pendingPollLink: .constant(nil))
        .previewServices(auth: MockAuthService.onboarding)
}

#Preview("Signed Out") {
    ContentView(pendingPollLink: .constant(nil))
        .previewServices(auth: MockAuthService.signedOut)
}

#Preview("Loading") {
    ContentView(pendingPollLink: .constant(nil))
        .previewServices(auth: MockAuthService.loading)
}
