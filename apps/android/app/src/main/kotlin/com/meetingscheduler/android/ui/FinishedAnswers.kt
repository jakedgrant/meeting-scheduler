package com.meetingscheduler.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.AvailabilityStatus
import com.meetingscheduler.android.models.SwipePoll
import com.meetingscheduler.android.models.TimeOptionLabels
import com.meetingscheduler.android.ui.theme.MeetfulRadius
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toJavaLocalDate
import kotlinx.datetime.toLocalDateTime
import java.time.format.DateTimeFormatter

/**
 * What a participant sees once every option is answered: that it's saved, their counts, their
 * answers to change one by one, a comment for the host and the way to the group's results.
 */
@Composable
fun FinishedAnswers(
    model: PollDetailModel,
    /** Bumped by Update and Discard, which close the open answer row and comment field. */
    closedEdits: Int,
    onRetry: () -> Unit,
    onShowResults: () -> Unit,
    onAnnounce: (String) -> Unit,
    /** A change to an answer or the comment, which ends an earlier leave save's Undo. */
    onEdit: () -> Unit,
) {
    val colors = MeetfulTheme.colors
    val poll = model.poll ?: return
    // The viewer opened or closed Your answers; until then it follows how they arrived.
    var answersChoice by rememberSaveable(model) { mutableStateOf<Boolean?>(null) }
    var openRow by rememberSaveable(model) { mutableStateOf<String?>(null) }
    var commentChoice by rememberSaveable(model) { mutableStateOf<Boolean?>(null) }
    LaunchedEffect(closedEdits) { openRow = null; commentChoice = null }
    val answersOpen = answersChoice ?: model.isReturning
    val commentOpen = commentChoice ?: SwipePoll.commentChanged(model.localComment, model.savedComment)
    val finishFailed = !model.hasSavedResponse && model.saveError != null && !model.isSaving
    val heading = remember { FocusRequester() }
    LaunchedEffect(model.finishedThisVisit) { if (model.finishedThisVisit) runCatching { heading.requestFocus() } }

    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        // Hero
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(52.dp).background(colors.pine, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.Default.Check, null, tint = colors.onPine)
            }
            Text(
                if (model.isReturning) "Your answers are in" else "You filled out every time",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = colors.ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.focusRequester(heading).semantics { heading() },
            )
            when {
                finishFailed -> {
                    Text("Couldn't save. Try again", color = colors.danger)
                    OutlinedButton(onClick = onRetry) { Text("Try again") }
                }
                model.isSaving && !model.hasSavedResponse -> CircularProgressIndicator()
                else -> {
                    Text(subtitle(model), style = MaterialTheme.typography.bodyMedium, color = colors.muted, textAlign = TextAlign.Center)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SwipePoll.counts(model.localResponses).forEach { (status, count) ->
                            Pill(chipLabel(status, count), status)
                        }
                    }
                }
            }
        }
        if (finishFailed) return@Column

        // Your answers
        Card(
            shape = RoundedCornerShape(MeetfulRadius.card),
            colors = CardDefaults.cardColors(containerColor = colors.card),
        ) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = 48.dp)
                        .clickable(role = Role.Button) {
                            answersChoice = !answersOpen
                            if (answersOpen) openRow = null
                        }
                        .semantics { stateDescription = if (answersOpen) "Expanded" else "Collapsed" },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Your answers", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
                        color = colors.ink, modifier = Modifier.weight(1f))
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = colors.muted,
                        modifier = Modifier.rotate(if (answersOpen) 90f else 0f))
                }
                if (answersOpen) {
                    model.timeOptions.filter { model.localResponses.containsKey(it.id) }.forEach { option ->
                        val status = model.localResponses.getValue(option.id)
                        val was = model.savedResponses[option.id]?.takeIf { it != status }
                        val date = TimeOptionLabels.date(option, poll.timezone, model.now())
                        val time = TimeOptionLabels.time(option.startTime, option.endTime, option.isAllDay)
                        HorizontalDivider(color = colors.line)
                        Column(Modifier.padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 48.dp)
                                    .clickable(role = Role.Button) { openRow = if (openRow == option.id) null else option.id }
                                    .clearAndSetSemantics {
                                        contentDescription = if (was != null) "$date, $time: ${SwipePoll.label(status)}. Edited, was ${SwipePoll.label(was)}."
                                            else "$date, $time: ${SwipePoll.label(status)}"
                                        stateDescription = if (openRow == option.id) "Expanded" else "Collapsed"
                                    },
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(date, fontWeight = FontWeight.SemiBold, color = colors.ink)
                                    Text(time, style = MaterialTheme.typography.bodySmall, color = colors.muted)
                                    if (was != null) {
                                        Text("Edited · was ${SwipePoll.label(was)}", style = MaterialTheme.typography.labelSmall, color = colors.warnInk)
                                    }
                                }
                                Pill(SwipePoll.label(status), status)
                            }
                            if (openRow == option.id) {
                                Row(Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    AvailabilityStatus.entries.forEach { choice ->
                                        val selected = choice == status
                                        Box(
                                            Modifier
                                                .weight(1f)
                                                .heightIn(min = 48.dp)
                                                .background(if (selected) choice.pillBackground() else colors.sunken, RoundedCornerShape(10.dp))
                                                .border(2.dp, if (selected) choice.stampColor() else colors.sunken, RoundedCornerShape(10.dp))
                                                .selectable(selected = selected, enabled = model.canChangeAnswers, role = Role.RadioButton) {
                                                    onEdit()
                                                    model.pick(choice, option.id)
                                                    onAnnounce("${SwipePoll.label(choice)}. ${SwipePoll.unsavedLabel(model.unsavedChangeCount)}.")
                                                },
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Text(SwipePoll.label(choice), fontWeight = FontWeight.SemiBold,
                                                color = if (selected) choice.stampColor() else colors.ink)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Comment
        val savedComment = model.savedComment
        when {
            commentOpen -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                OutlinedTextField(
                    value = model.localComment,
                    onValueChange = { onEdit(); model.updateComment(it) },
                    label = { Text("Comment for ${model.hostName}") },
                    minLines = 3,
                    maxLines = 3,
                    enabled = model.canChangeAnswers,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (model.localComment.length >= 450) {
                    Text(
                        "${model.localComment.length}/${PollDetailModel.MAX_COMMENT_LENGTH}",
                        style = MaterialTheme.typography.labelSmall,
                        color = if (model.localComment.length >= PollDetailModel.MAX_COMMENT_LENGTH) colors.danger else colors.muted,
                        modifier = Modifier.align(Alignment.End),
                    )
                }
            }
            !savedComment.isNullOrEmpty() -> Card(
                shape = RoundedCornerShape(MeetfulRadius.card),
                colors = CardDefaults.cardColors(containerColor = colors.card),
            ) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text("Your comment", style = MaterialTheme.typography.labelMedium, color = colors.muted)
                        Text(savedComment, color = colors.ink)
                    }
                    TextButton(
                        onClick = { commentChoice = true },
                        enabled = model.canChangeAnswers,
                        modifier = Modifier.semantics { contentDescription = "Edit your comment" },
                    ) { Text("Edit") }
                }
            }
            else -> TextButton(onClick = { commentChoice = true }, enabled = model.canChangeAnswers) {
                Icon(Icons.Default.Add, null, Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("Add a comment")
            }
        }

        Button(onClick = onShowResults, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
            Text("See group results")
        }
    }
}

@Composable
private fun Pill(text: String, status: AvailabilityStatus) {
    Text(
        text,
        style = MaterialTheme.typography.labelMedium,
        fontWeight = FontWeight.SemiBold,
        color = status.stampColor(),
        modifier = Modifier.background(status.pillBackground(), CircleShape).padding(horizontal = 10.dp, vertical = 4.dp),
    )
}

private fun chipLabel(status: AvailabilityStatus, count: Int) = when (status) {
    AvailabilityStatus.AVAILABLE -> "$count available"
    AvailabilityStatus.MAYBE -> "$count maybe"
    AvailabilityStatus.UNAVAILABLE -> "$count unavailable"
}

private fun subtitle(model: PollDetailModel): String {
    if (!model.isReturning) return "Your availability is saved."
    val latest = model.responses.filter { it.participantId == model.myParticipant?.id }.maxOfOrNull { it.updatedAt }
        ?: return "Change any time below."
    val date = latest.toLocalDateTime(TimeZone.currentSystemDefault()).date.toJavaLocalDate()
    return "Saved ${DateTimeFormatter.ofPattern("MMM d").format(date)}. Change any time below."
}
