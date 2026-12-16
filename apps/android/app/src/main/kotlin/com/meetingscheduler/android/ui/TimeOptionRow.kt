package com.meetingscheduler.android.ui

import android.view.HapticFeedbackConstants
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.EventBusy
import androidx.compose.material.icons.automirrored.filled.HelpOutline
import androidx.compose.material.icons.filled.QuestionMark
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.AvailabilityStatus
import com.meetingscheduler.android.models.CalendarConflict
import com.meetingscheduler.android.models.ConflictWindow
import com.meetingscheduler.android.models.PollTimeOption
import com.meetingscheduler.android.models.TimeOptionLabels
import com.meetingscheduler.android.ui.theme.MeetfulRadius
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import kotlinx.datetime.Instant

/** What the viewer's calendars say about one time option. */
sealed interface OptionCalendarStatus {
    data object Free : OptionCalendarStatus
    /** Busy, with the device events behind it; empty when a source doesn't name its events. */
    data class Busy(val events: List<CalendarConflict>) : OptionCalendarStatus
    /** A failed source couldn't cover this option. */
    data object Unchecked : OptionCalendarStatus
}

/** The "Time options" header and the card holding one row per option, divided by hairlines. */
@Composable
fun TimeOptionsCard(options: List<PollTimeOption>, row: @Composable (PollTimeOption) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            "Time options",
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 4.dp)
        )
        Card(
            shape = RoundedCornerShape(MeetfulRadius.card),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLowest)
        ) {
            Column(Modifier.padding(horizontal = 14.dp)) {
                options.forEachIndexed { index, option ->
                    row(option)
                    if (index < options.lastIndex) {
                        HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
            }
        }
    }
}

/**
 * One time option: its date and time, the viewer's Yes/Maybe/No answer, any calendar conflict,
 * and optionally a tally of everyone's responses.
 */
@Composable
fun TimeOptionRow(
    option: PollTimeOption,
    pollTimeZone: String,
    now: Instant,
    calendarStatus: OptionCalendarStatus,
    responses: ResponseSummary,
    showsResponseTallies: Boolean,
    canRespond: Boolean,
    response: AvailabilityStatus?,
    onResponseChange: (AvailabilityStatus) -> Unit,
    onShowResponses: () -> Unit,
    onShowConflicts: () -> Unit,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        val dateAndTime = @Composable { modifier: Modifier ->
            Column(
                modifier
                    .clickable(onClickLabel = "Show everyone's responses", onClick = onShowResponses)
                    .semantics(mergeDescendants = true) {}
            ) {
                Text(
                    TimeOptionLabels.date(option, pollTimeZone, now),
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        // At the largest font scales the answer buttons move under the date and grow with the text.
        val fontScale = LocalDensity.current.fontScale
        if (fontScale >= 1.5f) {
            dateAndTime(Modifier.fillMaxWidth())
            if (canRespond) ResponseControl(response, onResponseChange, textScale = fontScale)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                dateAndTime(Modifier.weight(1f))
                if (canRespond) ResponseControl(response, onResponseChange)
            }
        }
        when (calendarStatus) {
            OptionCalendarStatus.Free -> Unit
            is OptionCalendarStatus.Busy -> ConflictRow(calendarStatus.events, onShowConflicts)
            OptionCalendarStatus.Unchecked -> Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Filled.HelpOutline, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.width(6.dp))
                Text("Couldn't check", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (showsResponseTallies) ResponseTallyBar(responses)
    }
}

/**
 * Yes, Maybe and No as one single-selection control. Once answered, an option stays answered.
 * A [textScale] above 1 grows the buttons with the text and has them share the row's width.
 */
@Composable
fun ResponseControl(selection: AvailabilityStatus?, onChange: (AvailabilityStatus) -> Unit, textScale: Float = 1f) {
    val view = LocalView.current
    val scaled = textScale > 1f
    Row(
        modifier = Modifier
            .then(if (scaled) Modifier.fillMaxWidth() else Modifier)
            .selectableGroup()
            .semantics { stateDescription = selection?.answerLabel ?: "No response" },
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        AvailabilityStatus.entries.forEach { status ->
            val selected = selection == status
            val shape = RoundedCornerShape(MeetfulRadius.button)
            Box(
                modifier = Modifier
                    .then(if (scaled) Modifier.weight(1f) else Modifier)
                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp * textScale)
                    .clip(shape)
                    .background(if (selected) status.tint() else MeetfulTheme.colors.card)
                    .then(if (selected) Modifier else Modifier.border(BorderStroke(1.5.dp, MeetfulTheme.colors.field), shape))
                    .selectable(selected = selected, role = Role.RadioButton) {
                        if (!selected) {
                            view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                            onChange(status)
                        }
                    }
                    .semantics { contentDescription = status.answerLabel },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    status.icon,
                    contentDescription = null,
                    tint = if (selected) status.onTint() else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp * textScale)
                )
            }
        }
    }
}

/** The calendar event that overlaps an option. Tapping it shows the conflict details. */
@Composable
private fun ConflictRow(events: List<CalendarConflict>, onShowDetails: () -> Unit) {
    val tint = MeetfulTheme.colors.ink
    val description = TimeOptionLabels.conflictDescription(events)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(MeetfulRadius.field))
            .background(MeetfulTheme.colors.warnBg)
            .clickable(onClick = onShowDetails)
            .clearAndSetSemantics {
                contentDescription = description
                role = Role.Button
                onClick(label = "Show conflict details") { onShowDetails(); true }
            }
            .padding(vertical = 8.dp, horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(Icons.Default.EventBusy, null, Modifier.size(16.dp), tint = tint)
        Text(
            TimeOptionLabels.conflict(events),
            style = MaterialTheme.typography.labelMedium,
            color = tint,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(14.dp), tint = tint)
    }
}

