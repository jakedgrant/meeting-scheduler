package com.meetingscheduler.android.ui

import android.os.Build
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseIn
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.QuestionMark
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedIconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.meetingscheduler.android.models.AvailabilityStatus
import com.meetingscheduler.android.models.CardCalendar
import com.meetingscheduler.android.models.SwipeCard
import com.meetingscheduler.android.models.SwipePoll
import com.meetingscheduler.android.ui.theme.MeetfulRadius
import com.meetingscheduler.android.ui.theme.MeetfulTheme
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch

/**
 * The stack of cards a participant answers by swiping: right for Available, left for Unavailable
 * and up for Maybe, or with the buttons under it and TalkBack actions.
 */
@Composable
fun SwipeCardStack(
    /** The cards still to answer with what each card's calendar shows, top first. */
    cards: List<Pair<SwipeCard, CardCalendar>>,
    total: Int,
    onAnswer: (AvailabilityStatus) -> Unit,
    onSkip: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val view = LocalView.current
    val reduceMotion = rememberReduceMotion()
    val dx = remember { Animatable(0f) }
    val dy = remember { Animatable(0f) }
    val fade = remember { Animatable(1f) }
    var flying by remember { mutableStateOf<AvailabilityStatus?>(null) }
    var pastThreshold by remember { mutableStateOf(false) }
    // Offsets in dp, so the thresholds read the same on every screen density.
    val dxDp = with(density) { dx.value.toDp().value }
    val dyDp = with(density) { dy.value.toDp().value }
    val top = cards.firstOrNull()?.first

    fun fly(status: AvailabilityStatus) {
        if (flying != null || cards.isEmpty()) return
        flying = status
        scope.launch {
          try {
            if (reduceMotion) {
                fade.animateTo(0f, tween(150, easing = EaseOut))
            } else {
                val travel = with(density) { 560.dp.toPx() }
                val up = with(density) { 900.dp.toPx() }
                val motion = tween<Float>(260, easing = EaseIn)
                when (status) {
                    AvailabilityStatus.AVAILABLE -> dx.animateTo(travel, motion)
                    AvailabilityStatus.UNAVAILABLE -> dx.animateTo(-travel, motion)
                    AvailabilityStatus.MAYBE -> dy.animateTo(-up, motion)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
            // The next card takes the top without animating in.
            onAnswer(status)
          } finally {
            // Even if the fly-off was interrupted, the stack takes input again.
            withContext(NonCancellable) { dx.snapTo(0f); dy.snapTo(0f); fade.snapTo(1f) }
            flying = null
          }
        }
    }

    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Box(Modifier.fillMaxWidth().padding(bottom = 28.dp), contentAlignment = Alignment.TopCenter) {
            val progress = SwipePoll.progress(dxDp, dyDp)
            val leading = SwipePoll.leading(dxDp, dyDp)
            cards.take(3).withIndex().reversed().forEach { (depth, entry) ->
                val (card, calendar) = entry
                val isTop = depth == 0
                // Each card behind sits 14dp lower and smaller, moving up as the top card leaves.
                val step = if (isTop) 0f else depth - progress.promote
                key(card.id) {
                    SwipeCardFace(
                        card = card,
                        calendar = calendar,
                        total = total,
                        leading = if (isTop) leading else null,
                        stamp = if (isTop) progress.stamp else 0f,
                        tint = if (isTop) progress.tint else 0f,
                        modifier = Modifier
                            .graphicsLayer {
                                val scale = if (reduceMotion) 1f else 1f - 0.05f * step
                                scaleX = scale; scaleY = scale
                                transformOrigin = TransformOrigin(0.5f, if (isTop) 0.85f else 1f)
                                translationY = with(density) { (14 * step).dp.toPx() } + if (isTop) dy.value else 0f
                                translationX = if (isTop) dx.value else 0f
                                rotationZ = if (isTop && !reduceMotion) dxDp / 18f else 0f
                            }
                            .alpha(if (isTop) fade.value else 1f)
                            .then(
                                if (isTop) Modifier
                                    .pointerInput(card.id) {
                                        detectDragGestures(
                                            onDrag = { change, amount ->
                                                if (flying != null) return@detectDragGestures
                                                change.consume()
                                                // Undispatched, so the next drag event reads this one's offset.
                                                scope.launch(start = CoroutineStart.UNDISPATCHED) {
                                                    dx.snapTo(dx.value + amount.x)
                                                    dy.snapTo(dy.value + amount.y)
                                                }
                                                val past = SwipePoll.answer(dx.value.toDp().value, dy.value.toDp().value) != null
                                                if (past && !pastThreshold) view.performHapticFeedback(thresholdHaptic())
                                                pastThreshold = past
                                            },
                                            onDragEnd = {
                                                pastThreshold = false
                                                // A touch released mid fly-off must not stop it.
                                                if (flying != null) return@detectDragGestures
                                                val status = SwipePoll.answer(dx.value.toDp().value, dy.value.toDp().value)
                                                if (status != null) fly(status) else scope.launch {
                                                    val back = if (reduceMotion) tween<Float>(150)
                                                        else spring(dampingRatio = 0.7f, stiffness = Spring.StiffnessMediumLow)
                                                    launch { dx.animateTo(0f, back) }
                                                    dy.animateTo(0f, back)
                                                }
                                            },
                                            onDragCancel = {
                                                pastThreshold = false
                                                if (flying != null) return@detectDragGestures
                                                scope.launch { dx.snapTo(0f); dy.snapTo(0f) }
                                            },
                                        )
                                    }
                                    .semantics {
                                        contentDescription = "Option ${card.position} of $total. ${card.spokenName}. ${calendarSummary(calendar)}"
                                        customActions = listOf(
                                            CustomAccessibilityAction("Available") { fly(AvailabilityStatus.AVAILABLE); true },
                                            CustomAccessibilityAction("Maybe") { fly(AvailabilityStatus.MAYBE); true },
                                            CustomAccessibilityAction("Unavailable") { fly(AvailabilityStatus.UNAVAILABLE); true },
                                            CustomAccessibilityAction("Skip for now") { onSkip(); true },
                                        )
                                    }
                                else Modifier.clearAndSetSemantics {}
                            ),
                    )
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(28.dp)) {
            val name = top?.spokenName.orEmpty()
            RoundAnswerButton("Unavailable", Icons.Default.Close, MeetfulTheme.colors.unavailableInk, "Unavailable for $name",
                enabled = flying == null && top != null) { fly(AvailabilityStatus.UNAVAILABLE) }
            RoundAnswerButton("Maybe", Icons.Default.QuestionMark, MeetfulTheme.colors.maybeInk, "Maybe for $name",
                enabled = flying == null && top != null) { fly(AvailabilityStatus.MAYBE) }
            RoundAnswerButton("Available", Icons.Default.Check, MeetfulTheme.colors.pine, "Available for $name",
                enabled = flying == null && top != null) { fly(AvailabilityStatus.AVAILABLE) }
        }
        TextButton(onClick = onSkip, enabled = flying == null, modifier = Modifier.heightIn(min = 48.dp)) {
            Text("Skip for now", color = MeetfulTheme.colors.muted, fontWeight = FontWeight.SemiBold)
        }
        // What each direction means, for sighted people; the buttons and actions say it to everyone else.
        Row(
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.clearAndSetSemantics {},
        ) {
            KeyLabel("Unavailable", leading = Icons.AutoMirrored.Filled.ArrowBack)
            KeyLabel("Maybe", leading = Icons.Default.ArrowUpward)
            KeyLabel("Available", trailing = Icons.AutoMirrored.Filled.ArrowForward)
        }
    }
}

private fun thresholdHaptic(): Int =
    if (Build.VERSION.SDK_INT >= 34) HapticFeedbackConstants.GESTURE_THRESHOLD_ACTIVATE
    else HapticFeedbackConstants.VIRTUAL_KEY

/** Whether the person turned animations off, which the card motion follows. */
@Composable
fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
}

private fun calendarSummary(calendar: CardCalendar): String = when (calendar) {
    CardCalendar.Hidden -> ""
    CardCalendar.Loading -> "Checking your calendar."
    CardCalendar.Unchecked -> "Couldn't check your calendar."
    CardCalendar.Free -> "You're free. Nothing on your calendars then."
    is CardCalendar.Busy -> calendar.rows.joinToString(" ") { "${it.title}, ${it.detail}." }
        .let { "${conflictHeading(calendar.rows.size)}. $it" }
}

private fun conflictHeading(count: Int) = if (count == 1) "1 conflict on your calendar" else "$count conflicts on your calendar"

@Composable
private fun RoundAnswerButton(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    color: androidx.compose.ui.graphics.Color,
    description: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        OutlinedIconButton(
            onClick = onClick,
            enabled = enabled,
            modifier = Modifier.size(60.dp).semantics { contentDescription = description },
            border = BorderStroke(1.dp, MeetfulTheme.colors.line),
        ) {
            Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(28.dp))
        }
        Text(
            label,
            style = MaterialTheme.typography.labelMedium,
            color = MeetfulTheme.colors.muted,
            modifier = Modifier.clearAndSetSemantics {},
        )
    }
}

