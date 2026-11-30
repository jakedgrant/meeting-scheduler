package com.meetingscheduler.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.PollDates
import com.meetingscheduler.android.services.PollResponsesPolls
import kotlinx.datetime.Instant
import java.text.SimpleDateFormat
import java.util.*

// Extension function to convert kotlinx.datetime.Instant to java.time.Instant
private fun Instant.toJavaInstant(): java.time.Instant {
    return java.time.Instant.ofEpochMilli(this.toEpochMilliseconds())
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TimeOptionResponsesView(
    pollId: String,
    timeOptionId: String,
    pollService: PollResponsesPolls,
    onNavigateBack: () -> Unit
) {
    // The holder is kept by the navigation entry's store, so the load outlasts the Activity.
    val holder = timeOptionResponsesHolder(pollId, timeOptionId, pollService)
    val model = holder.opened.getOrThrow()
    val groupedResponses = model.grouped
    val timeOption = model.timeOption
    val pollTimeZone = model.pollTimeZone
    val loadError = model.loadError
    // Read here: the list builder below is not composable.
    val noResponseColor = MaterialTheme.colorScheme.onSurfaceVariant

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Responses") },
                navigationIcon = {
                    IconButton(onClick = onNavigateBack) {
                        Icon(Icons.Default.ArrowBack, "Back")
                    }
                }
            )
        }
    ) { padding ->
        if (model.isLoading) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator()
            }
        } else if (loadError != null) {
            Column(Modifier.padding(padding).padding(24.dp)) {
                Text(loadError)
                TextButton(onClick = { holder.launch { load() } }) { Text("Retry") }
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                // Time Option Info
                timeOption?.let { option ->
                    item {
                        Card {
                            Column(
                                modifier = Modifier.padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                val dateFormat = SimpleDateFormat("MMMM d, yyyy", Locale.getDefault())
                                    .apply { timeZone = PollDates.displayZone(option.isAllDay, pollTimeZone) }
                                Text(
                                    dateFormat.format(Date.from(option.startTime.toJavaInstant())),
                                    style = MaterialTheme.typography.titleMedium
                                )

                                if (option.isAllDay) {
                                    Text(
                                        "All day",
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                } else {
                                    val timeFormat = SimpleDateFormat("h:mm a", Locale.getDefault())
                                    val start = timeFormat.format(Date.from(option.startTime.toJavaInstant()))
                                    val end = timeFormat.format(Date.from(option.endTime.toJavaInstant()))
                                    Text(
                                        "$start - $end",
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                // Responses, from everyone in the poll
                if (model.participants.isEmpty()) {
                    item {
                        Card {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(32.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    "No participants yet",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                } else {
                    responseGroup(groupedResponses.available, Icons.Default.Check, Color(0xFF1B5E20), "Available", spacedAbove = false)
                    responseGroup(groupedResponses.maybe, Icons.Default.HelpOutline, Color(0xFFE65100), "Tentative")
                    responseGroup(groupedResponses.unavailable, Icons.Default.Close, Color(0xFFC62828), "Not Available")
                    responseGroup(groupedResponses.noResponse, Icons.Default.Remove, noResponseColor, "No Response")
                }
            }
        }
    }
}

/** One answer's group under a "Title (n)" header, left out when nobody gave that answer. */
private fun LazyListScope.responseGroup(
    items: List<ResponseItem>,
    icon: ImageVector,
    color: Color,
    title: String,
    spacedAbove: Boolean = true
) {
    if (items.isEmpty()) return
    item {
        if (spacedAbove) Spacer(Modifier.height(8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = color, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(8.dp))
            Text("$title (${items.size})", style = MaterialTheme.typography.titleSmall, color = color)
        }
    }
    items(items) { item ->
        ResponseRow(item)
    }
}

@Composable
fun ResponseRow(item: ResponseItem) {
    Card(
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(
                item.participantName,
                style = MaterialTheme.typography.bodyLarge
            )

            if (!item.note.isNullOrBlank()) {
                Text(
                    item.note,
                    style = MaterialTheme.typography.bodySmall,
                    fontStyle = FontStyle.Italic,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}
