package com.meetingscheduler.android

import com.meetingscheduler.android.models.*
import com.meetingscheduler.android.services.LeaveSaveCenter
import com.meetingscheduler.android.services.PollDetailCalendar
import com.meetingscheduler.android.services.PollDetailPolls
import com.meetingscheduler.android.ui.PollDetailModel
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.datetime.Instant
import org.junit.Assert.*
import org.junit.Test
import kotlin.time.Clock

class SwipePollTest {
    private val stamp = Instant.parse("2026-11-04T00:00:00Z")
    private val clock = object : Clock { override fun now() = Instant.parse("2026-11-05T12:00:00Z") }
    private val poll = Poll("poll", "owner", "Planning", status = PollStatus.ACTIVE, timezone = "America/Chicago",
        createdAt = stamp, updatedAt = stamp)
    private val options = listOf("a", "b", "c").mapIndexed { index, id ->
        PollTimeOption(id, "poll", Instant.parse("2026-11-1${index}T15:00:00Z"), Instant.parse("2026-11-1${index}T16:30:00Z"), createdAt = stamp)
    }
    private val host = PollParticipant("host", "poll", userId = "owner", anonymousName = "Dana", accessToken = "", createdAt = stamp, updatedAt = stamp)
    private val member = PollParticipant("member", "poll", userId = "account", accessToken = "", createdAt = stamp, updatedAt = stamp)
    private val detail = PollDetail(poll, options, listOf(host, member), emptyList())
    private val empty = AvailabilitySnapshot("member", "poll", 1, null, emptyList())
    private fun saved(version: Long, vararg answers: Pair<String, AvailabilityStatus>, comment: String? = null) =
        AvailabilitySnapshot("member", "poll", version, comment, answers.map { (id, status) ->
            SavedAvailabilityResponse("r-$id", id, status, updatedAt = stamp)
        })

    private class FakePolls(val detail: PollDetail, var snapshot: AvailabilitySnapshot) : PollDetailPolls {
        override var creationAccountId: String? = "account"
        override val creationAccountKey get() = "$creationAccountId"
        var session = AvailabilitySaveSession(persist = { stored = it })
        var stored: AvailabilityRecovery? = null
        val sent = mutableListOf<AvailabilitySaveRequest>()
        var fails = false
        override fun availabilitySession(pollId: String) = session
        override suspend fun loadPollDetail(pollId: String) = detail
        override suspend fun joinPoll(pollId: String): PollParticipant = error("unexpected join")
        override suspend fun leavePoll(pollId: String, participantId: String) = error("unexpected leave")
        override suspend fun getAvailability(pollId: String) = snapshot
        override suspend fun saveAvailability(pollId: String, request: AvailabilitySaveRequest): AvailabilitySnapshot {
            sent += request
            if (fails) throw java.io.IOException("offline")
            if (request.expectedVersion != snapshot.version) throw AvailabilityVersionConflict()
            snapshot = AvailabilitySnapshot("member", "poll", snapshot.version + 1, request.draft.comment,
                request.draft.responses.map { (id, status) -> SavedAvailabilityResponse("r-$id", id, status, updatedAt = SAVED_AT) })
            return snapshot
        }
        override suspend fun updatePoll(draft: PollEditDraft): Poll = error("unexpected edit")
        companion object { val SAVED_AT: Instant = Instant.parse("2026-11-05T12:00:00Z") }
        override suspend fun updatePollStatus(pollId: String, status: PollStatus) {}
        override suspend fun finalizePoll(pollId: String, timeOptionId: String): Poll = error("unexpected finalize")
    }

    private class FakeCalendar(var check: CalendarCheck = CalendarCheck.NONE, val connected: Boolean = true) : PollDetailCalendar {
        override val calendarError: String? = null
        override var conflictWindow = ConflictWindow.NONE
        override val isCalendarConnected get() = connected
        override suspend fun refreshGoogleCalendarConnection() {}
        override suspend fun checkPollConflicts(options: List<PollTimeOption>, pollTimeZone: String, window: ConflictWindow) = check
    }