@Composable
private fun KeyLabel(
    text: String,
    leading: androidx.compose.ui.graphics.vector.ImageVector? = null,
    trailing: androidx.compose.ui.graphics.vector.ImageVector? = null,
) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        leading?.let { Icon(it, null, Modifier.size(14.dp), tint = MeetfulTheme.colors.muted) }
        Text(text, style = MaterialTheme.typography.bodySmall, color = MeetfulTheme.colors.muted)
        trailing?.let { Icon(it, null, Modifier.size(14.dp), tint = MeetfulTheme.colors.muted) }
    }
}

/** A card's face: the option's day and time, its calendar, and while dragged the stamp of the answer it leans toward. */
@Composable
private fun SwipeCardFace(
    card: SwipeCard,
    calendar: CardCalendar,
    total: Int,
    leading: AvailabilityStatus?,
    stamp: Float,
    tint: Float,
    modifier: Modifier,
) {
    val colors = MeetfulTheme.colors
    Card(
        modifier = modifier.fillMaxWidth().heightIn(min = 300.dp),
        shape = RoundedCornerShape(MeetfulRadius.card),
        colors = CardDefaults.cardColors(containerColor = colors.card),
        elevation = CardDefaults.cardElevation(defaultElevation = 4.dp),
    ) {
        Box(Modifier.fillMaxWidth().heightIn(min = 300.dp)) {
            if (leading != null) {
                Box(Modifier.matchParentSize().background(leading.stampColor().copy(alpha = tint)))
            }
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Option ${card.position} of $total", style = MaterialTheme.typography.labelMedium, color = colors.muted)
                Text(card.weekday, style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.ExtraBold, color = colors.ink)
                Text(card.date, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, color = colors.ink)
                Text(listOfNotNull(card.time, card.length).joinToString(" · "), style = MaterialTheme.typography.bodyLarge, color = colors.muted)
                Spacer(Modifier.height(4.dp))
                CardCalendarSection(calendar)
            }
            if (leading != null) {
                val alignment = when (leading) {
                    AvailabilityStatus.AVAILABLE -> Alignment.TopStart
                    AvailabilityStatus.UNAVAILABLE -> Alignment.TopEnd
                    AvailabilityStatus.MAYBE -> Alignment.TopCenter
                }
                Text(
                    SwipePoll.label(leading).uppercase(),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Black,
                    color = leading.stampColor(),
                    modifier = Modifier
                        .align(alignment)
                        .padding(18.dp)
                        .graphicsLayer {
                            alpha = stamp
                            rotationZ = when (leading) {
                                AvailabilityStatus.AVAILABLE -> -8f
                                AvailabilityStatus.UNAVAILABLE -> 8f
                                AvailabilityStatus.MAYBE -> -4f
                            }
                        }
                        .border(3.dp, leading.stampColor(), RoundedCornerShape(6.dp))
                        .padding(horizontal = 10.dp, vertical = 4.dp)
                        .clearAndSetSemantics {},
                )
            }
        }
    }
}

