package com.meetingscheduler.android.ui

import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.fadeOut
import androidx.compose.animation.fadeIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.automirrored.filled.Undo
import android.content.Context
import android.content.Intent
import android.provider.CalendarContract
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.*
import com.meetingscheduler.android.services.CalendarService
import com.meetingscheduler.android.services.CalendarSource
import com.meetingscheduler.android.services.PollService
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.meetingscheduler.android.services.LeaveSaveCenter
import kotlin.time.Clock

/** The poll screen's two views: the viewer's own answers, and everyone's results. */
private enum class PollTab(val label: String) { ANSWERS("Your answers"), RESULTS("Results") }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PollDetailView(
    pollId: String,
    pollService: PollService,
    calendarService: CalendarService,
    clock: Clock,
    leaveSaves: LeaveSaveCenter,
    onNavigateToResponses: (String) -> Unit,
    onNavigateToGroupResults: () -> Unit,
    onNavigateBack: () -> Unit
) {
    // The holder is kept by the navigation entry's store, so the model and its work outlast the Activity.
    val holder = pollDetailHolder(pollId, pollService, calendarService, clock)
    val model = holder.opened.getOrElse {
        Column(Modifier.padding(24.dp)) {
            Text("Your saved response retry could not be read. Check your saved responses before editing.")
            TextButton(onClick = onNavigateBack) { Text("Back") }
        }
        return
    }
    // Popping back from a child screen refreshes the poll; the first resume and a rotation do not.
    RefreshOnReturn(holder)
    var showClosePollDialog by remember(model) { mutableStateOf(false) }
    var showLeavePollDialog by remember(model) { mutableStateOf(false) }
    // A poll the account left and does not own is no longer in its list, so close the screen.
    LaunchedEffect(model, model.hasLeftPoll) { if (model.hasLeftPoll) onNavigateBack() }
    // A window saved in Settings, or loaded from another device's change, asks a new question. A tab
    // switch disposes this screen, so the check is compared with the window rather than watched for changes.
    LaunchedEffect(model) {
        snapshotFlow { model.conflictWindow }.collect { holder.launch { checkCalendarIfWindowChanged() } }
    }
    var pickOption by remember(model) { mutableStateOf<PollTimeOption?>(null) }
    var conflictOption by remember(model) { mutableStateOf<PollTimeOption?>(null) }
    // Null until the viewer picks a tab; until then it follows whether they can still answer.
    // Saveable, so the tab and a day change survive a visit to an option's responses and rotation.
    var chosenTab by rememberSaveable(model) { mutableStateOf<PollTab?>(null) }
    // The host reopened the ranked days to pick another.
    var isChangingDay by rememberSaveable(model) { mutableStateOf(false) }
    // Whether the Results tab shows the options past the leading few.
    var showsMoreResults by rememberSaveable(model) { mutableStateOf(false) }

    val context = LocalContext.current
    val view = LocalView.current
    val clipboardManager = LocalClipboardManager.current
    val poll = model.poll
    // Only the host switches tabs; anyone else answering gets the stack, then their answers.
    val tab = if (!model.showsTabs) PollTab.ANSWERS else chosenTab ?: if (model.isAnswering) PollTab.ANSWERS else PollTab.RESULTS
    val answering = tab == PollTab.ANSWERS && model.isAnswering
    val finalEvent = model.finalEvent
    // "Response updated" shows for a moment after Update saves.
    var showsUpdated by remember(model) { mutableStateOf(false) }
    // Bumped by Update and Discard, which close the open answer row and comment field.
    var closedEdits by remember(model) { mutableIntStateOf(0) }
    val announce: (String) -> Unit = { view.announceForAccessibility(it) }

    // Leaving with unsaved changes saves them, with an Undo on the next screen; nothing asks.
    fun saveOnLeave() { model.leaveSave()?.let { leaveSaves.finish(it) } }
    val leave = { saveOnLeave(); onNavigateBack() }
    BackHandler { leave() }
    // Closing or backgrounding the app saves too, without a toast.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        // Rotating recreates the activity and stops it too, but the participant hasn't left.
        if (context.findActivity()?.isChangingConfigurations == true) return@LifecycleEventEffect
        model.leaveSave()?.let { leaveSaves.finish(it, announces = false) }
    }
    val seeResults = {
        saveOnLeave()
        holder.coverWithChild()
        onNavigateToGroupResults()
    }
    fun answerTop(status: AvailabilityStatus) {
        leaveSaves.dismissAll()
        val total = model.timeOptions.size
        if (model.answerTop(status)) {
            holder.launch {
                save()
                announce(if (hasSavedResponse) "All $total answered. Your availability is saved." else "Couldn't save. Try again.")
            }
        } else {
            val next = model.stack.firstOrNull()?.let { id -> model.timeOptions.indexOfFirst { it.id == id } }
                ?.let { index -> SwipeCard.of(model.timeOptions[index], index + 1, poll?.timezone ?: "UTC").spokenName }
            announce("${SwipePoll.label(status)}. Next: ${next.orEmpty()}. ${model.answeredCount} of $total answered.")
        }
    }
    fun spokenName(id: String?): String {
        val index = model.timeOptions.indexOfFirst { it.id == id }
        return if (index < 0) "" else SwipeCard.of(model.timeOptions[index], index + 1, poll?.timezone ?: "UTC").spokenName
    }
    fun updateResponse() {
        if (!model.canUpdateResponse) return
        holder.launch {
            save()
            if (saveError == null) {
                closedEdits += 1
                showsUpdated = true
                announce("Response updated.")
                kotlinx.coroutines.delay(2_500)
                showsUpdated = false
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {},
                navigationIcon = {
                    IconButton(onClick = leave) {
                        Icon(Icons.Default.ArrowBack, "Your polls")
                    }
                },
                actions = {
                    // Grows in beside the other actions while answering cards, and shrinks away after the last.
                    AnimatedVisibility(
                        visible = answering && model.isInStack,
                        enter = fadeIn() + expandHorizontally(),
                        exit = fadeOut() + shrinkHorizontally(),
                    ) {
                        TextButton(
                            onClick = { model.undoLastAnswer()?.let { announce("Undid ${spokenName(it)}. Answer it again.") } },
                            enabled = model.canUndoAnswer,
                            modifier = Modifier.semantics { contentDescription = "Undo last answer" },
                        ) { Text("Undo") }
                    }
                    IconButton(enabled = !model.isLoading && !model.isMutatingPoll, onClick = {
                        holder.launch { load(forceRefresh = true) }
                    }) { Icon(Icons.Default.Refresh, "Refresh poll") }
                    // A picked day closes the poll, and a closed poll's link opens only for people already in it.
                    if (poll?.status == PollStatus.ACTIVE) {
                        IconButton(onClick = { sharePoll(context, poll) }) {
                            Icon(Icons.Default.Share, "Share")
                        }
                    }
                    if (poll != null && model.isCreator) {
                        IconButton(onClick = model::beginEditing, enabled = model.canMutatePoll) {
                            Icon(Icons.Default.Edit, "Edit poll")
                        }
                    }
                }
            )
        },
        bottomBar = {
            // Slides in and out rather than popping. While it leaves after Discard, it keeps the
            // last count instead of reading "0 changes".
            // A plain holder, not state: writing state during composition would recompose again.
            val lastCount = remember(model) { IntArray(1) }
            if (model.unsavedChangeCount > 0) lastCount[0] = model.unsavedChangeCount
            AnimatedVisibility(
                visible = answering && !model.isInStack && (model.unsavedChangeCount > 0 || showsUpdated),
                enter = slideInVertically { it } + fadeIn(),
                exit = slideOutVertically { it } + fadeOut(),
            ) {
                UnsavedChangesBar(
                    count = lastCount[0],
                    showsUpdated = showsUpdated && model.unsavedChangeCount == 0,
                    isSaving = model.isSaving,
                    canUpdate = model.canUpdateResponse,
                    onDiscard = {
                        model.discardChanges()
                        closedEdits += 1
                        announce("Changes discarded.")
                    },
                    onUpdate = ::updateResponse,
                )
            }
        },
        // Above the bottom bar, as on every screen that shows the toast (the host's Results tab here).
        snackbarHost = { LeaveToastHost(leaveSaves) },
    ) { padding ->
        if (model.isLoading && poll == null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator()
            }
        } else if (poll == null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(model.detailError ?: "Poll not found")
                    TextButton(onClick = { holder.launch { load() } }) { Text("Retry") }
                }
            }
        } else if (answering && model.isInStack) {
            // Not a lazy list: the cards take vertical drags, which a list would scroll with.
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .verticalScroll(rememberScrollState())
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                PollHeader(model, poll)
                if (model.showsTabs) {
                    PollTabs(tab) { entry -> chosenTab = entry; if (entry == PollTab.RESULTS) saveOnLeave() }
                }
                Text(
                    "${model.answeredCount} of ${model.timeOptions.size} answered",
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MeetfulTheme.colors.muted,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                SwipeCardStack(
                    cards = model.stack.take(3).mapNotNull { id ->
                        val index = model.timeOptions.indexOfFirst { it.id == id }
                        if (index < 0) null
                        else SwipeCard.of(model.timeOptions[index], index + 1, poll.timezone) to model.cardCalendar(id)
                    },
                    total = model.timeOptions.size,
                    onAnswer = ::answerTop,
                    onSkip = {
                        if (model.skipTop()) announce("Skipped. Next: ${spokenName(model.stack.firstOrNull())}.")
                        else announce("Last option")
                    },
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                item { PollHeader(model, poll) }

                model.detailError?.let { message ->
                    item { Text(message, style = MaterialTheme.typography.bodySmall) }
                }
                if (model.calendarCheck.failedSources.isNotEmpty()) {
                    item {
                        Column {
                            Text("${calendarSourceNames(model.calendarCheck.failedSources)} couldn't be checked. Options marked \"Couldn't check\" may still conflict.",
                                style = MaterialTheme.typography.bodySmall)
                            TextButton(enabled = !model.isCheckingCalendar, onClick = { holder.launch { checkCalendar() } }) {
                                Text("Retry calendar check")
                            }
                        }
                    }
                } else if (model.calendarCheck.checkedSources.isNotEmpty()) {
                    item {
                        Text(checkedCaption(model.calendarCheck, model.timeOptions), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                model.calendarError?.let { message ->
                    item {
                        Text(message, style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }

                // Join Button
                if (model.myParticipant == null && poll.status == PollStatus.ACTIVE) {
                    item {
                        Button(
                            onClick = {
                                holder.launch { join() }
                            },
                            modifier = Modifier.fillMaxWidth(),
                            enabled = model.canMutatePoll
                        ) {
                            Text(if (model.isJoining) "Joining…" else "Join This Poll")
                        }
                        model.joinError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                    }
                }

                // "It's set", until the host reopens the results to change the day.
                if (finalEvent != null && !isChangingDay) {
                    item {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            FinalDayCard(finalEvent, model.finalOption?.let { model.responseSummary(it.id) }, model.now())
                            Button(onClick = { addToCalendar(context, finalEvent) }, modifier = Modifier.fillMaxWidth()) {
                                Icon(Icons.Default.Add, null, Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("Add it to your calendar")
                            }
                            if (model.canPickDay) {
                                TextButton(
                                    onClick = { isChangingDay = true; chosenTab = PollTab.RESULTS },
                                    enabled = model.canMutatePoll,
                                    modifier = Modifier.fillMaxWidth(),
                                ) { Text("Change the day") }
                            }
                        }
                    }
                }

                if (model.myParticipant != null && poll.status != PollStatus.ACTIVE && finalEvent == null) {
                    item {
                        Text(
                            "This poll is no longer accepting responses.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }

                if (model.showsTabs) {
                    item {
                        PollTabs(tab) { entry ->
                            // The host leaving their answers with changes saves them, as leaving the screen does.
                            if (entry == PollTab.RESULTS) saveOnLeave()
                            chosenTab = entry
                            // Leaving the results also leaves a day change, so the "It's set" card comes back.
                            if (entry == PollTab.ANSWERS) isChangingDay = false
                        }
                    }
                }

                if (answering) {
                    if (model.hasVersionConflict) {
                        item {
                            Card(colors = CardDefaults.cardColors(containerColor = MeetfulTheme.colors.warnBg)) {
                                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text("Your answers changed on another device", fontWeight = FontWeight.SemiBold,
                                        color = MeetfulTheme.colors.ink)
                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        Button(onClick = { holder.launch { keepMine() } }, enabled = !model.isSaving) { Text("Keep mine") }
                                        OutlinedButton(onClick = { holder.launch { useLatest() } }, enabled = !model.isSaving) { Text("Use the latest") }
                                    }
                                }
                            }
                        }
                    } else if (model.saveError != null && model.hasSavedResponse) {
                        item { Text("Couldn't save. Try again", color = MaterialTheme.colorScheme.error) }
                    }
                    if (!model.availabilityLoaded) {
                        item {
                            if (model.saveError != null) {
                                TextButton(onClick = { holder.launch { loadSavedAvailability() } }) {
                                    Text("Retry loading saved responses")
                                }
                            } else {
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                            }
                        }
                    } else {
                        item {
                            FinishedAnswers(
                                model = model,
                                closedEdits = closedEdits,
                                onRetry = {
                                    holder.launch {
                                        save()
                                        if (hasSavedResponse) announce("All ${timeOptions.size} answered. Your availability is saved.")
                                    }
                                },
                                onShowResults = seeResults,
                                onAnnounce = announce,
                                onEdit = { leaveSaves.dismissAll() },
                            )
                        }
                    }
                } else if (tab == PollTab.ANSWERS) {
                    item {
                        TimeOptionsCard(model.timeOptions) { option ->
                            TimeOptionRow(
                                option = option,
                                pollTimeZone = poll.timezone,
                                now = model.now(),
                                calendarStatus = when (option.id) {
                                    in model.calendarCheck.busy -> OptionCalendarStatus.Busy(model.calendarCheck.events[option.id].orEmpty())
                                    in model.calendarCheck.unchecked -> OptionCalendarStatus.Unchecked
                                    else -> OptionCalendarStatus.Free
                                },
                                responses = model.responseSummary(option.id),
                                // No poll setting hides the tally yet, so every viewer sees it as before.
                                showsResponseTallies = true,
                                canRespond = model.canRespond,
                                response = model.localResponses[option.id],
                                onResponseChange = { status -> model.setResponse(option.id, status) },
                                onShowResponses = {
                                    holder.coverWithChild()
                                    onNavigateToResponses(option.id)
                                },
                                onShowConflicts = { conflictOption = option }
                            )
                        }
                    }

                    if (model.saveError != null) {
                        item {
                            Text(model.saveError.orEmpty(), color = MaterialTheme.colorScheme.error)
                            if (model.myParticipant != null && !model.availabilityLoaded) {
                                TextButton(onClick = { holder.launch { loadSavedAvailability() } }) {
                                    Text("Retry loading saved responses")
                                }
                            } else if (model.hasVersionConflict) {
                                TextButton(onClick = { holder.launch { reviewLatestVersion() } }) {
                                    Text("Review latest saved version")
                                }
                            }
                        }
                    }
                } else {
                    if (isChangingDay) {
                        item {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    "Pick a new day to replace the one picked.",
                                    style = MaterialTheme.typography.bodyMedium,
                                    modifier = Modifier.weight(1f)
                                )
                                TextButton(onClick = { isChangingDay = false }) { Text("Keep it") }
                            }
                        }
                    }
                    model.saveError?.let { message ->
                        item { Text(message, color = MaterialTheme.colorScheme.error) }
                    }

                    item {
                        Text(
                            "Best first",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 4.dp)
                        )
                    }
                    val best = model.bestOptionId
                    val canPick = model.canPickDay && (finalEvent == null || isChangingDay)
                    val ranked = model.rankedTimeOptions
                    val leading = ranked.take(PollResultsText.LEADING_OPTION_COUNT)
                    val rest = ranked.drop(PollResultsText.LEADING_OPTION_COUNT)
                    val resultRow: @Composable (PollTimeOption) -> Unit = { option ->
                        PollResultRow(
                            option = option,
                            pollTimeZone = poll.timezone,
                            now = model.now(),
                            summary = model.responseSummary(option.id),
                            isBest = option.id == best,
                            yesNames = if (option.id == best) model.yesNames(option.id) else emptyList(),
                            onPick = { pickOption = option }.takeIf { canPick },
                            pickEnabled = model.canMutatePoll,
                            onShowResponses = {
                                holder.coverWithChild()
                                onNavigateToResponses(option.id)
                            },
                        )
                    }
                    items(leading, key = { it.id }) { resultRow(it) }
                    if (rest.isNotEmpty()) {
                        item(key = "more-results") {
                            MoreResultsToggle(
                                hiddenCount = rest.size,
                                expanded = showsMoreResults,
                                onToggle = { showsMoreResults = !showsMoreResults }
                            )
                        }
                        if (showsMoreResults) items(rest, key = { it.id }) { resultRow(it) }
                    }

                    // Nudging people to answer only helps while the poll still takes answers.
                    if (model.acceptsResponses) {
                        PollResultsText.waitingLine(model.participants)?.let { line ->
                            item {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        line,
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.weight(1f)
                                    )
                                    TextButton(onClick = { clipboardManager.setText(AnnotatedString(pollShareLink(poll.shareCode))) }) {
                                        Text("Copy link")
                                    }
                                }
                            }
                        }
                    }

                    if (model.isCreator && poll.status == PollStatus.ACTIVE) {
                        item {
                            OutlinedButton(
                                onClick = { showClosePollDialog = true },
                                enabled = model.canMutatePoll,
                                modifier = Modifier.fillMaxWidth(),
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)
                            ) {
                                Text("Close poll without picking a day")
                            }
                        }
                    }
                }

                // Participants
                item {
                    ParticipantsHeading(model.participants)
                }

                if (model.participants.isEmpty()) {
                    item {
                        Text(
                            "No participants yet",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                } else {
                    items(model.participants) { participant ->
                        ParticipantRow(
                            participant = participant,
                            isCurrentUser = model.isCurrentUser(participant)
                        )
                    }
                }

                if (model.offersLeave) {
                    item {
                        LeavePollSection(
                            enabled = model.canLeave,
                            isLeaving = model.isLeaving,
                            error = model.leaveError,
                            onLeave = { showLeavePollDialog = true },
                        )
                    }
                }
            }
        }
    }

    if (model.editDraft != null) {
        EditPollView(model, onSave = { holder.launch { saveDetails() } })
    }

    if (showLeavePollDialog) {
        AlertDialog(
            onDismissRequest = { showLeavePollDialog = false },
            title = { Text("Leave this poll?") },
            text = { Text("Your availability and comment will be removed. This can't be undone.") },
            confirmButton = {
                TextButton(onClick = {
                    holder.launch { leave() }
                    showLeavePollDialog = false
                }) {
                    Text("Leave Poll", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showLeavePollDialog = false }) {
                    Text("Cancel")
                }
            }
        )
    }

    if (showClosePollDialog) {
        AlertDialog(
            onDismissRequest = { showClosePollDialog = false },
            title = { Text("Close Poll") },
            text = { Text("Are you sure you want to close this poll? Once closed, participants will no longer be able to submit or modify their availability.") },
            confirmButton = {
                TextButton(onClick = {
                    holder.launch { close() }
                    showClosePollDialog = false
                }) {
                    Text("Close Poll")
                }
            },
            dismissButton = {
                TextButton(onClick = { showClosePollDialog = false }) {
                    Text("Cancel")
                }
            }
        )
    }

    model.conflictSnapshot?.let { latest ->
        AlertDialog(
            onDismissRequest = model::dismissConflict,
            title = { Text("Availability changed") },
            text = { Text("Latest saved responses: ${latest.responses.joinToString { it.status.name.lowercase() }}\nComment: ${latest.comment.orEmpty()}\nYour draft is still on this screen.") },
            confirmButton = {
                TextButton(onClick = model::keepDraft) { Text("Keep my draft") }
            },
            dismissButton = {
                TextButton(onClick = model::useSavedVersion) { Text("Use saved version") }
            },
        )
    }

    conflictOption?.let { option ->
        CalendarConflictsSheet(option, model.calendarCheck.events[option.id].orEmpty(), model.calendarCheck.window,
            onDismiss = { conflictOption = null })
    }

    pickOption?.let { option ->
        val day = TimeOptionLabels.date(option, poll?.timezone ?: "UTC", model.now())
        val label = if (option.isAllDay) day else "$day, ${TimeOptionLabels.timeRange(option.startTime, option.endTime)}"
        AlertDialog(
            onDismissRequest = { pickOption = null },
            title = { Text("Pick this day") },
            text = {
                val effect = if (poll?.status == PollStatus.ACTIVE) "This closes the poll to new answers." else "Everyone in the poll sees the new day."
                Text("Pick $label? $effect")
            },
            confirmButton = {
                TextButton(onClick = {
                    pickOption = null
                    holder.launch { if (finalize(option)) isChangingDay = false }
                }) {
                    Text("Pick")
                }
            },
            dismissButton = {
                TextButton(onClick = { pickOption = null }) {
                    Text("Cancel")
                }
            }
        )
    }
}

/** The title, status, and "You host · Dana's house · 7 of 9 answered · closes Fri, Jan 9". */
@Composable
private fun PollHeader(model: PollDetailModel, poll: Poll) {
    val closingSoon = poll.status == PollStatus.ACTIVE &&
        poll.closesAt?.let(model::deadlineStatus) == DeadlineStatus.CLOSING_SOON
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(poll.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            StatusBadge(poll.status)
            if (closingSoon) {
                Text(
                    "Closes soon",
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MeetfulTheme.colors.ink,
                    modifier = Modifier
                        .background(MeetfulTheme.colors.warnBg, RoundedCornerShape(50))
                        .padding(horizontal = 10.dp, vertical = 4.dp)
                )
            }
        }
        Text(metaLine(model, poll), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        poll.description?.takeIf { it.isNotBlank() }?.let { description ->
            Text(description, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

private fun metaLine(model: PollDetailModel, poll: Poll): String {
    val host = model.participants.firstOrNull { it.userId == poll.creatorId }
    val closes = poll.closesAt?.takeIf { poll.status == PollStatus.ACTIVE }?.let { closesAt ->
        // A due date's deadline is the start of the next day, so name the day its last moment falls on.
        val date = PollDates.dueDateLabel(closesAt, poll.timezone)
        if (model.deadlineStatus(closesAt) == DeadlineStatus.PAST_DUE) "closed $date" else "closes $date"
    }
    // Someone answering sees who asks and by when; the group's count waits on the results.
    val answeringGuest = model.isAnswering && !model.isCreator
    return listOfNotNull(
        if (model.isCreator) "You host" else host?.let { if (answeringGuest) it.displayName else "Hosted by ${it.displayName}" },
        poll.location?.takeIf { it.isNotBlank() },
        PollResultsText.answeredLabel(model.participants).takeIf { model.participants.isNotEmpty() && !answeringGuest },
        if (answeringGuest) closes?.replaceFirst("closes ", "answer by ") else closes,
    ).joinToString(" · ")
}

/** The poll's two views for the host: their own answers, and everyone's results. */
@Composable
private fun PollTabs(tab: PollTab, onSelect: (PollTab) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        PollTab.entries.forEachIndexed { index, entry ->
            SegmentedButton(
                selected = tab == entry,
                onClick = { onSelect(entry) },
                shape = SegmentedButtonDefaults.itemShape(index, PollTab.entries.size),
            ) { Text(entry.label) }
        }
    }
}

/**
 * Pinned under changed answers: how many changes wait, then Discard as an undo and Update at the
 * trailing end, where Save answers was.
 */
@Composable
private fun UnsavedChangesBar(
    count: Int, showsUpdated: Boolean, isSaving: Boolean, canUpdate: Boolean, onDiscard: () -> Unit, onUpdate: () -> Unit,
) {
    val colors = MeetfulTheme.colors
    Surface(color = if (showsUpdated) colors.pineTint else MaterialTheme.colorScheme.surfaceContainer, shadowElevation = 6.dp) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 8.dp)
                .semantics { liveRegion = LiveRegionMode.Polite },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (showsUpdated) {
                Icon(Icons.Default.Check, null, tint = colors.pine, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Response updated", color = colors.pine, fontWeight = FontWeight.SemiBold)
            } else {
                Text(SwipePoll.unsavedLabel(count), style = MaterialTheme.typography.bodyMedium, color = colors.muted,
                    modifier = Modifier.weight(1f))
                IconButton(onClick = onDiscard, enabled = !isSaving) {
                    Icon(Icons.AutoMirrored.Filled.Undo, "Discard changes")
                }
                Spacer(Modifier.width(8.dp))
                Button(
                    onClick = onUpdate,
                    enabled = canUpdate,
                    modifier = Modifier.heightIn(min = 48.dp).semantics {
                        contentDescription = "Update response, ${SwipePoll.unsavedLabel(count)}"
                    },
                ) {
                    if (isSaving) {
                        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onPrimary)
                    } else {
                        Icon(Icons.Default.ArrowUpward, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Update")
                    }
                }
            }
        }
    }
}

private tailrec fun Context.findActivity(): android.app.Activity? = when (this) {
    is android.app.Activity -> this
    is android.content.ContextWrapper -> baseContext.findActivity()
    else -> null
}

/** Opens the system share sheet with the poll's link and code. */
private fun sharePoll(context: Context, poll: Poll) {
    shareText(context, "Join my poll: ${poll.title}\n\n${pollShareLink(poll.shareCode)}\n\nShare Code: ${poll.shareCode}")
}

/** Opens the device calendar's new-event screen, filled in with the picked day. */
private fun addToCalendar(context: Context, event: FinalCalendarEvent) {
    val (begin, end) = event.insertBounds
    context.startActivity(Intent(Intent.ACTION_INSERT).apply {
        data = CalendarContract.Events.CONTENT_URI
        putExtra(CalendarContract.Events.TITLE, event.title)
        if (event.isAllDay) putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, true)
        putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, begin.toEpochMilliseconds())
        putExtra(CalendarContract.EXTRA_EVENT_END_TIME, end.toEpochMilliseconds())
        event.description?.let { putExtra(CalendarContract.Events.DESCRIPTION, it) }
        event.location?.let { putExtra(CalendarContract.Events.EVENT_LOCATION, it) }
    })
}

