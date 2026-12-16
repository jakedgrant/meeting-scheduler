package com.meetingscheduler.android.models

import kotlinx.datetime.Instant
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlin.time.Duration.Companion.minutes

/**
 * How far before and after a timed poll option a calendar event still counts as a conflict.
 *
 * The choices are 15-minute steps up to 3 hours. Stored per account in
 * `profiles.conflict_window_minutes`, whose check constraint holds these same choices, so every
 * device applies the same window. All-day options are calendar dates and are never widened. See
 * docs/calendar-coverage.md.
 */
@Serializable(with = ConflictWindowSerializer::class)
enum class ConflictWindow(val minutes: Int) {
    NONE(0),
    FIFTEEN_MINUTES(15),
    THIRTY_MINUTES(30),
    FORTY_FIVE_MINUTES(45),
    ONE_HOUR(60),
    ONE_HOUR_FIFTEEN_MINUTES(75),
    ONE_HOUR_THIRTY_MINUTES(90),
    ONE_HOUR_FORTY_FIVE_MINUTES(105),
    TWO_HOURS(120),
    TWO_HOURS_FIFTEEN_MINUTES(135),
    TWO_HOURS_THIRTY_MINUTES(150),
    TWO_HOURS_FORTY_FIVE_MINUTES(165),
    THREE_HOURS(180);

    /** "None", or the window as a duration such as "1 hour, 15 minutes", as iOS formats it. */
    val label: String
        get() {
            if (this == NONE) return "None"
            val hours = minutes / 60
            val rest = minutes % 60
            return listOfNotNull(
                if (hours == 0) null else if (hours == 1) "1 hour" else "$hours hours",
                if (rest == 0) null else "$rest minutes"
            ).joinToString(", ")
        }

    /** The instants [option] conflicts across: its interval, widened unless it is all-day. */
    fun widened(option: PollTimeOption): Pair<Instant, Instant> {
        val padding = if (option.isAllDay) 0.minutes else minutes.minutes
        return (option.startTime - padding) to (option.endTime + padding)
    }

    companion object {
        /** A choice this build doesn't offer checks overlaps only. */
        fun of(minutes: Int): ConflictWindow = entries.firstOrNull { it.minutes == minutes } ?: NONE
    }
}

/** Reads and writes the window as its minutes, the `profiles.conflict_window_minutes` value. */
object ConflictWindowSerializer : KSerializer<ConflictWindow> {
    override val descriptor = PrimitiveSerialDescriptor("ConflictWindow", PrimitiveKind.INT)
    override fun serialize(encoder: Encoder, value: ConflictWindow) = encoder.encodeInt(value.minutes)
    override fun deserialize(decoder: Decoder): ConflictWindow = ConflictWindow.of(decoder.decodeInt())
}