    private suspend fun loaded(polls: FakePolls, calendar: FakeCalendar = FakeCalendar()) =
        PollDetailModel("poll", polls, calendar, clock).also { it.load() }

    // MARK: Gesture

    @Test fun releasesPastNinetyAnswerAndUpWinsOverSideways() {
        assertNull(SwipePoll.answer(89f, 0f))
        assertEquals(AvailabilityStatus.AVAILABLE, SwipePoll.answer(90f, 0f))
        assertEquals(AvailabilityStatus.UNAVAILABLE, SwipePoll.answer(-90f, 10f))
        assertEquals(AvailabilityStatus.MAYBE, SwipePoll.answer(120f, -90f))
    }

    @Test fun theStampFadesInOverNinetyAndTheCardBehindPromotesAtOneTwenty() {
        assertEquals(AvailabilityStatus.MAYBE, SwipePoll.leading(10f, -20f))
        assertNull(SwipePoll.leading(4f, 0f))
        val half = SwipePoll.progress(45f, 0f)
        assertEquals(0.5f, half.stamp, 0.001f)
        assertEquals(0.06f, half.tint, 0.001f)
        assertEquals(1f, SwipePoll.progress(200f, 0f).stamp, 0.001f)
        assertEquals(1f, SwipePoll.progress(0f, -120f).promote, 0.001f)
    }

    @Test fun storedOrderLeadsThenNewOptionsFollowInPollOrder() {
        assertEquals(listOf("c", "a", "d"), SwipePoll.stackOrder(listOf("a", "b", "c", "d"), setOf("b"), listOf("c", "x", "a")))
        assertEquals(listOf("b", "a"), SwipePoll.skipped(listOf("a", "b")))
        assertEquals(listOf("a"), SwipePoll.skipped(listOf("a")))
    }

