package com.meetingscheduler.android.models

/** The lines the poll screen's header and Results tab show about who has answered. */
object PollResultsText {
    /** How many ranked options the Results tab shows before folding the rest behind a disclosure. */
    const val LEADING_OPTION_COUNT = 4

    /** The disclosure under the leading results: "Show 3 more", or "Show fewer" once open. */
    fun moreOptionsLabel(hiddenCount: Int, expanded: Boolean): String =
        if (expanded) "Show fewer" else "Show $hiddenCount more"

    /**
     * "Still waiting on Sam and Priya", for the participants who have not sent answers. Past three
     * names the rest are counted, so the line stays short. Null once everyone has answered.
     */
    fun waitingLine(participants: List<PollParticipant>): String? {
        val names = participants.filter { it.submittedAt == null }.map { it.displayName }
        if (names.isEmpty()) return null
        val shown = if (names.size > 3) names.take(2) + "${names.size - 2} others" else names
        return "Still waiting on ${andList(shown)}"
    }

    /** "7 of 9 answered", counting the participants who have sent answers. */
    fun answeredLabel(participants: List<PollParticipant>): String =
        "${participants.count { it.submittedAt != null }} of ${participants.size} answered"

    /** "A", "A and B", or "A, B, and C". */
    fun andList(items: List<String>): String = when (items.size) {
        0 -> ""
        1 -> items.single()
        2 -> "${items[0]} and ${items[1]}"
        else -> items.dropLast(1).joinToString(", ") + ", and " + items.last()
    }
}
