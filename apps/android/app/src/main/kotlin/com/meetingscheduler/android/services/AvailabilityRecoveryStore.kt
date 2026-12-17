package com.meetingscheduler.android.services

import com.meetingscheduler.android.models.AvailabilityRecovery
import com.meetingscheduler.android.models.AvailabilitySaveSession
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Account-scoped durable retry envelopes; switching accounts never deletes work. */
class AvailabilityRecoveryStore(
    private val read: (String) -> String?,
    private val write: (String, String) -> Unit,
) {
    private val json = Json { encodeDefaults = true }
    // One session per account and poll, so a screen reopened while a leave save still runs shares
    // that save's state instead of starting from what was on disk before it.
    private val sessions = mutableMapOf<String, AvailabilitySaveSession>()

    fun open(accountId: String, pollId: String): AvailabilitySaveSession {
        val key = key(accountId, pollId)
        return sessions.getOrPut(key) {
            // Corrupt recovery fails closed rather than replacing a possibly committed save.
            val recovery = read(key)?.let { json.decodeFromString<AvailabilityRecovery>(it) }
            AvailabilitySaveSession(initial = recovery, persist = { write(key, json.encodeToString(it)) })
        }
    }

    /** After the account leaves the poll: the removed answers must not come back on a later visit. */
    fun clear(accountId: String, pollId: String) {
        sessions.remove(key(accountId, pollId))
        write(key(accountId, pollId), json.encodeToString(AvailabilityRecovery(snapshot = null, pending = null)))
    }

    private fun key(accountId: String, pollId: String) = "$accountId:$pollId"
}
