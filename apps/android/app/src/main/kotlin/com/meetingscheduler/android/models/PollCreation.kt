package com.meetingscheduler.android.models

import kotlinx.datetime.Instant
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

/**
 * The plan that funds a poll. The ids and limits mirror packages/shared-config/entitlements.json,
 * and EntitlementContractTest fails when they differ. The server sets each poll's capacity;
 * the client uses these values to describe plans and as the default when a poll row omits it.
 */
@Serializable
enum class PollCreationEntitlement(
    /** The most participant rows a poll funded this way can hold. */
    val participantLimit: Int,
    /** Whether the account can keep any number of draft or active polls. */
    val allowsUnlimitedActivePolls: Boolean,
) {
    @SerialName("free") FREE(10, false),
    @SerialName("pro_access") PRO(50, true),
    @SerialName("team_access") TEAM(100, true),
    @SerialName("event_pass") EVENT_PASS(50, false);

    /** The wire and RevenueCat identifier, taken from the serial name so the two can't differ. */
    val id: String get() = serializer().descriptor.getElementName(ordinal)
}

@Serializable
data class CreationTimeOption(
    @SerialName("start_time") val startTime: Instant,
    @SerialName("end_time") val endTime: Instant,
    @SerialName("is_all_day") val isAllDay: Boolean = false,
)

@Serializable
data class PollCreationPayload(
    val title: String,
    val description: String? = null,
    val location: String? = null,
    val timezone: String,
    @SerialName("closes_at") val closesAt: Instant? = null,
    @SerialName("time_options") val timeOptions: List<CreationTimeOption>,
    @SerialName("use_event_pass") val useEventPass: Boolean = false,
)

@Serializable
data class PollCreationRequest(
    @SerialName("operation_id") val operationId: String,
    val payload: PollCreationPayload,
)

@Serializable
data class PollCreationResult(
    val poll: Poll,
    @SerialName("time_options") val timeOptions: List<PollTimeOption>,
    @SerialName("redeemed_pass_id") val redeemedPassId: String? = null,
    val entitlement: String,
    val replayed: Boolean = false,
)

class CreationRejected(val code: String) : Exception(when (code) {
    "42501" -> "Sign in again before creating this poll. Your draft is saved."
    "22023" -> "Check the title, timezone, deadline and time options, then try again."
    "P0001" -> "Your active poll limit is reached. Close an active poll, use an event pass, or upgrade."
    "P0002" -> "No verified event pass is available. Refresh purchases or create without a pass."
    "22000" -> "This retry has changed. Reopen your saved draft before trying again."
    "54000" -> "A share code could not be allocated. Please try again."
    else -> "Creation was rejected. Your draft is saved."
})

/** `join_poll` refused a signed-in caller: the poll is closed or past its deadline. */
class PollNotAccepting : Exception("This poll is closed and cannot accept new participants.")

class PollCapacityReached : Exception("This poll is full. Ask the organizer for help, then retry joining.")

class PollLeaveClosed : Exception("This poll is closed, so you can no longer leave it.")

class PollMembershipChanged : Exception("Your membership in this poll changed on another device. Reload the poll to see it.")

class CreationStorageFailure : Exception("Could not save your retry. Free device storage and try again.")

/** Save the exact envelope before sending. An uncertain outcome must be resolved before editing. */
class PollCreationSession(
    initial: PollCreationRequest? = null,
    private val persist: (PollCreationRequest?) -> Unit = {},
    private val newId: () -> String = { UUID.randomUUID().toString() },
) {
    var pending: PollCreationRequest? = initial
        private set
    var saved: PollCreationResult? = null
        private set

    suspend fun submit(
        payload: PollCreationPayload,
        send: suspend (PollCreationRequest) -> PollCreationResult,
        isCurrent: () -> Boolean,
    ): PollCreationResult? {
        check(isCurrent()) { "Your account changed. Reopen creation for the current account." }
        saved?.let { return it }
        val request = pending ?: PollCreationRequest(newId(), payload.copy(timeOptions = payload.timeOptions.toList())).also {
            persist(it) // A disk failure prevents a request with unrecoverable retry identity.
            pending = it
        }
        val result = try { send(request) } catch (error: CreationRejected) {
            // A definitive SQL rejection rolled back this operation. Transport errors retain it.
            if (isCurrent() && error.code != "22000") { persist(null); pending = null }
            throw error
        }
        if (!isCurrent()) return null
        check(result.poll.creatorId.isNotEmpty() && result.timeOptions.all { it.pollId == result.poll.id }) {
            "Creation returned an invalid result. Retry the saved operation."
        }
        saved = result
        persist(null)
        pending = null
        return result
    }
}