    @Test fun changesCountEachAnswerAndTheCommentOnce() {
        val saved = mapOf("a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE)
        val draft = mapOf("a" to AvailabilityStatus.UNAVAILABLE, "b" to AvailabilityStatus.MAYBE)
        assertEquals(1, SwipePoll.unsavedChangeCount(draft, saved, " Hi ", "Hi"))
        assertEquals(2, SwipePoll.unsavedChangeCount(draft, saved, "Hello", "Hi"))
        assertEquals("1 hr 30 min", SwipePoll.durationLabel(options[0].startTime, options[0].endTime))
        assertEquals(listOf(AvailabilityStatus.AVAILABLE to 1, AvailabilityStatus.UNAVAILABLE to 1),
            SwipePoll.counts(mapOf("a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.UNAVAILABLE)))
    }

    // MARK: Stack

    @Test fun answeringEveryCardSavesTheWholeResponseOnce() = runBlocking<Unit> {
        val polls = FakePolls(detail, empty)
        val model = loaded(polls)
        assertTrue(model.isInStack)
        assertFalse(model.showsTabs)
        assertFalse(model.canUndoAnswer)
        assertFalse(model.answerTop(AvailabilityStatus.AVAILABLE))
        assertFalse(model.answerTop(AvailabilityStatus.MAYBE))
        assertTrue(polls.sent.isEmpty())
        assertTrue(model.answerTop(AvailabilityStatus.UNAVAILABLE))
        model.save()
        assertEquals(1, polls.sent.size)
        assertEquals(mapOf("a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE),
            polls.sent.single().draft.responses)
        assertFalse(model.isInStack)
        assertTrue(model.hasSavedResponse)
        assertFalse(model.isReturning)
        assertEquals(0, model.unsavedChangeCount)
    }

    @Test fun undoPutsTheLastCardBackOnTopAndSkipMovesItToTheBottom() = runBlocking<Unit> {
        val model = loaded(FakePolls(detail, empty))
        assertTrue(model.skipTop())
        assertEquals(listOf("b", "c", "a"), model.stack)
        model.answerTop(AvailabilityStatus.AVAILABLE)
        assertEquals("b", model.undoLastAnswer())
        assertEquals(listOf("b", "c", "a"), model.stack)
        assertNull(model.localResponses["b"])
        assertNull(model.undoLastAnswer())
    }

    @Test fun skipWithOneCardLeftDoesNothing() = runBlocking<Unit> {
        val model = loaded(FakePolls(detail, empty))
        model.answerTop(AvailabilityStatus.AVAILABLE)
        model.answerTop(AvailabilityStatus.AVAILABLE)
        assertFalse(model.skipTop())
        assertEquals(listOf("c"), model.stack)
    }

    @Test fun leavingMidStackKeepsAnswersAndOrderOnTheDeviceAndSendsNothing() = runBlocking<Unit> {
        val polls = FakePolls(detail, empty)
        val model = loaded(polls)
        model.skipTop()
        model.answerTop(AvailabilityStatus.MAYBE)
        assertNull(model.leaveSave())
        // A new screen on the same device picks up where the participant left off.
        val restored = AvailabilitySaveSession(polls.stored)
        polls.session = restored
        val next = loaded(polls)
        assertEquals(mapOf("b" to AvailabilityStatus.MAYBE), next.localResponses)
        assertEquals(listOf("c", "a"), next.stack)
        assertTrue(polls.sent.isEmpty())
    }

    @Test fun returningShowsSavedAnswersWithoutTheStack() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        assertFalse(model.isInStack)
        assertTrue(model.isReturning)
        assertEquals("Dana", model.hostName)
    }

    @Test fun theHostAnswersInTheStackButKeepsTabs() = runBlocking<Unit> {
        val polls = FakePolls(detail.copy(poll = poll.copy(creatorId = "account")), empty)
        val model = loaded(polls)
        assertTrue(model.isInStack)
        assertTrue(model.showsTabs)
    }

    // MARK: Later edits

    @Test fun editsStayADraftUntilUpdateAndDiscardSendsNothing() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        model.updateComment("Late by 5")
        assertEquals(2, model.unsavedChangeCount)
        assertTrue(model.canUpdateResponse)
        model.discardChanges()
        assertEquals(0, model.unsavedChangeCount)
        assertTrue(polls.sent.isEmpty())
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        model.save()
        assertEquals(1, polls.sent.size)
        assertEquals(0, model.unsavedChangeCount)
    }

    @Test fun aFailedUpdateKeepsTheDraftAndSaysTryAgain() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.MAYBE, "a")
        polls.fails = true
        model.save()
        assertEquals("Couldn't save. Try again", model.saveError)
        assertEquals(1, model.unsavedChangeCount)
    }

    @Test fun anEditMadeWhileSavingStaysUnsaved() = runBlocking<Unit> {
        val reply = kotlinx.coroutines.CompletableDeferred<Unit>()
        val base = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val slow = object : PollDetailPolls by base {
            override suspend fun saveAvailability(pollId: String, request: AvailabilitySaveRequest): AvailabilitySnapshot {
                reply.await()
                return base.saveAvailability(pollId, request)
            }
        }
        val model = PollDetailModel("poll", slow, FakeCalendar(), clock).also { it.load() }
        model.pick(AvailabilityStatus.MAYBE, "a")
        val saving = async(start = CoroutineStart.UNDISPATCHED) { model.save() }
        assertTrue(model.isSaving)
        assertFalse(model.canUpdateResponse)
        model.pick(AvailabilityStatus.UNAVAILABLE, "b")
        reply.complete(Unit)
        saving.await()
        assertEquals(AvailabilityStatus.MAYBE, model.savedResponses["a"])
        assertEquals(AvailabilityStatus.UNAVAILABLE, model.localResponses["b"])
        assertEquals(1, model.unsavedChangeCount)
    }

    @Test fun aDraftOlderThanTheSavedAnswersAsksWhichToKeep() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        // Another device saves before this draft is sent.
        polls.snapshot = saved(5, "a" to AvailabilityStatus.MAYBE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.MAYBE)
        polls.session = AvailabilitySaveSession(polls.stored, persist = { polls.stored = it })
        val next = loaded(polls)
        assertTrue(next.hasVersionConflict)
        next.keepMine()
        assertFalse(next.hasVersionConflict)
        assertEquals(6L, polls.snapshot.version)
        assertEquals(AvailabilityStatus.UNAVAILABLE, polls.snapshot.responses.first { it.timeOptionId == "a" }.status)
    }