/** What the participant's calendars say about the option. Conflicts are information only. */
@Composable
fun CardCalendarSection(calendar: CardCalendar) {
    val colors = MeetfulTheme.colors
    when (calendar) {
        CardCalendar.Hidden -> Unit
        CardCalendar.Loading -> {
            val reduceMotion = rememberReduceMotion()
            val pulse = if (reduceMotion) 1f else rememberInfiniteTransition(label = "shimmer")
                .animateFloat(1f, 0.5f, infiniteRepeatable(tween(800), RepeatMode.Reverse), label = "shimmer").value
            Column(Modifier.alpha(pulse), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.width(120.dp).height(12.dp).background(colors.sunken, RoundedCornerShape(4.dp)))
                Box(Modifier.fillMaxWidth().height(32.dp).background(colors.sunken, RoundedCornerShape(4.dp)))
            }
        }
        CardCalendar.Unchecked ->
            Text("Couldn't check your calendar", style = MaterialTheme.typography.bodySmall, color = colors.muted)
        CardCalendar.Free -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Your calendar", style = MaterialTheme.typography.labelMedium, color = colors.muted)
            Column(
                Modifier.fillMaxWidth().background(colors.pineTint, RoundedCornerShape(10.dp)).padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text("You're free", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = colors.pine)
                Text("Nothing on your calendars then", style = MaterialTheme.typography.bodySmall, color = colors.muted)
            }
        }
        is CardCalendar.Busy -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(conflictHeading(calendar.rows.size), style = MaterialTheme.typography.labelMedium, color = colors.muted)
            calendar.rows.forEach { row ->
                Column(
                    Modifier.fillMaxWidth().background(colors.warnBg, RoundedCornerShape(10.dp)).padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(row.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = colors.ink)
                    Text(row.detail, style = MaterialTheme.typography.bodySmall, color = colors.muted)
                }
            }
        }
    }
}

/** The ink of an answer's stamp, pill text and buttons. */
@Composable
fun AvailabilityStatus.stampColor() = when (this) {
    AvailabilityStatus.AVAILABLE -> MeetfulTheme.colors.pine
    AvailabilityStatus.MAYBE -> MeetfulTheme.colors.maybeInk
    AvailabilityStatus.UNAVAILABLE -> MeetfulTheme.colors.unavailableInk
}

/** The light background of an answer's pill. */
@Composable
fun AvailabilityStatus.pillBackground() = when (this) {
    AvailabilityStatus.AVAILABLE -> MeetfulTheme.colors.yesTint
    AvailabilityStatus.MAYBE -> MeetfulTheme.colors.maybeTint
    AvailabilityStatus.UNAVAILABLE -> MeetfulTheme.colors.sunken
}
