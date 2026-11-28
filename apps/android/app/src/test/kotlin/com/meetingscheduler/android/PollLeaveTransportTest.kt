package com.meetingscheduler.android

import com.meetingscheduler.android.models.*
import com.meetingscheduler.android.services.*
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.postgrest.Postgrest
import io.ktor.client.engine.mock.*
import io.ktor.http.*
import kotlinx.coroutines.*
import kotlinx.datetime.Instant
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class PollLeaveTransportTest {
    private val stamp = Instant.parse("2026-11-05T12:00:00Z")
    private val joined = Poll("joined", "B", "Joined", status = PollStatus.ACTIVE, createdAt = stamp, updatedAt = stamp)
    private val owned = Poll("owned", "A", "Owned", status = PollStatus.ACTIVE, createdAt = stamp, updatedAt = stamp)
    private val json = headersOf(HttpHeaders.ContentType, "application/json")
    private class Identity : PollSessionIdentity {
        override var pollUserId: String? = "A"
        override var identityGeneration: Long = 1
        override val pollAccessToken: String get() = "token-$pollUserId-$identityGeneration"
    }
    private fun client(engine: MockEngine) = createSupabaseClient("https://poll-leave.invalid", "unit-key") {
        httpEngine = engine
        install(Postgrest)
    }

    @Test(timeout = 15000) fun leaveNamesTheMembershipAndRemovesAJoinedPollButKeepsAnOwnedOne() = runBlocking {
        val bodies = mutableListOf<JsonObject>()
        val client = client(MockEngine { request ->
            assertEquals("/rest/v1/rpc/leave_poll", request.url.encodedPath)
            bodies += Json.parseToJsonElement(request.body.toByteArray().decodeToString()).jsonObject
            respond("""{"left":true}""", headers = json)
        })
        try {
            val cache = PollDetailCache.inMemory()
            val service = PollService(Identity(), client, listTransport = { listOf(owned) to listOf(joined) }, detailCache = cache)
            service.loadMyPolls()
            cache.save("A", PollDetail(joined, emptyList(), emptyList(), emptyList()))
            service.leavePoll("joined", "membership-1")
            service.leavePoll("owned", "membership-2")
            assertEquals(listOf(
                buildJsonObject { put("poll_uuid", "joined"); put("participant_uuid", "membership-1") },
                buildJsonObject { put("poll_uuid", "owned"); put("participant_uuid", "membership-2") },
            ), bodies)
            assertEquals(listOf(owned), service.myPolls)
            assertTrue(service.joinedPolls.isEmpty())
            assertEquals(1, service.listTotalCount)
            assertNull(service.cachedPollDetail("joined"))
        } finally { client.close() }
    }

    @Test(timeout = 15000) fun leavingAClosedPollIsExplained() = runBlocking {
        val client = client(MockEngine {
            respond("""{"code":"42501","message":"Poll is not accepting changes","details":null,"hint":null}""",
                HttpStatusCode.Forbidden, json)
        })
        try {
            val service = PollService(Identity(), client, listTransport = { emptyList<Poll>() to listOf(joined) })
            service.loadMyPolls()
            var failure: Exception? = null
            try { service.leavePoll("joined", "membership") } catch (error: PollLeaveClosed) { failure = error }
            assertNotNull(failure)
            assertEquals(listOf(joined), service.joinedPolls)
        } finally { client.close() }
    }

    @Test(timeout = 15000) fun aListReadStartedBeforeTheLeaveCannotRestoreThePoll() = runBlocking {
        val client = client(MockEngine { respond("""{"left":true}""", headers = json) })
        try {
            var calls = 0
            val pending = CompletableDeferred<Pair<List<Poll>, List<Poll>>>()
            val service = PollService(Identity(), client, listTransport = {
                calls++
                if (calls == 1) emptyList<Poll>() to listOf(joined) else pending.await()
            })
            service.loadMyPolls()
            val reload = launch(start = CoroutineStart.UNDISPATCHED) { service.loadMyPolls() }
            service.leavePoll("joined", "membership")
            pending.complete(emptyList<Poll>() to listOf(joined))
            reload.join()
            assertTrue(service.joinedPolls.isEmpty())
            assertFalse(service.isLoading)
        } finally { client.close() }
    }

    @Test(timeout = 15000) fun aMembershipReplacedElsewhereAsksForAReloadNotARetry() = runBlocking {
        val client = client(MockEngine {
            respond("""{"code":"42501","message":"Poll access denied","details":null,"hint":null}""", HttpStatusCode.Forbidden, json)
        })
        try {
            val service = PollService(Identity(), client, listTransport = { emptyList<Poll>() to listOf(joined) })
            service.loadMyPolls()
            val failure = runCatching { service.leavePoll("joined", "stale") }.exceptionOrNull()
            assertTrue(failure is PollMembershipChanged)
        } finally { client.close() }
    }

    @Test(timeout = 15000) fun aConfirmedLeaveClearsTheStoredRetryForThatPollOnly() = runBlocking {
        val client = client(MockEngine { respond("""{"left":true}""", headers = json) })
        try {
            val stored = mutableMapOf<String, String>()
            val store = AvailabilityRecoveryStore(read = { stored[it] }, write = { key, value -> stored[key] = value })
            val snapshot = AvailabilitySnapshot("membership", "joined", 2, "Kept", emptyList())
            store.open("A", "joined").acceptLoaded(snapshot)
            store.open("A", "owned").acceptLoaded(snapshot.copy(pollId = "owned"))
            val service = PollService(Identity(), client, listTransport = { listOf(owned) to listOf(joined) })
            service.availabilityRecovery = store
            service.leavePoll("joined", "membership")
            assertNull(store.open("A", "joined").snapshot)
            assertEquals("owned", store.open("A", "owned").snapshot?.pollId)
        } finally { client.close() }
    }
}