    @Test fun useTheLatestDropsTheDraft() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        polls.snapshot = saved(5, "a" to AvailabilityStatus.MAYBE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.MAYBE)
        model.save()
        assertTrue(model.hasVersionConflict)
        model.useLatest()
        assertFalse(model.hasVersionConflict)
        assertEquals(AvailabilityStatus.MAYBE, model.localResponses["a"])
        assertEquals(0, model.unsavedChangeCount)
    }

    // MARK: Leaving

    @Test fun leavingWithChangesSavesWithUndoThatPutsTheEarlierAnswersBack() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE, comment = "Hi"))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        val center = LeaveSaveCenter(this)
        val leaving = checkNotNull(model.leaveSave())
        // While it runs, coming back to the screen can't start a second save.
        assertNull(model.leaveSave())
        center.finish(leaving).join()
        assertEquals(LeaveSaveCenter.Toast.Updated, center.toast)
        assertEquals(AvailabilityStatus.UNAVAILABLE, polls.snapshot.responses.first { it.timeOptionId == "a" }.status)
        // A model still on the back stack learns the answers are saved.
        assertFalse(model.isSaving)
        assertEquals(0, model.unsavedChangeCount)
        center.undo()?.join()
        assertEquals(AvailabilityStatus.AVAILABLE, model.localResponses["a"])
        assertEquals(LeaveSaveCenter.Toast.Undone, center.toast)
        assertEquals(2, center.savedCount)
        assertEquals(AvailabilityStatus.AVAILABLE, polls.snapshot.responses.first { it.timeOptionId == "a" }.status)
        assertEquals("Hi", polls.snapshot.comment)
        assertEquals(2, polls.sent.size)
    }

    @Test fun anEditMadeWhileALeaveSaveRunsStaysADraft() = runBlocking<Unit> {
        val reply = kotlinx.coroutines.CompletableDeferred<Unit>()
        val base = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val slow = object : PollDetailPolls by base {
            override suspend fun saveAvailability(pollId: String, request: AvailabilitySaveRequest): AvailabilitySnapshot {
                reply.await()
                return base.saveAvailability(pollId, request)
            }
        }
        val model = PollDetailModel("poll", slow, FakeCalendar(), clock).also { it.load() }
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        val center = LeaveSaveCenter(this)
        val finishing = center.finish(checkNotNull(model.leaveSave()))
        // Back from Group results before the save returns, the participant changes another answer.
        model.pick(AvailabilityStatus.AVAILABLE, "c")
        reply.complete(Unit)
        finishing.join()
        assertEquals(AvailabilityStatus.UNAVAILABLE, model.savedResponses["a"])
        assertEquals(AvailabilityStatus.AVAILABLE, model.localResponses["c"])
        assertEquals(1, model.unsavedChangeCount)
        assertEquals(AvailabilityStatus.AVAILABLE, base.stored?.draft?.responses?.get("c"))
    }

    @Test fun leavingWithoutChangesOrInTheBackgroundShowsNoToast() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        assertNull(model.leaveSave())
        model.pick(AvailabilityStatus.MAYBE, "c")
        val center = LeaveSaveCenter(this)
        center.finish(checkNotNull(model.leaveSave()), announces = false).join()
        assertNull(center.toast)
        assertEquals(1, polls.sent.size)
    }

    @Test fun aFailedLeaveSaveKeepsTheRetryOnTheDevice() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.MAYBE, "c")
        polls.fails = true
        val center = LeaveSaveCenter(this)
        center.finish(checkNotNull(model.leaveSave())).join()
        assertEquals(LeaveSaveCenter.Toast.Failed, center.toast)
        assertEquals(AvailabilityStatus.MAYBE, polls.stored?.pending?.draft?.responses?.get("c"))
    }

    @Test fun aLeaveSaveRefusedForAChangeElsewhereAsksWhichToKeep() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.UNAVAILABLE, "a")
        polls.snapshot = saved(5, "a" to AvailabilityStatus.MAYBE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.MAYBE)
        LeaveSaveCenter(this).finish(checkNotNull(model.leaveSave())).join()
        // A screen still open shows the choice at once.
        assertTrue(model.hasVersionConflict)
        assertFalse(model.isSaving)
        // A screen opened later asks too, instead of resending the refused request.
        assertNull(polls.stored?.pending)
        val next = loaded(polls)
        assertTrue(next.hasVersionConflict)
        assertEquals(AvailabilityStatus.UNAVAILABLE, next.localResponses["a"])
    }

    @Test fun aScreenReopenedDuringALeaveSaveSharesItsSession() = runBlocking<Unit> {
        val disk = mutableMapOf<String, String>()
        val store = com.meetingscheduler.android.services.AvailabilityRecoveryStore({ disk[it] }, { key, value -> disk[key] = value })
        assertSame(store.open("account", "poll"), store.open("account", "poll"))
        store.clear("account", "poll")
        assertNull(store.open("account", "poll").snapshot)
    }

    @Test fun anotherAccountCannotUndoTheLeaveSave() = runBlocking<Unit> {
        val polls = FakePolls(detail, saved(4, "a" to AvailabilityStatus.AVAILABLE, "b" to AvailabilityStatus.MAYBE, "c" to AvailabilityStatus.UNAVAILABLE))
        val model = loaded(polls)
        model.pick(AvailabilityStatus.MAYBE, "c")
        val center = LeaveSaveCenter(this)
        center.finish(checkNotNull(model.leaveSave())).join()
        polls.creationAccountId = "someone"
        assertNull(center.undo())
        assertNull(center.toast)
        assertEquals(1, polls.sent.size)
    }

    // MARK: Calendar and results

    @Test fun cardsShowFreeBusyAndUncheckedOnlyWithACalendar() = runBlocking<Unit> {
        val check = CalendarCheck(busy = setOf("a"), unchecked = setOf("c"), checkedSources = listOf(com.meetingscheduler.android.services.CalendarSource.GOOGLE_CALENDAR),
            googleBusy = mapOf("a" to listOf(BusyInterval(options[0].startTime, options[0].endTime))))
        val model = loaded(FakePolls(detail, empty), FakeCalendar(check))
        model.checkCalendar()
        val busy = model.cardCalendar("a") as CardCalendar.Busy
        assertEquals("Busy", busy.rows.single().title)
        assertTrue(busy.rows.single().detail.startsWith("Google Calendar · "))
        assertEquals(CardCalendar.Free, model.cardCalendar("b"))
        assertEquals(CardCalendar.Unchecked, model.cardCalendar("c"))
        // Conflicts never answer for the participant.
        assertTrue(model.localResponses.isEmpty())
        val without = loaded(FakePolls(detail, empty), FakeCalendar(check, connected = false))
        assertEquals(CardCalendar.Hidden, without.cardCalendar("a"))
    }

    @Test fun groupResultsRankTheBestDayAndNameWhoIsLeft() {
        val sam = PollParticipant("sam", "poll", anonymousName = "Sam", accessToken = "", createdAt = stamp, updatedAt = stamp)
        fun answer(who: String, option: String, status: AvailabilityStatus) =
            AvailabilityResponse("$who-$option", who, option, status, createdAt = stamp, updatedAt = stamp)
        val results = GroupResults(detail.copy(participants = listOf(host, member, sam), responses = listOf(
            answer("host", "b", AvailabilityStatus.AVAILABLE), answer("member", "b", AvailabilityStatus.AVAILABLE),
            answer("host", "a", AvailabilityStatus.MAYBE), answer("member", "a", AvailabilityStatus.UNAVAILABLE),
        )), "member")
        assertEquals(listOf("b", "a", "c"), results.rows.map { it.option.id })
        assertTrue(results.rows.first().isBest)
        assertEquals(AvailabilityStatus.AVAILABLE, results.rows.first().mine)
        assertEquals(1, results.rows.first().waiting)
        assertTrue(results.footer.endsWith("Dana picks the final day."))
        assertTrue(results.footer.contains("Sam"))
    }
}
