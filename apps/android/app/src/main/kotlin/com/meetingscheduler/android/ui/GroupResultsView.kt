package com.meetingscheduler.android.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.AvailabilityStatus
import com.meetingscheduler.android.models.GroupResults
import com.meetingscheduler.android.models.PollDates
import com.meetingscheduler.android.models.PollResultsText
import com.meetingscheduler.android.models.PollStatus
import com.meetingscheduler.android.models.SwipePoll
import com.meetingscheduler.android.models.TimeOptionLabels
import com.meetingscheduler.android.services.LeaveSaveCenter
import com.meetingscheduler.android.services.PollResponsesPolls
import com.meetingscheduler.android.ui.theme.LightMeetfulColors
import com.meetingscheduler.android.ui.theme.MeetfulRadius
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlin.time.Clock

/**
 * The group's answers for a participant who isn't the host: every option ranked, the best day so
 * far and the participant's own saved answer. It reads the poll fresh each time it opens.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupResultsView(
    pollId: String,
    polls: PollResponsesPolls,
    leaveSaves: LeaveSaveCenter,
    clock: Clock,
    onNavigateBack: () -> Unit,
) {
    var results by remember { mutableStateOf<GroupResults?>(null) }
    var failed by remember { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    // A leave save landing after this opened, or its Undo, changes the viewer's answers.
    LaunchedEffect(attempt, leaveSaves.savedCount) {
        try {
            val detail = polls.refreshPollDetail(pollId)
            val viewer = detail.participants.firstOrNull { it.userId == polls.creationAccountId }?.id
            results = GroupResults(detail, viewer)
            failed = false
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (results == null) failed = true
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Group results") },
                navigationIcon = {
                    IconButton(onClick = onNavigateBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Your answers") }
                },
            )
        },
        snackbarHost = { LeaveToastHost(leaveSaves) },
    ) { padding ->
        val current = results
        when {
            current != null -> LazyColumn(
                Modifier.fillMaxSize().padding(padding),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(metaLine(current), style = MaterialTheme.typography.bodyMedium, color = MeetfulTheme.colors.muted)
                        Legend()
                    }
                }
                items(current.rows, key = { it.option.id }) { row -> ResultCard(row, current.poll.timezone, clock) }
                item {
                    Text(current.footer, style = MaterialTheme.typography.bodyMedium, color = MeetfulTheme.colors.muted)
                }
            }
            failed -> Column(
                Modifier.fillMaxSize().padding(padding),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Text("Results unavailable")
                TextButton(onClick = { failed = false; attempt += 1 }) { Text("Retry") }
            }
            else -> Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        }
    }
}

/** "Book club · 7 of 9 answered · closes Fri, Jan 9". */
private fun metaLine(results: GroupResults): String {
    val poll = results.poll
    val closes = poll.closesAt?.takeIf { poll.status == PollStatus.ACTIVE }?.let { "closes ${PollDates.dueDateLabel(it, poll.timezone)}" }
    return listOfNotNull(poll.title, results.answeredLabel, closes).joinToString(" · ")
}

@Composable
private fun Legend() {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.clearAndSetSemantics {}) {
        listOf(AvailabilityStatus.AVAILABLE to "Yes", AvailabilityStatus.MAYBE to "Maybe", AvailabilityStatus.UNAVAILABLE to "No")
            .forEach { (status, label) ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Box(Modifier.size(8.dp).background(status.tint(), CircleShape))
                    Text(label, style = MaterialTheme.typography.labelSmall, color = MeetfulTheme.colors.muted)
                }
            }
    }
}

@Composable
private fun ResultCard(row: GroupResults.Row, pollTimeZone: String, clock: Clock) {
    val colors = MeetfulTheme.colors
    val date = TimeOptionLabels.date(row.option, pollTimeZone, clock.now())
    val time = TimeOptionLabels.time(row.option.startTime, row.option.endTime, row.option.isAllDay)
    val summary = ResponseSummary(row.available, row.maybe, row.unavailable, row.waiting)
    val description = buildList {
        add("$date, $time")
        if (row.isBest) add("Best so far")
        add(summary.countsLabel)
        row.mine?.let { add("You: ${SwipePoll.label(it)}") }
        if (row.isBest && row.yesNames.isNotEmpty()) add("Said yes: ${PollResultsText.andList(row.yesNames)}")
    }.joinToString(". ")
    Card(
        shape = RoundedCornerShape(MeetfulRadius.card),
        colors = CardDefaults.cardColors(containerColor = colors.card),
        border = if (row.isBest) BorderStroke(2.dp, colors.marigold) else null,
        modifier = Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = description },
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f)) {
                    Text(date, style = if (row.isBest) MaterialTheme.typography.titleMedium else MaterialTheme.typography.bodyLarge,
                        fontWeight = if (row.isBest) FontWeight.Bold else FontWeight.SemiBold, color = colors.ink)
                    Text(time, style = MaterialTheme.typography.bodyMedium, color = colors.muted)
                }
                if (row.isBest) {
                    Text("Best so far", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold, color = colors.ink,
                        modifier = Modifier.background(colors.warnBg, CircleShape).padding(horizontal = 10.dp, vertical = 4.dp))
                }
            }
            ResponseTallyBar(summary)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(summary.countsLabel, style = MaterialTheme.typography.bodySmall, color = colors.muted, modifier = Modifier.weight(1f))
                row.mine?.let { mine ->
                    Text("You: ${SwipePoll.label(mine)}", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold,
                        color = mine.stampColor(),
                        modifier = Modifier.background(mine.pillBackground(), CircleShape).padding(horizontal = 10.dp, vertical = 4.dp))
                }
            }
            if (row.isBest && row.yesNames.isNotEmpty()) YesFaces(row.yesNames)
        }
    }
}

/** The dark toast that confirms a save made on leaving the poll, with Undo for 8 seconds. */
@Composable
/**
 * The leave save's toast. Each screen puts it in its Scaffold's `snackbarHost` slot, which Material
 * keeps above that screen's bottom bar, so it never covers the bar's buttons or the tab bar.
 */
fun LeaveToastHost(center: LeaveSaveCenter, modifier: Modifier = Modifier) {
    val toast = center.toast ?: return
    val id = center.toastId
    LaunchedEffect(id) {
        delay(if (toast == LeaveSaveCenter.Toast.Undone) LeaveSaveCenter.UNDONE_MILLIS else LeaveSaveCenter.UPDATED_MILLIS)
        center.dismiss(id)
    }
    val message = when (toast) {
        LeaveSaveCenter.Toast.Updated -> "✓ Response updated"
        LeaveSaveCenter.Toast.Undone -> "Changes undone"
        LeaveSaveCenter.Toast.Failed -> "Couldn't save your changes"
        LeaveSaveCenter.Toast.UndoFailed -> "Couldn't undo. Try again"
    }
    // Dark in both themes, so the marigold Undo keeps its contrast.
    val background = LightMeetfulColors.ink
    Row(
        modifier
            .padding(horizontal = 16.dp, vertical = 8.dp)
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .background(background, RoundedCornerShape(50))
            .padding(horizontal = 16.dp, vertical = 4.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(message, color = LightMeetfulColors.paper, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        if (toast == LeaveSaveCenter.Toast.Updated || toast == LeaveSaveCenter.Toast.UndoFailed) {
            TextButton(onClick = { center.undo() }, enabled = !center.isUndoing, modifier = Modifier.heightIn(min = 48.dp)) {
                Text("Undo", color = MeetfulTheme.colors.marigold, fontWeight = FontWeight.Bold)
            }
        }
    }
}