/** Ends the participants list for someone who can still leave this poll. */
@Composable
private fun LeavePollSection(enabled: Boolean, isLeaving: Boolean, error: String?, onLeave: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        OutlinedButton(
            onClick = onLeave,
            enabled = enabled,
            modifier = Modifier.fillMaxWidth(),
            colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
        ) {
            if (isLeaving) {
                CircularProgressIndicator(modifier = Modifier.size(20.dp), color = MaterialTheme.colorScheme.error)
            } else {
                Text("Leave Poll")
            }
        }
        Text(
            error ?: "Leaving removes your availability and comment.",
            style = MaterialTheme.typography.bodySmall,
            color = if (error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** An outcome's icon in a circle of its color, beside a heading that names the outcome. */
@Composable
fun ResponseIcon(outcome: ResponseOutcome) {
    val circle = Modifier.size(24.dp).clearAndSetSemantics {}
    when (outcome) {
        is ResponseOutcome.Answered -> Box(circle.background(outcome.status.tint(), CircleShape), contentAlignment = Alignment.Center) {
            Icon(outcome.status.icon, null, Modifier.size(14.dp), tint = outcome.status.onTint())
        }
        ResponseOutcome.NoResponse -> Box(circle.dashedOutline(MeetfulTheme.colors.no), contentAlignment = Alignment.Center) {
            Icon(Icons.Default.Remove, null, Modifier.size(14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
fun StatusBadge(status: PollStatus) {
    val colors = MeetfulTheme.colors
    val (foregroundColor, backgroundColor) = when (status) {
        PollStatus.ACTIVE -> colors.pine to colors.pineTint
        PollStatus.CLOSED -> colors.ink to colors.warnBg
        PollStatus.DRAFT, PollStatus.ARCHIVED -> colors.muted to colors.sunken
    }

    Surface(
        color = backgroundColor,
        shape = RoundedCornerShape(50)
    ) {
        Text(
            status.name.lowercase().replaceFirstChar { it.uppercase() },
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = foregroundColor
        )
    }
}

private fun checkedCaption(check: CalendarCheck, options: List<PollTimeOption>): String {
    val sources = calendarSourceNames(check.checkedSources)
    // The window never widens all-day options, so an all-day poll's check didn't use it.
    return if (check.window == ConflictWindow.NONE || options.all { it.isAllDay }) "Checked $sources."
    else "Checked $sources, including events within ${check.window.label}."
}

private fun calendarSourceNames(sources: List<CalendarSource>): String =
    sources.joinToString(" and ") { source ->
        when (source) {
            CalendarSource.APPLE_CALENDAR -> "Android Calendar"
            CalendarSource.GOOGLE_CALENDAR -> "Google Calendar (primary calendar)"
        }
    }
