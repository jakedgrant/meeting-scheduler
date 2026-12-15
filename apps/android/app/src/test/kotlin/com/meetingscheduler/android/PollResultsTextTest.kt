package com.meetingscheduler.android

import com.meetingscheduler.android.models.PollParticipant
import com.meetingscheduler.android.models.PollResultsText
import com.meetingscheduler.android.ui.ResponseSummary
import com.meetingscheduler.android.ui.countsLabel
import kotlinx.datetime.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PollResultsTextTest {
    private val stamp = Instant.parse("2026-11-04T00:00:00Z")

    private fun participant(name: String, answered: Boolean) = PollParticipant(
        name, "poll", anonymousName = name, accessToken = "", createdAt = stamp, updatedAt = stamp,
        submittedAt = if (answered) stamp else null,
    )

    @Test fun theWaitingLineNamesWhoHasNotAnswered() {
        assertNull(PollResultsText.waitingLine(listOf(participant("Ann", true))))
        assertEquals("Still waiting on Sam", PollResultsText.waitingLine(listOf(participant("Ann", true), participant("Sam", false))))
        assertEquals("Still waiting on Sam and Priya", PollResultsText.waitingLine(listOf(participant("Sam", false), participant("Priya", false))))
        assertEquals("Still waiting on A, B, and C", PollResultsText.waitingLine(listOf("A", "B", "C").map { participant(it, false) }))
    }

    @Test fun theDisclosureNamesHowManyOptionsItHides() {
        assertEquals(4, PollResultsText.LEADING_OPTION_COUNT)
        assertEquals("Show 3 more", PollResultsText.moreOptionsLabel(3, expanded = false))
        assertEquals("Show fewer", PollResultsText.moreOptionsLabel(3, expanded = true))
    }

    @Test fun pastThreeNamesTheWaitingLineCountsTheRest() {
        assertEquals("Still waiting on A, B, and 3 others", PollResultsText.waitingLine(listOf("A", "B", "C", "D", "E").map { participant(it, false) }))
    }

    @Test fun theAnsweredLabelCountsSentAnswers() {
        assertEquals("1 of 3 answered", PollResultsText.answeredLabel(listOf(participant("A", true), participant("B", false), participant("C", false))))
    }

    @Test fun theCountsLabelLeavesOutNoResponse() {
        assertEquals("6 yes · 1 maybe · 0 no", ResponseSummary(6, 1, 0, 2).countsLabel)
    }
}