/**
 * Everyone's answers as yes, maybe and no segments, each its share of the participants.
 * No response is a dashed outline.
 */
@Composable
fun ResponseTallyBar(summary: ResponseSummary) {
    val segments = summary.tallySegments()
    val shape = RoundedCornerShape(50)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(8.dp)
            .clearAndSetSemantics {
                contentDescription = summary.tallyLabel
            },
        horizontalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        if (segments.isEmpty()) {
            Box(Modifier.weight(1f).height(8.dp).background(MeetfulTheme.colors.line, shape))
        } else {
            segments.forEach { (outcome, count) ->
                val segment = Modifier.weight(count.toFloat()).height(8.dp)
                when (outcome) {
                    is ResponseOutcome.Answered -> Box(segment.background(outcome.status.tint(), shape))
                    ResponseOutcome.NoResponse -> Box(segment.dashedOutline(MeetfulTheme.colors.no))
                }
            }
        }
    }
}

/** A dashed pill outline, for a share with no answer yet. */
fun Modifier.dashedOutline(color: Color): Modifier = drawBehind {
    val width = 1.5.dp.toPx()
    val inset = width / 2
    drawRoundRect(
        color = color,
        topLeft = Offset(inset, inset),
        size = Size(size.width - width, size.height - width),
        cornerRadius = CornerRadius(size.height / 2),
        style = Stroke(width = width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx())))
    )
}

/** The events behind a busy option: title, time and calendar. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CalendarConflictsSheet(
    option: PollTimeOption,
    events: List<CalendarConflict>,
    window: ConflictWindow,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth().padding(start = 24.dp, end = 24.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Text("Calendar conflict", style = MaterialTheme.typography.titleLarge)
            Text(
                if (option.isAllDay) "Proposed time: all day"
                else "Proposed time: ${TimeOptionLabels.timeRange(option.startTime, option.endTime)}",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            if (events.isEmpty()) {
                Text(
                    // The window never widens an all-day option.
                    if (window == ConflictWindow.NONE || option.isAllDay) "Google Calendar says you're busy during this time. It doesn't share which event."
                    else "Google Calendar says you're busy during this time or within ${window.label} of it. It doesn't share which event.",
                    style = MaterialTheme.typography.bodyMedium
                )
            }
            events.forEach { event ->
                Column(Modifier.semantics(mergeDescendants = true) {}) {
                    Text(TimeOptionLabels.eventTitle(event), style = MaterialTheme.typography.titleSmall)
                    Text(TimeOptionLabels.eventTime(event), style = MaterialTheme.typography.bodyMedium)
                    if (event.calendarName.isNotEmpty()) {
                        Text(event.calendarName, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

/** The counts as tally segments: yes, maybe, no, then no response, without empty ones. */
fun ResponseSummary.tallySegments(): List<Pair<ResponseOutcome, Int>> =
    listOf(
        ResponseOutcome.Answered(AvailabilityStatus.AVAILABLE) to available,
        ResponseOutcome.Answered(AvailabilityStatus.MAYBE) to maybe,
        ResponseOutcome.Answered(AvailabilityStatus.UNAVAILABLE) to unavailable,
        ResponseOutcome.NoResponse to noResponse
    ).filter { it.second > 0 }

/** "6 yes · 1 maybe · 0 no". */
val ResponseSummary.countsLabel: String
    get() = "$available yes · $maybe maybe · $unavailable no"

/** "2 yes, 1 maybe, 0 no, 2 no response". */
val ResponseSummary.tallyLabel: String
    get() = "$available yes, $maybe maybe, $unavailable no, $noResponse no response"

/** "Yes", "Maybe" or "No". */
val AvailabilityStatus.answerLabel: String
    get() = when (this) {
        AvailabilityStatus.AVAILABLE -> "Yes"
        AvailabilityStatus.MAYBE -> "Maybe"
        AvailabilityStatus.UNAVAILABLE -> "No"
    }

val AvailabilityStatus.icon: ImageVector
    get() = when (this) {
        AvailabilityStatus.AVAILABLE -> Icons.Default.Check
        AvailabilityStatus.MAYBE -> Icons.Default.QuestionMark
        AvailabilityStatus.UNAVAILABLE -> Icons.Default.Close
    }

/** The answer's fill: blue for yes, amber for maybe, grey for no. */
@Composable
@ReadOnlyComposable
fun AvailabilityStatus.tint(): Color = when (this) {
    AvailabilityStatus.AVAILABLE -> MeetfulTheme.colors.yes
    AvailabilityStatus.MAYBE -> MeetfulTheme.colors.maybe
    AvailabilityStatus.UNAVAILABLE -> MeetfulTheme.colors.no
}

/** Text and icons drawn on [tint]. */
@Composable
@ReadOnlyComposable
fun AvailabilityStatus.onTint(): Color = when (this) {
    AvailabilityStatus.AVAILABLE -> MeetfulTheme.colors.onYes
    AvailabilityStatus.MAYBE -> MeetfulTheme.colors.onMaybe
    AvailabilityStatus.UNAVAILABLE -> MeetfulTheme.colors.onNo
}
