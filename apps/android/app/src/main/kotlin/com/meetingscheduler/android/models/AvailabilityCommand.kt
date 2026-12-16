package com.meetingscheduler.android.models

import kotlinx.datetime.Instant
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

@Serializable
data class SavedAvailabilityResponse(
    val id: String,
    @SerialName("time_option_id") val timeOptionId: String,
    val status: AvailabilityStatus,
    val note: String? = null,
    @SerialName("updated_at") val updatedAt: Instant,
)

@Serializable
data class AvailabilitySnapshot(
    @SerialName("participant_id") val participantId: String,
    @SerialName("poll_id") val pollId: String,
    val version: Long,
    val comment: String? = null,
    val responses: List<SavedAvailabilityResponse>,
    @SerialName("submitted_at") val submittedAt: Instant? = null,
) {
    fun responseRows() = responses.map {
        AvailabilityResponse(it.id, participantId, it.timeOptionId, it.status, it.note, it.updatedAt, it.updatedAt)
    }
}

@Serializable
data class AvailabilityDraft(
    val responses: Map<String, AvailabilityStatus>,
    val comment: String?,
)

@Serializable
data class AvailabilitySaveRequest(
    val requestId: String,
    val draft: AvailabilityDraft,
    val expectedVersion: Long,
)

/**
 * Retains one logical save across transport failures, plus the unsaved draft and the order of the
 * cards still to answer, so leaving the screen or closing the app loses nothing. Only server
 * results become saved state.
 */
@Serializable
data class AvailabilityRecovery(
    val snapshot: AvailabilitySnapshot?,
    val pending: AvailabilitySaveRequest?,
    val draft: AvailabilityDraft? = null,
    val stackOrder: List<String>? = null,
)

class AvailabilitySaveSession(
    initial: AvailabilityRecovery? = null,
    private val persist: (AvailabilityRecovery) -> Unit = {},
    private val newRequestId: () -> String = { UUID.randomUUID().toString() },
) {
    var snapshot: AvailabilitySnapshot? = initial?.snapshot
        private set
    private var pending: AvailabilitySaveRequest? = initial?.pending
    val pendingDraft get() = pending?.draft
    /** The draft kept from an earlier visit, as the participant left it. */
    var draft: AvailabilityDraft? = initial?.draft
        private set
    /** The order of the cards still to answer, as an unfinished visit left them. */
    var stackOrder: List<String>? = initial?.stackOrder
        private set
    private fun saveRecovery() = persist(AvailabilityRecovery(snapshot, pending, draft, stackOrder))

    /** Keeps the draft and stack order on the device. Nothing is sent. */
    fun keepDraft(draft: AvailabilityDraft?, stackOrder: List<String>?) {
        if (draft == this.draft && stackOrder == this.stackOrder) return
        this.draft = draft
        this.stackOrder = stackOrder
        saveRecovery()
    }

    /**
     * After a save was refused because the answers changed elsewhere: its request can never
     * succeed, so it goes, and the draft waits for the participant to choose on the next visit.
     */
    fun dropRefusedSave() {
        if (pending == null) return
        pending = null
        saveRecovery()
    }

    /** After leaving the poll: its answers are gone, so the saved state and retry go too. */
    fun discard() {
        snapshot = null
        pending = null
        draft = null
        stackOrder = null
        saveRecovery()
    }

    fun acceptLoaded(value: AvailabilitySnapshot) {
        snapshot = value
        pending = null
        saveRecovery()
    }

    suspend fun loadIfCurrent(
        load: suspend () -> AvailabilitySnapshot,
        isCurrent: () -> Boolean,
    ): AvailabilitySnapshot? {
        val value = load()
        if (!isCurrent()) return null
        // A restored retry retains its original expected version, unless it belongs to an earlier
        // membership that was left: its answers were removed and it can never be saved.
        if (pending == null || snapshot?.participantId != value.participantId) acceptLoaded(value)
        return snapshot
    }

    suspend fun save(
        draft: AvailabilityDraft,
        isCurrent: () -> Boolean = { true },
        send: suspend (AvailabilitySaveRequest) -> AvailabilitySnapshot,
    ): AvailabilitySnapshot {
        val current = checkNotNull(snapshot) { "Load your saved availability before saving." }
        val request = pending?.takeIf { it.draft == draft }
            ?: AvailabilitySaveRequest(newRequestId(), draft.copy(responses = draft.responses.toMap()), current.version)
                .also { pending = it; saveRecovery() }
        val saved = send(request) // A thrown error keeps both the original snapshot and pending request.
        if (!isCurrent()) throw kotlinx.coroutines.CancellationException("Account changed")
        check(saved.participantId == current.participantId && saved.pollId == current.pollId) {
            "The save returned availability for a different participant."
        }
        snapshot = saved
        pending = null
        saveRecovery()
        return saved
    }
}

class AvailabilityVersionConflict : Exception("Your answers changed on another device. Your changes are kept on this device.")
