package com.meetingscheduler.android.services

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.meetingscheduler.android.FailureLog
import com.meetingscheduler.android.models.*
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.rpc
import kotlinx.datetime.Instant
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import java.text.SimpleDateFormat
import java.util.*

private const val TAG = "PollService"

@Serializable
private data class JoinPollResult(val participant: PollParticipant, val created: Boolean)

@Serializable
private data class LeavePollResult(val left: Boolean)

interface PollSessionIdentity {
    val pollUserId: String?
    val identityGeneration: Long
    val pollAccessToken: String? get() = null
}

private class AccountRequestIdentity(val accountKey: String, val token: String?) :
    kotlin.coroutines.AbstractCoroutineContextElement(Key) {
    companion object Key : kotlin.coroutines.CoroutineContext.Key<AccountRequestIdentity>
}

/** Process-lifetime poll state (F13); callers own the coroutine that runs each request. */
@OptIn(io.github.jan.supabase.annotations.SupabaseInternal::class, io.github.jan.supabase.annotations.SupabaseExperimental::class)
class PollService(
    private val authService: PollSessionIdentity,
    private val supabase: io.github.jan.supabase.SupabaseClient,
    private val createTransport: (suspend (PollCreationRequest) -> PollCreationResult)? = null,
    private val listTransport: (suspend () -> Pair<List<Poll>, List<Poll>>)? = null,
    private val detailCache: PollDetailCache = PollDetailCache.inMemory(),
) : PollDetailPolls, PollCreationPolls, PollListPolls {
    private val timeRangeFormatter = SimpleDateFormat("MMM d, h:mm a", Locale.getDefault())

    override var myPolls by mutableStateOf<List<Poll>>(emptyList())
        private set
    override var createdPolls by mutableStateOf<List<Poll>>(emptyList())
        private set
    override var joinedPolls by mutableStateOf<List<Poll>>(emptyList())
        private set
    override var isLoading by mutableStateOf(false)
        private set

    override var isLoadingMore by mutableStateOf(false)
        private set
    override var listLoadError by mutableStateOf<String?>(null)
        private set
    override var listTotalCount by mutableStateOf<Int?>(null)
        private set
    private var nextListCursor by mutableStateOf<String?>(null)
    override val hasMorePolls: Boolean get() = nextListCursor != null
    private var listCursors = emptySet<String>()
    private var retryLoadsMore = false
    override var pollParticipantCounts by mutableStateOf<Map<String, Int>>(emptyMap())
        private set
    override var pollTimeRanges by mutableStateOf<Map<String, Pair<Instant, Instant>>>(emptyMap())
        private set

    private var creationRevision = 0L
    private var pollStateAccountKey: String? = null
    private var cacheAccountId: String? = null
    private val detailRevisions = mutableMapOf<String, Long>()

    private fun invalidateDetail(pollId: String) {
        detailRevisions[pollId] = (detailRevisions[pollId] ?: 0) + 1
        creationAccountId?.let { detailCache.remove(it, pollId) }
    }

    override fun cachedPollDetail(pollId: String): PollDetail? {
        selectPollAccount()
        return creationAccountId?.let { detailCache.detail(it, pollId) }
    }

    fun resetSession() { selectPollAccount() }

    private fun selectPollAccount() {
        if (pollStateAccountKey == creationAccountKey) return
        pollStateAccountKey = creationAccountKey
        if (cacheAccountId != creationAccountId) {
            cacheAccountId?.let(detailCache::clearAccount)
            cacheAccountId = creationAccountId
        }
        detailRevisions.clear()
        creationRevision += 1
        myPolls = emptyList()
        createdPolls = emptyList()
        joinedPolls = emptyList()
        isLoading = false
        isLoadingMore = false
        listLoadError = null
        listTotalCount = null
        nextListCursor = null
        listCursors = emptySet()
        retryLoadsMore = false
        pollParticipantCounts = emptyMap()
        pollTimeRanges = emptyMap()
    }

    /** A list read started before a local list change cannot restore the old rows. */
    private fun fenceListReads() {
        creationRevision += 1
        if (isLoading && listTotalCount == null) {
            retryLoadsMore = false
            listLoadError = "Refresh to load your poll history."
        }
        isLoading = false
        isLoadingMore = false
    }

    private suspend fun <T> withSession(action: suspend () -> T): T {
        val key = creationAccountKey
        if (creationAccountId == null) throw PollError.NotAuthenticated
        try {
            val identity = AccountRequestIdentity(key, authService.pollAccessToken)
            val result = kotlinx.coroutines.withContext(identity) { action() }
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            if (key != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed")
            return result
        } catch (error: Exception) {
            if (key != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed")
            throw error
        }
    }

    private suspend fun <T> withDetailMutation(pollId: String, action: suspend () -> T): T = withSession {
        val key = creationAccountKey
        invalidateDetail(pollId)
        try { action() }
        finally {
            // A read during an ambiguous command must not restore its pre-command snapshot.
            if (key == creationAccountKey) invalidateDetail(pollId)
        }
    }

    private suspend fun requestCredential(): String {
        val identity = checkNotNull(kotlinx.coroutines.currentCoroutineContext()[AccountRequestIdentity])
        if (identity.accountKey != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed before dispatch")
        return identity.token ?: throw PollError.NotAuthenticated
    }

    private suspend inline fun <reified T : Any> accountRpc(function: String, parameters: T): io.github.jan.supabase.postgrest.result.PostgrestResult {
        val credential = requestCredential()
        return accountPostgrest(supabase, credential).rpc(function, parameters)
    }

    var availabilityRecovery: AvailabilityRecoveryStore? = null
    override fun availabilitySession(pollId: String): AvailabilitySaveSession =
        availabilityRecovery?.open(checkNotNull(creationAccountId), pollId) ?: AvailabilitySaveSession()

    // MARK: - Formatting

    override fun formatTimeRange(earliest: Instant, latest: Instant): String {
        val earliestDate = Date.from(java.time.Instant.ofEpochMilli(earliest.toEpochMilliseconds()))
        val latestDate = Date.from(java.time.Instant.ofEpochMilli(latest.toEpochMilliseconds()))
        return "${timeRangeFormatter.format(earliestDate)} - ${timeRangeFormatter.format(latestDate)}"
    }

    // MARK: - Load Polls

    override suspend fun loadMyPolls() = loadPollPage(refresh = true)

    override suspend fun loadMorePolls() = loadPollPage(refresh = false)

    override suspend fun retryPollLoad() = loadPollPage(refresh = !retryLoadsMore)

    private suspend fun loadPollPage(refresh: Boolean) {
        selectPollAccount()
        val userId = authService.pollUserId ?: return
        if (!refresh && (isLoading || isLoadingMore || nextListCursor == null)) return
        val cursor = if (refresh) null else nextListCursor
        val accountKey = creationAccountKey
        val revision = ++creationRevision
        val identity = AccountRequestIdentity(accountKey, authService.pollAccessToken)
        if (refresh) {
            isLoading = true
            isLoadingMore = false
        } else isLoadingMore = true
        listLoadError = null
        try {
            val page = kotlinx.coroutines.withContext(identity) {
                listTransport?.invoke()?.let { (created, joined) ->
                    PollSummaryPage(created.map { PollSummaryRow(it, "owner", 0, 0, null, null) } +
                        joined.map { PollSummaryRow(it, "member", 0, 0, null, null) }, false, null, created.size + joined.size)
                } ?: accountRpc("list_poll_summaries", buildJsonObject {
                    put("page_size", 50)
                    cursor?.let { put("page_cursor", it) }
                }).decodeAs<PollSummaryPage>()
            }
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            if (creationAccountKey != accountKey || creationRevision != revision) return
            page.validate(userId, refresh, if (refresh) emptySet() else listCursors)
            val old = if (refresh) emptyList() else myPolls
            if (old.map { it.id }.toSet().intersect(page.items.map { it.poll.id }.toSet()).isNotEmpty()) throw IncompletePollRead()
            myPolls = old + page.items.map { it.poll }
            createdPolls = myPolls.filter { it.creatorId == userId }
            joinedPolls = myPolls.filter { it.creatorId != userId }
            listTotalCount = page.totalCount
            nextListCursor = page.nextCursor
            if (refresh) listCursors = emptySet()
            page.nextCursor?.let { listCursors = listCursors + it }
            pollParticipantCounts = (if (refresh) emptyMap() else pollParticipantCounts) + page.items.associate { it.poll.id to it.participantCount }
            pollTimeRanges = (if (refresh) emptyMap() else pollTimeRanges) + page.items.mapNotNull {
                val start = it.earliestStart; val end = it.latestStart
                if (start != null && end != null) it.poll.id to (start to end) else null
            }
        } catch (error: Exception) {
            if (error is kotlinx.coroutines.CancellationException) throw error
            if (creationAccountKey != accountKey || creationRevision != revision) return
            retryLoadsMore = !refresh
            listLoadError = "Polls could not be loaded completely. Please retry."
        } finally {
            if (creationAccountKey == accountKey && creationRevision == revision) {
                isLoading = false
                isLoadingMore = false
            }
        }
    }

    /** Publish only after bounded metadata and the full response traversal pass validation. */
    override suspend fun loadPollDetail(pollId: String): PollDetail = loadPollDetail(pollId, forceRefresh = false)

    override suspend fun refreshPollDetail(pollId: String): PollDetail = loadPollDetail(pollId, forceRefresh = true)

    private suspend fun loadPollDetail(pollId: String, forceRefresh: Boolean): PollDetail = withSession {
        selectPollAccount()
        val account = checkNotNull(creationAccountId)
        if (!forceRefresh) detailCache.detail(account, pollId, freshOnly = true)?.let { return@withSession it }
        val key = creationAccountKey
        val revision = (detailRevisions[pollId] ?: 0) + 1
        detailRevisions[pollId] = revision
        try {
            val detail = readPollDetail(pollId)
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            if (key != creationAccountKey || revision != detailRevisions[pollId])
                throw kotlinx.coroutines.CancellationException("Poll changed during read")
            detailCache.save(account, detail)
            detail
        } catch (error: Exception) {
            if (key == creationAccountKey && revision == detailRevisions[pollId] &&
                error is io.github.jan.supabase.postgrest.exception.PostgrestRestException &&
                error.code in setOf("42501", "PGRST116")) detailCache.remove(account, pollId)
            throw error
        }
    }

    private suspend fun readPollDetail(pollId: String): PollDetail {
        val header = accountRpc("get_poll_detail", buildJsonObject { put("poll_uuid", pollId) }).decodeAs<PollDetailPage>()
        header.validate(pollId)
        var cursor: String? = null
        val cursors = mutableSetOf<String>()
        val rows = mutableListOf<AvailabilityResponse>()
        var expected: Int? = null
        do {
            val page = accountRpc("list_poll_responses", buildJsonObject {
                put("poll_uuid", pollId)
                put("page_size", 500)
                cursor?.let { put("page_cursor", it) }
            }).decodeAs<PollResponsePage>()
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            page.validate(cursors)
            if (cursor == null) expected = page.totalCount
            val total = expected ?: throw IncompletePollRead()
            if (total < 0 || total > header.participants.size * header.timeOptions.size) throw IncompletePollRead()
            rows += page.items
            if (rows.size > total || (page.hasMore && rows.size >= total)) throw IncompletePollRead()
            cursor = page.nextCursor
            cursor?.let { cursors.add(it) }
        } while (cursor != null)
        if (rows.size != expected) throw IncompletePollRead()
        header.validateResponses(rows)
        return PollDetail(header.poll, header.timeOptions, header.participants, rows)
    }

    suspend fun loadPoll(id: String): Poll? = withSession {
        return@withSession try {
            val credential = requestCredential()
            accountPostgrest(supabase, credential)
                .from("polls")
                .select {
                    filter {
                        eq("id", id)
                    }
                }
                .decodeSingle<Poll>()
        } catch (e: Exception) {
            FailureLog.record(TAG, "Failed to load poll", e)
            null
        }
    }

    override suspend fun loadPollByCode(code: String): PollLookupResponse? = withSession {
        return@withSession try {
            val params = buildJsonObject {
                put("code", code.uppercase())
            }
            val response = accountRpc("get_poll_by_code", params)
                .decodeList<PollLookupResponse>()

            response.firstOrNull()
        } catch (e: Exception) {
            FailureLog.record(TAG, "Failed to load poll by code", e)
            null
        }
    }

    // MARK: - Create Poll

    override val creationAccountId: String? get() = authService.pollUserId
    override val creationAccountKey: String get() = "${creationAccountId}:${authService.identityGeneration}"

    override suspend fun createPoll(request: PollCreationRequest): PollCreationResult = withSession {
        selectPollAccount()
        val userId = creationAccountId ?: throw PollError.NotAuthenticated
        val accountKey = creationAccountKey
        val response = try {
            createTransport?.invoke(request) ?: accountRpc("create_poll", request).decodeAs<PollCreationResult>()
        } catch (error: io.github.jan.supabase.postgrest.exception.PostgrestRestException) {
            if (error.code in setOf("42501", "22023", "P0001", "P0002", "22000", "54000")) {
                throw CreationRejected(requireNotNull(error.code))
            }
            throw error
        }
        check(creationAccountKey == accountKey) { "Your account changed. Reopen your saved draft." }
        check(response.poll.creatorId == userId && response.timeOptions.isNotEmpty()
            && response.timeOptions.all { it.pollId == response.poll.id }) { "Creation returned an invalid poll or options." }
        // Install only the authoritative result, once even after a lost reply/replay.
        fenceListReads()
        if (myPolls.none { it.id == response.poll.id }) listTotalCount = listTotalCount?.plus(1)
        pollParticipantCounts = pollParticipantCounts + (response.poll.id to 0)
        val starts = response.timeOptions.map { it.startTime }
        pollTimeRanges = pollTimeRanges + (response.poll.id to (starts.min() to starts.max()))
        createdPolls = listOf(response.poll) + createdPolls.filterNot { it.id == response.poll.id }
        myPolls = listOf(response.poll) + myPolls.filterNot { it.id == response.poll.id }
        return@withSession response
    }

    // MARK: - Time Options

    suspend fun loadTimeOptions(pollId: String): List<PollTimeOption> = withSession {
        return@withSession try {
            val credential = requestCredential()
            accountPostgrest(supabase, credential)
                .from("poll_time_options")
                .select {
                    filter {
                        eq("poll_id", pollId)
                    }
                    order("start_time", order = io.github.jan.supabase.postgrest.query.Order.ASCENDING)
                }
                .decodeList<PollTimeOption>()
        } catch (e: Exception) {
            FailureLog.record(TAG, "Failed to load time options", e)
            emptyList()
        }
    }

    override suspend fun updatePoll(draft: PollEditDraft): Poll = withDetailMutation(draft.original.id) {
        val key = creationAccountKey
        val owner = creationAccountId ?: throw PollError.NotAuthenticated
        require(draft.original.creatorId == owner) { "Only the poll owner can edit its details." }
        val credential = requestCredential()
        val saved = accountPostgrest(supabase, credential).from("polls")
            .update(draft.changes(kotlin.time.Clock.System.now())) {
                filter {
                    eq("id", draft.original.id)
                    eq("creator_id", owner)
                }
                select()
            }.decodeSingle<Poll>()
        kotlinx.coroutines.currentCoroutineContext().ensureActive()
        if (key != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed")
        check(saved.id == draft.original.id && saved.creatorId == owner) { "The saved poll could not be confirmed." }
        fenceListReads()
        myPolls = myPolls.map { if (it.id == saved.id) saved else it }
        createdPolls = createdPolls.map { if (it.id == saved.id) saved else it }
        joinedPolls = joinedPolls.map { if (it.id == saved.id) saved else it }
        saved
    }

    // MARK: - Poll Status

    override suspend fun updatePollStatus(pollId: String, status: PollStatus): Unit = withDetailMutation(pollId) {
        val key = creationAccountKey
        val credential = requestCredential()
        val update = buildJsonObject {
            put("status", status.name.lowercase())
        }

        accountPostgrest(supabase, credential)
            .from("polls")
            .update(update) {
                filter {
                    eq("id", pollId)
                }
            }

        kotlinx.coroutines.currentCoroutineContext().ensureActive()
        if (key != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed")
        // Update local state
        myPolls = myPolls.map { poll ->
            if (poll.id == pollId) poll.copy(status = status) else poll
        }
    }

    override suspend fun finalizePoll(pollId: String, timeOptionId: String): Poll = withDetailMutation(pollId) {
        val key = creationAccountKey
        val saved = accountRpc("finalize_poll", buildJsonObject {
            put("poll_uuid", pollId)
            put("time_option_uuid", timeOptionId)
        }).decodeAs<Poll>()
        if (key != creationAccountKey) throw kotlinx.coroutines.CancellationException("Account changed")
        myPolls = myPolls.map { if (it.id == pollId) saved else it }
        return@withDetailMutation saved
    }

    // MARK: - Participants

    suspend fun loadParticipants(pollId: String): List<PollParticipant> = withSession {
        return@withSession try {
            val credential = requestCredential()
            accountPostgrest(supabase, credential)
                .from("poll_participants")
                .select(columns = io.github.jan.supabase.postgrest.query.Columns.raw("*, profiles(display_name)")) {
                    filter {
                        eq("poll_id", pollId)
                    }
                }
                .decodeList<PollParticipant>()
        } catch (e: Exception) {
            FailureLog.record(TAG, "Failed to load participants", e)
            emptyList()
        }
    }

    override suspend fun joinPoll(pollId: String): PollParticipant = withDetailMutation(pollId) {
        val userId = creationAccountId ?: throw PollError.NotAuthenticated
        val accountKey = creationAccountKey
        try {
            val participant = accountRpc("join_poll", buildJsonObject { put("poll_uuid", pollId) })
                .decodeAs<JoinPollResult>().participant
            if (creationAccountKey != accountKey) throw kotlinx.coroutines.CancellationException("Account changed")
            check(participant.pollId == pollId && participant.userId == userId) { "Join returned a different membership." }
            return@withDetailMutation participant
        } catch (error: Exception) {
            if (creationAccountKey != accountKey) throw kotlinx.coroutines.CancellationException("Account changed")
            if (error is io.github.jan.supabase.postgrest.exception.PostgrestRestException && error.code == "P0003") {
                throw PollCapacityReached()
            }
            if (error is io.github.jan.supabase.postgrest.exception.PostgrestRestException && error.code == "42501") {
                throw PollNotAccepting()
            }
            throw error
        }
    }

    /**
     * Only open polls can be left. Leaving one already left succeeds, so an unconfirmed leave can
     * be retried; naming the membership keeps a stale screen from removing a newer one. A poll the
     * account does not own leaves its list.
     */
    override suspend fun leavePoll(pollId: String, participantId: String): Unit = withDetailMutation(pollId) {
        val userId = creationAccountId ?: throw PollError.NotAuthenticated
        val accountKey = creationAccountKey
        try {
            accountRpc("leave_poll", buildJsonObject {
                put("poll_uuid", pollId)
                put("participant_uuid", participantId)
            }).decodeAs<LeavePollResult>()
        } catch (error: Exception) {
            if (creationAccountKey != accountKey) throw kotlinx.coroutines.CancellationException("Account changed")
            if (error is io.github.jan.supabase.postgrest.exception.PostgrestRestException && error.code == "42501") {
                if (error.error == "Poll is not accepting changes") throw PollLeaveClosed()
                // The membership on screen was replaced elsewhere; retrying with it can never succeed.
                if (error.error == "Poll access denied") throw PollMembershipChanged()
            }
            throw error
        }
        if (creationAccountKey != accountKey) throw kotlinx.coroutines.CancellationException("Account changed")
        // Cleared here as well as in the screen model, so the stored retry goes even if the model
        // was recreated. A cancelled leave skips this; the next availability load drops it instead.
        availabilityRecovery?.clear(userId, pollId)
        if (myPolls.firstOrNull { it.id == pollId }?.creatorId == userId) return@withDetailMutation
        fenceListReads()
        if (myPolls.any { it.id == pollId }) listTotalCount = listTotalCount?.let { maxOf(it - 1, 0) }
        myPolls = myPolls.filterNot { it.id == pollId }
        joinedPolls = joinedPolls.filterNot { it.id == pollId }
        pollParticipantCounts = pollParticipantCounts - pollId
        pollTimeRanges = pollTimeRanges - pollId
    }

    // MARK: - Availability Responses

    suspend fun loadResponses(timeOptionIds: List<String>): List<AvailabilityResponse> = withSession {
        if (timeOptionIds.isEmpty()) return@withSession emptyList()

        return@withSession try {
            val credential = requestCredential()
            accountPostgrest(supabase, credential)
                .from("availability_responses")
                .select {
                    filter {
                        isIn("time_option_id", timeOptionIds)
                    }
                }
                .decodeList<AvailabilityResponse>()
        } catch (e: Exception) {
            FailureLog.record(TAG, "Failed to load responses", e)
            emptyList()
        }
    }

    override suspend fun getAvailability(pollId: String): AvailabilitySnapshot = withSession {
        accountRpc("get_availability", buildJsonObject {
            put("poll_uuid", pollId)
        }).decodeAs<AvailabilitySnapshot>()
    }

    override suspend fun saveAvailability(pollId: String, request: AvailabilitySaveRequest): AvailabilitySnapshot = withDetailMutation(pollId) {
        val params = buildJsonObject {
            put("poll_uuid", pollId)
            put("request_id", request.requestId)
            put("expected_version", request.expectedVersion)
            put("comment", request.draft.comment)
            putJsonArray("responses") {
                request.draft.responses.toSortedMap().forEach { (optionId, status) ->
                    add(buildJsonObject {
                        put("time_option_id", optionId)
                        put("status", status.name.lowercase())
                        put("note", null as String?)
                    })
                }
            }
        }
        return@withDetailMutation try {
            val saved = accountRpc("save_availability", params).decodeAs<AvailabilitySnapshot>()
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            requestCredential()
            saved
        } catch (error: io.github.jan.supabase.postgrest.exception.PostgrestRestException) {
            if (error.code == "PT409") throw AvailabilityVersionConflict()
            throw error
        }
    }

    // MARK: - Poll Limits

    sealed class PollError : Exception() {
        object NotAuthenticated : PollError()
    }
}
