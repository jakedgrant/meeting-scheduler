import SwiftUI
import Shared

struct AuthView: View {
    @Environment(\.authService) var authService

    @State var email = ""
    @State var password = ""
    @State var isLoading = false
    @State var errorMessage: String?
    @State var showMagicLinkSent = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                logoHeader
                oauthButtons
                    .padding(.top, 8)
                divider
                magicLinkSection
                errorMessageView
                Spacer()
            }
            .padding()
            .readableWidth()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .meetfulBackground()
            .navigationDestination(isPresented: $showMagicLinkSent) {
                MagicLinkSentView(email: email) {
                    showMagicLinkSent = false
                }
            }
        }
    }

    // MARK: - Subviews
    
    private var logoHeader: some View {
        Group {
            LogoTitle()
            
            Text("Find the perfect meeting time")
                .foregroundStyle(Color.mfMuted)
                .font(.mfTitle)
                .multilineTextAlignment(.center)
        }
    }

    private var oauthButtons: some View {
        VStack(spacing: 12) {
            Button(action: signInWithGoogle) {
                HStack {
                    Image(systemName: "globe")
                    Text("Continue with Google")
                }
                .frame(maxWidth: .infinity)
                .padding(8)
            }
            .disabled(isLoading)
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Color.mfOnPine)

            Button(action: signInWithApple) {
                HStack {
                    Image(systemName: "apple.logo")
                    Text("Continue with Apple")
                }
                .frame(maxWidth: .infinity)
                .padding(8)
                .foregroundStyle(.white)
            }
            .disabled(isLoading)
            .buttonStyle(.borderedProminent)
            .tint(.black)
        }
    }

    private var divider: some View {
        ZStack(alignment: .center) {
            Divider()
            Text("or")
                .foregroundStyle(Color.mfMuted)
                .font(.mfCaption)
                .padding(8)
                .background(Color.mfPaper)
        }
    }

    private var isAppReviewAccount: Bool { Config.isAppReviewAccount(email) }

    private var magicLinkSection: some View {
        VStack(spacing: 12) {
            CapsuleTextField(
                placeholder: "Email", text: $email,
                action: isAppReviewAccount ? signInWithPassword : signInWithMagicLink
            ) {
                submitButtonContent
            }
            .textContentType(.emailAddress)
            #if os(iOS)
            .keyboardType(.emailAddress)
            .autocapitalization(.none)
            #endif

            if isAppReviewAccount {
                CapsuleTextField(placeholder: "Password", text: $password, isSecure: true, action: signInWithPassword) {
                    submitButtonContent
                }
                .textContentType(.password)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isAppReviewAccount)
        .disabled(isLoading)
    }

    @ViewBuilder
    private var submitButtonContent: some View {
        if isLoading {
            ProgressView()
                .tint(Color.mfOnPine)
        } else {
            Image(systemName: "arrow.right")
                .fontWeight(.semibold)
        }
    }

    @ViewBuilder
    private var errorMessageView: some View {
        if let error = errorMessage {
            Text(error)
                .foregroundStyle(Color.mfDanger)
                .font(.mfCaption)
        }
    }

    // MARK: - Actions

    private func signInWithGoogle() {
        isLoading = true
        errorMessage = nil
        authService.performSessionTask(
            operation: { _ in try await authService.signInWithGoogle() },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isLoading = false }
        )
    }

    private func signInWithApple() {
        isLoading = true
        errorMessage = nil
        authService.performSessionTask(
            operation: { _ in try await authService.signInWithApple() },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isLoading = false }
        )
    }

    private func signInWithMagicLink() {
        isLoading = true
        errorMessage = nil
        authService.performSessionTask(
            operation: { _ in try await authService.signInWithMagicLink(email: email) },
            onSuccess: { _ in showMagicLinkSent = true },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isLoading = false }
        )
    }

    private func signInWithPassword() {
        guard !password.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        authService.performSessionTask(
            operation: { _ in try await authService.signInWithPassword(email: email, password: password) },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isLoading = false }
        )
    }
}

#Preview {
    AuthView()
        .previewServices(auth: MockAuthService.signedOut)
}
