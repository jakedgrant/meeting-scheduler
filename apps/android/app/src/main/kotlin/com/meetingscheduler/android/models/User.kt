package com.meetingscheduler.android.models

import kotlinx.datetime.Instant
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class Profile(
    val id: String,
    val email: String,
    @SerialName("display_name")
    val displayName: String? = null,
    @SerialName("avatar_url")
    val avatarUrl: String? = null,
    val timezone: String = "UTC",
    @SerialName("created_at")
    val createdAt: Instant,
    @SerialName("updated_at")
    val updatedAt: Instant,
    /** When the account finished or skipped onboarding; null until then. */
    @SerialName("onboarding_completed_at")
    val onboardingCompletedAt: Instant? = null,
    /** How near a calendar event can be to a timed option and still conflict. */
    @SerialName("conflict_window_minutes")
    val conflictWindow: ConflictWindow = ConflictWindow.NONE,
)
