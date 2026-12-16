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
 * Stored per account in `profiles.conflict_window_minutes`, whose check constraint holds these
 * same choices, so every device applies the same window. All-day options are calendar dates and
 * are never widened. See docs/calendar-coverage.md.
 */
@Serializable(with = ConflictWindowSerializer::class)
enum class ConflictWindow(val minutes: Int, val label: String) {
    NONE(0, "None"),
    FIFTEEN_MINUTES(15, "15 minutes"),
    THIRTY_MINUTES(30, "30 minutes"),
    ONE_HOUR(60, "1 hour"),
    TWO_HOURS(120, "2 hours");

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
