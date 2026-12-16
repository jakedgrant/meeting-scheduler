import Foundation

/// Protocol describing the public interface of AuthService for dependency injection and testing.
@MainActor
public protocol AuthServiceProtocol: AnyObject, Observable, Sendable {
    // MARK: - Properties

    var sessionGeneration: UInt64 { get }
    var profile: Profile? { get }
    var isLoading: Bool { get }
    var isAuthenticated: Bool { get }

    /// Convenience accessor for the current user's ID (avoids exposing Supabase User type).
    var currentUserId: UUID? { get }

    /// Convenience accessor for the current user's email.
    var currentUserEmail: String? { get }

    // MARK: - Auth Lifecycle

    func initialize() async
    func handleDeepLink(url: URL) async

    // MARK: - Sign In

    func signInWithGoogle() async throws
    func signInWithApple() async throws
    func signInWithMagicLink(email: String) async throws
    func signInWithPassword(email: String, password: String) async throws

    // MARK: - Sign Out

    func signOut() async throws

    // MARK: - Profile

    func updateProfile(displayName: String?, avatarUrl: String?, timezone: String?) async throws
    /// Saves the calendar conflict window to the profile, so every device applies it.
    func updateConflictWindow(_ window: ConflictWindow) async throws

    // MARK: - Onboarding

    var onboardingStatus: OnboardingStatus { get }
    /// Shows the name at once and stores it in the background; see `DisplayNameInput.stored(_:)`.
    func saveOnboardingName(_ name: String)
    /// Records completion on this device at once and on the server in the background.
    func completeOnboarding()
}
