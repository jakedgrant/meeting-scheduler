package com.meetingscheduler.android.models

import kotlinx.datetime.Instant
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toJavaLocalDate
import kotlinx.datetime.toLocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * The rules behind answering a poll by swiping a stack of cards, one per time option.
 *
 * Right is Available, left Unavailable and up Maybe. Up is checked first, so a diagonal fling
 * toward the top counts as Maybe. Anything short of the threshold springs back.
 */
object SwipePoll {
    /** How far a card travels, in dp, before letting go records an answer. */
    const val THRESHOLD = 90f
    /** How far a card travels before its stamp starts to show which answer it leans toward. */
    const val LEAD_DISTANCE = 8f
    /** How far a card travels before the card behind it is fully promoted. */
    const val PROMOTE_DISTANCE = 120f

    /** The answer a release at this offset records, or null to spring back. */
    fun answer(dx: Float, dy: Float): AvailabilityStatus? = when {
        dy <= -THRESHOLD -> AvailabilityStatus.MAYBE
        dx >= THRESHOLD -> AvailabilityStatus.AVAILABLE
        dx <= -THRESHOLD -> AvailabilityStatus.UNAVAILABLE
        else -> null
    }

    /** The answer the card leans toward while it is dragged, for its stamp and tint. */
    fun leading(dx: Float, dy: Float): AvailabilityStatus? = when {
        -dy > abs(dx) && -dy > LEAD_DISTANCE -> AvailabilityStatus.MAYBE
        dx > LEAD_DISTANCE -> AvailabilityStatus.AVAILABLE
        dx < -LEAD_DISTANCE -> AvailabilityStatus.UNAVAILABLE
        else -> null
    }

    data class Progress(val stamp: Float, val tint: Float, val promote: Float)

    /** How strongly the stamp shows, how strongly the card is tinted, and how far the card behind is promoted. */
    fun progress(dx: Float, dy: Float): Progress {
        val travel = if (leading(dx, dy) == AvailabilityStatus.MAYBE) -dy else abs(dx)
        val stamp = min(1f, max(0f, travel) / THRESHOLD)
        return Progress(stamp, stamp * 0.12f, min(1f, sqrt(dx * dx + dy * dy) / PROMOTE_DISTANCE))
    }

    /**
     * The order of the cards still to answer: a stored order first, for the options it still holds,
     * then any unanswered options in poll order.
     */
    fun stackOrder(options: List<String>, answered: Set<String>, stored: List<String>?): List<String> {
        val open = options.filter { it !in answered }
        if (stored == null) return open
        val kept = stored.filter { it in open }
        return kept + open.filter { it !in kept }
    }

    /** Moves the top card to the bottom. With one card left there is nothing to move. */
    fun skipped(stack: List<String>): List<String> =
        if (stack.size > 1) stack.drop(1) + stack.first() else stack

    /** Each changed, added or removed answer is one change, and a changed comment is one more. */
    fun unsavedChangeCount(
        draft: Map<String, AvailabilityStatus>,
        saved: Map<String, AvailabilityStatus>,
        draftComment: String,
        savedComment: String?,
    ): Int = (draft.keys + saved.keys).count { draft[it] != saved[it] } +
        if (commentChanged(draftComment, savedComment)) 1 else 0

    /** Whether the comment as typed differs from the saved one, ignoring surrounding spaces. */
    fun commentChanged(draft: String, saved: String?): Boolean = draft.trim() != saved.orEmpty()

    /** How many answers have each status, in the order the finished screen lists them, without zeros. */
    fun counts(responses: Map<String, AvailabilityStatus>): List<Pair<AvailabilityStatus, Int>> =
        listOf(AvailabilityStatus.AVAILABLE, AvailabilityStatus.MAYBE, AvailabilityStatus.UNAVAILABLE)
            .map { status -> status to responses.values.count { it == status } }
            .filter { it.second > 0 }

    /** "1 hr 30 min", "45 min", "2 hr". */
    fun durationLabel(start: Instant, end: Instant): String {
        val minutes = max(0L, (end - start).inWholeMinutes)
        val hours = minutes / 60
        val rest = minutes % 60
        return when {
            hours == 0L -> "$rest min"
            rest == 0L -> "$hours hr"
            else -> "$hours hr $rest min"
        }
    }

    /** "1 unsaved change", "3 unsaved changes". */
    fun unsavedLabel(count: Int) = if (count == 1) "1 unsaved change" else "$count unsaved changes"

    /** "Available", "Maybe" or "Unavailable", as the swipe flow names answers. */
    fun label(status: AvailabilityStatus) = when (status) {
        AvailabilityStatus.AVAILABLE -> "Available"
        AvailabilityStatus.MAYBE -> "Maybe"
        AvailabilityStatus.UNAVAILABLE -> "Unavailable"
    }
}

