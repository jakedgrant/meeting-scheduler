package com.meetingscheduler.android.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.PollDates
import com.meetingscheduler.android.models.PollResultsText
import com.meetingscheduler.android.models.PollTimeOption
import com.meetingscheduler.android.models.TimeOptionLabels
import com.meetingscheduler.android.ui.theme.MeetfulRadius
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import kotlinx.datetime.Instant
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toJavaLocalDate
import kotlinx.datetime.toLocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * One option on the Results tab: its date and time, the tally and counts, and a Pick button for
 * the host. The best day has a marigold border and also shows who said yes and a full-width
 * Pick this day.
 */
@Composable
fun PollResultRow(
    option: PollTimeOption,
    pollTimeZone: String,
    now: Instant,
    summary: ResponseSummary,
    isBest: Boolean,
    yesNames: List<String>,
    /** Null when the viewer can't pick the day. */
    onPick: (() -> Unit)?,
    /** False while another command runs or the poll loads. */
    pickEnabled: Boolean,
    onShowResponses: () -> Unit,
) {
    val colors = MeetfulTheme.colors
    val date = TimeOptionLabels.date(option, pollTimeZone, now)
    OutlinedCard(
        shape = RoundedCornerShape(MeetfulRadius.card),
        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLowest),
        border = if (isBest) BorderStroke(2.dp, colors.marigold) else BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Column(
                    Modifier
                        .weight(1f)
                        .clickable(onClickLabel = "Show everyone's responses", onClick = onShowResponses)
                ) {
                    Text(
                        date,
                        style = if (isBest) MaterialTheme.typography.titleLarge else MaterialTheme.typography.bodyLarge,
                        fontWeight = if (isBest) FontWeight.Bold else FontWeight.SemiBold,
                    )
                    Text(
                        TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (isBest) {
                    Text(
                        "Best day",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.Bold,
                        color = colors.ink,
                        modifier = Modifier.background(colors.warnBg, RoundedCornerShape(50)).padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                } else if (onPick != null) {
                    OutlinedButton(
                        onClick = onPick,
                        enabled = pickEnabled,
                        modifier = Modifier.semantics {
                            contentDescription = "Pick $date, ${TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay)}"
                        },
                    ) { Text("Pick") }
                }
            }

            ResponseTallyBar(summary)

            Text(
                summary.countsLabel,
                style = if (isBest) MaterialTheme.typography.bodyMedium else MaterialTheme.typography.bodySmall,
                fontWeight = if (isBest) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isBest) colors.ink else MaterialTheme.colorScheme.onSurfaceVariant,
                // The tally bar already reads these counts aloud.
                modifier = Modifier.clearAndSetSemantics {},
            )

            if (isBest) {
                if (yesNames.isNotEmpty()) YesFaces(yesNames)
                if (onPick != null) {
                    Button(
                        onClick = onPick,
                        enabled = pickEnabled,
                        modifier = Modifier.fillMaxWidth().semantics {
                            contentDescription = "Pick this day, $date, ${TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay)}"
                        },
                    ) {
                        Text("Pick this day")
                    }
                }
            }
        }
    }
}

/** The first letters of up to four people who said yes, then how many more. */
@Composable
private fun YesFaces(names: List<String>) {
    val colors = MeetfulTheme.colors
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.clearAndSetSemantics { contentDescription = "Yes: ${PollResultsText.andList(names)}" },
    ) {
        names.take(4).forEach { name ->
            Box(Modifier.size(28.dp).background(colors.yes, CircleShape), contentAlignment = Alignment.Center) {
                Text(
                    name.take(1).uppercase(),
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.Bold,
                    color = colors.onYes,
                )
            }
        }
        if (names.size > 4) {
            Text(
                "+${names.size - 4} more",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 4.dp),
            )
        }
    }
}

/** Shows or hides the Results tab's options past the leading few, with a chevron that turns down when open. */
@Composable
fun MoreResultsToggle(hiddenCount: Int, expanded: Boolean, onToggle: () -> Unit) {
    val rotation by animateFloatAsState(if (expanded) 90f else 0f, label = "chevron")
    TextButton(
        onClick = onToggle,
        modifier = Modifier
            .fillMaxWidth()
            .semantics { stateDescription = if (expanded) "Expanded" else "Collapsed" },
        colors = ButtonDefaults.textButtonColors(contentColor = MeetfulTheme.colors.pine),
    ) {
        Text(
            PollResultsText.moreOptionsLabel(hiddenCount, expanded),
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f),
        )
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, modifier = Modifier.rotate(rotation))
    }
}

/** "It's set": the day picked on pine, with a date tile, the time and place, and who can come. */
@Composable
fun FinalDayCard(
    event: FinalCalendarEvent,
    /** Null when the picked day is no longer one of the options. */
    summary: ResponseSummary?,
    /** For the year, shown only when the day is not in the current year. */
    now: Instant,
) {
    val colors = MeetfulTheme.colors
    val locale = Locale.getDefault()
    val day = (if (event.isAllDay) PollDates.allDayDate(event.start, event.pollTimeZone)
        else event.start.toLocalDateTime(TimeZone.currentSystemDefault()).date).toJavaLocalDate()
    val time = TimeOptionLabels.time(event.start, event.end, event.isAllDay)
    val thisYear = now.toLocalDateTime(TimeZone.currentSystemDefault()).year
    Column(
        Modifier
            .fillMaxWidth()
            .background(colors.pine, RoundedCornerShape(MeetfulRadius.card))
            .padding(20.dp)
            .semantics(mergeDescendants = true) {},
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(10.dp).background(colors.marigold, CircleShape))
            Spacer(Modifier.width(8.dp))
            Text("It's set", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold, color = colors.onPine)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Column(
                Modifier
                    .defaultMinSize(minWidth = 64.dp, minHeight = 64.dp)
                    .background(colors.card, RoundedCornerShape(MeetfulRadius.button))
                    .clearAndSetSemantics {},
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Text(
                    DateTimeFormatter.ofPattern("MMM", locale).format(day).uppercase(locale),
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.Bold,
                    color = colors.pine,
                )
                Text(
                    DateTimeFormatter.ofPattern("d", locale).format(day),
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.ExtraBold,
                    color = colors.ink,
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    DateTimeFormatter.ofPattern(if (day.year == thisYear) "EEEE, MMMM d" else "EEEE, MMMM d, yyyy", locale).format(day),
                    style = MaterialTheme.typography.titleLarge,
                    color = colors.onPine,
                )
                Text(
                    listOfNotNull(time, event.location?.takeIf { it.isNotBlank() }).joinToString(" · "),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.onPine,
                )
            }
        }
        summary?.let {
            Text(
                if (it.maybe > 0) "${it.available} can come, ${it.maybe} maybe." else "${it.available} can come.",
                style = MaterialTheme.typography.bodyMedium,
                color = colors.onPine,
            )
        }
    }
}
