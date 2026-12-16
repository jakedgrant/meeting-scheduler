import Foundation

public struct Profile: Codable, Identifiable, Sendable {
    public let id: UUID
    public let email: String
    public var displayName: String?
    public var avatarUrl: String?
    public var timezone: String
    public let createdAt: Date
    public var updatedAt: Date
    /// When the account finished or skipped onboarding; nil until then.
    public var onboardingCompletedAt: Date?
    /// How near a calendar event can be to a timed option and still conflict.
    public var conflictWindow: ConflictWindow

    enum CodingKeys: String, CodingKey {
        case id, email
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case timezone
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case onboardingCompletedAt = "onboarding_completed_at"
        case conflictWindow = "conflict_window_minutes"
    }

    public init(
        id: UUID,
        email: String,
        displayName: String? = nil,
        avatarUrl: String? = nil,
        timezone: String = "UTC",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        onboardingCompletedAt: Date? = nil,
        conflictWindow: ConflictWindow = .none
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.timezone = timezone
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.onboardingCompletedAt = onboardingCompletedAt
        self.conflictWindow = conflictWindow
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        email = try values.decode(String.self, forKey: .email)
        displayName = try values.decodeIfPresent(String.self, forKey: .displayName)
        avatarUrl = try values.decodeIfPresent(String.self, forKey: .avatarUrl)
        timezone = try values.decode(String.self, forKey: .timezone)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        onboardingCompletedAt = try values.decodeIfPresent(Date.self, forKey: .onboardingCompletedAt)
        // A server that predates the column, or a choice this build doesn't know, checks overlaps only.
        conflictWindow = (try? values.decodeIfPresent(Int.self, forKey: .conflictWindow))
            .flatMap(ConflictWindow.init(rawValue:)) ?? .none
    }
}