/** One time option as a card in the stack. */
data class SwipeCard(
    val id: String,
    /** "Friday". */
    val weekday: String,
    /** "Jan 15". */
    val date: String,
    /** "7–8:30 PM" or "All day". */
    val time: String,
    /** "1 hr 30 min", or null for an all-day option. */
    val length: String?,
    /** "Friday, January 15, 7–8:30 PM", as buttons and announcements name the option. */
    val spokenName: String,
    /** Its place among all options, counted from 1. */
    val position: Int,
) {
    companion object {
        fun of(
            option: PollTimeOption,
            position: Int,
            pollTimeZone: String,
            zone: TimeZone = TimeZone.currentSystemDefault(),
            locale: Locale = Locale.getDefault(),
        ): SwipeCard {
            val date = (if (option.isAllDay) PollDates.allDayDate(option.startTime, pollTimeZone)
                else option.startTime.toLocalDateTime(zone).date).toJavaLocalDate()
            val time = TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay, zone, locale)
            return SwipeCard(
                id = option.id,
                weekday = DateTimeFormatter.ofPattern("EEEE", locale).format(date),
                date = DateTimeFormatter.ofPattern("MMM d", locale).format(date),
                time = time,
                length = if (option.isAllDay) null else SwipePoll.durationLabel(option.startTime, option.endTime),
                spokenName = "${DateTimeFormatter.ofPattern("EEEE, MMMM d", locale).format(date)}, $time",
                position = position,
            )
        }
    }
}

/** What a card's calendar section shows for one time option. */
sealed interface CardCalendar {
    /** No calendar is connected, so the section is hidden. */
    data object Hidden : CardCalendar
    data object Loading : CardCalendar
    /** A source failed and could not cover this option. */
    data object Unchecked : CardCalendar
    /** Nothing on any checked calendar overlaps the option. */
    data object Free : CardCalendar
    /** Each overlapping event, as its card row shows it. */
    data class Busy(val rows: List<Row>) : CardCalendar
    data class Row(val title: String, val detail: String)
}

/**
 * What the Group results screen shows a participant: every option ranked, with the group's tally,
 * the viewer's own saved answer and the best day so far.
 */
class GroupResults(detail: PollDetail, viewerParticipantId: String?) {
    data class Row(
        val option: PollTimeOption,
        val available: Int,
        val maybe: Int,
        val unavailable: Int,
        val waiting: Int,
        /** The viewer's saved answer to this option. */
        val mine: AvailabilityStatus?,
        val isBest: Boolean,
        /** Everyone who said yes, in roster order, for the best option's avatars. */
        val yesNames: List<String>,
    )

    val poll: Poll = detail.poll
    val rows: List<Row>
    /** "7 of 9 answered". */
    val answeredLabel: String = PollResultsText.answeredLabel(detail.participants)
    /** "Still waiting on Sam and Priya. Dana picks the final day." */
    val footer: String

    init {
        val roster = detail.participants.map { it.id }.toSet()
        val tallied = detail.timeOptions.map { option ->
            val answers = detail.responses
                .filter { it.timeOptionId == option.id && it.participantId in roster }
                .associate { it.participantId to it.status }
            option to answers
        }.sortedWith(
            compareByDescending<Pair<PollTimeOption, Map<String, AvailabilityStatus>>> { (_, a) -> a.values.count { it == AvailabilityStatus.AVAILABLE } }
                .thenByDescending { (_, a) -> a.values.count { it == AvailabilityStatus.MAYBE } }
                .thenBy { (_, a) -> a.values.count { it == AvailabilityStatus.UNAVAILABLE } }
                .thenBy { it.first.startTime }
        )
        val bestId = tallied.firstOrNull()?.takeIf { (_, a) -> a.values.any { it == AvailabilityStatus.AVAILABLE } }?.first?.id
        rows = tallied.map { (option, answers) ->
            val isBest = option.id == bestId
            Row(
                option = option,
                available = answers.values.count { it == AvailabilityStatus.AVAILABLE },
                maybe = answers.values.count { it == AvailabilityStatus.MAYBE },
                unavailable = answers.values.count { it == AvailabilityStatus.UNAVAILABLE },
                waiting = roster.size - answers.size,
                mine = viewerParticipantId?.let { answers[it] },
                isBest = isBest,
                yesNames = if (isBest) detail.participants.filter { answers[it.id] == AvailabilityStatus.AVAILABLE }.map { it.displayName } else emptyList(),
            )
        }
        val host = detail.participants.firstOrNull { it.userId == detail.poll.creatorId }?.displayName ?: "The host"
        val picks = "$host picks the final day."
        footer = PollResultsText.waitingLine(detail.participants)?.let { "$it. $picks" } ?: picks
    }
}
