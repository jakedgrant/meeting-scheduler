import SwiftUI
import Shared

struct SettingsView: View {
    @Environment(\.authService) var authService
    @Environment(\.purchaseService) var purchaseService
    @Environment(\.calendarService) var calendarService
    @State var showPaywall = false
    @State var showProfileEdit = false
    @State var isSigningOut = false

    private var displayName: String {
        authService.profile?.displayName ?? authService.currentUserEmail ?? "User"
    }

    private var initials: String {
        let name = displayName
        let components = name.components(separatedBy: " ")
        if components.count >= 2 {
            return String(components[0].prefix(1) + components[1].prefix(1)).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }

    var body: some View {
        NavigationStack {
            List {
                profileSection
                subscriptionSection
                calendarIntegrationSection
                appSection
                signOutSection
            }
            .navigationTitle("Settings")
            .meetfulBackground()
            .task { await calendarService.refreshGoogleCalendarConnection() }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
            .sheet(isPresented: $showProfileEdit) {
                ProfileEditView()
            }
        }
    }

    // MARK: - Sections

    private var profileSection: some View {
        Section {
            Button {
                showProfileEdit = true
            } label: {
                ProfileRow(
                    avatarUrl: authService.profile?.avatarUrl,
                    displayName: displayName,
                    email: authService.currentUserEmail ?? "",
                    initials: initials
                )
            }
        }
    }

    private var subscriptionSection: some View {
        Section("Subscription") {
            if purchaseService.hasProAccess {
                HStack {
                    Label {
                        Text("Pro")
                    } icon: {
                        Image(systemName: "star.fill").foregroundStyle(Color.mfMarigold)
                    }
                    Spacer()
                    Text("Active")
                        .foregroundStyle(Color.mfPine)
                }
            } else {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Label("Upgrade to Pro", systemImage: "star")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(Color.mfMuted)
                    }
                }
            }

            Button("Restore Purchases") {
                restorePurchases()
            }
        }
    }

    private var calendarIntegrationSection: some View {
        Section("Calendar Integration") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Select calendar sources to check for conflicts")
                    .font(.mfCaption)
                    .foregroundStyle(Color.mfMuted)

                AppleCalendarToggle()
                GoogleCalendarToggle()
                ConflictWindowPicker()

                if let error = calendarService.googleCalendarError {
                    Text(error).font(.mfCaption).foregroundStyle(Color.mfMuted)
                }

                if calendarService.googleCalendarLoading {
                    HStack {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("Checking Google Calendar connection...")
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfMuted)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var appSection: some View {
        Section("App") {
            HStack {
                Text("Version")
                Spacer()
                Text("1.0.0")
                    .foregroundStyle(Color.mfMuted)
            }
        }
    }

    private var signOutSection: some View {
        Section {
            Button(role: .destructive) {
                signOut()
            } label: {
                HStack {
                    Spacer()
                    if isSigningOut {
                        ProgressView()
                    } else {
                        Text("Sign Out")
                    }
                    Spacer()
                }
            }
            .disabled(isSigningOut)
        }
    }

    // MARK: - Actions

    private func signOut() {
        isSigningOut = true
        authService.performSessionTask(
            operation: { _ in try await authService.signOut() },
            onFailure: { FailureLog.auth.record("Sign out failed", error: $0) },
            onCompletion: { isSigningOut = false }
        )
    }

    private func restorePurchases() {
        authService.performSessionTask(
            operation: { _ in _ = try await purchaseService.restorePurchases() },
            onFailure: { FailureLog.purchases.record("Restore failed", error: $0) }
        )
    }

}

// MARK: - ProfileRow

struct ProfileRow: View {
    let avatarUrl: String?
    let displayName: String
    let email: String
    let initials: String

    var body: some View {
        HStack(spacing: 12) {
            avatarView
            userInfo
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(Color.mfMuted)
                .font(.mfCaption)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let avatarUrl = avatarUrl,
           !avatarUrl.isEmpty,
           let url = URL(string: avatarUrl) {
            AsyncImage(url: url) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } placeholder: {
                initialsAvatar
            }
            .frame(width: 50, height: 50)
            .clipShape(Circle())
        } else {
            initialsAvatar
        }
    }

    private var initialsAvatar: some View {
        Circle()
            .fill(Color.mfPineTint)
            .frame(width: 50, height: 50)
            .overlay {
                Text(initials)
                    .font(.mfHeading)
                    .foregroundStyle(Color.mfPine)
            }
    }

    private var userInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(displayName)
                .font(.mfHeading)
                .foregroundStyle(Color.mfInk)
            Text(email)
                .font(.mfCaption)
                .foregroundStyle(Color.mfMuted)
        }
    }
}


#Preview("Signed In") {
    SettingsView()
        .previewServices(auth: MockAuthService.signedIn, calendar: MockCalendarService.disabled, purchases: MockPurchaseService.free)
}

#Preview("Pro User") {
    SettingsView()
        .previewServices(auth: MockAuthService.signedIn, calendar: MockCalendarService.allEnabled, purchases: MockPurchaseService.pro)
}
