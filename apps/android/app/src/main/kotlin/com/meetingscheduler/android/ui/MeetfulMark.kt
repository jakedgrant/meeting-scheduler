package com.meetingscheduler.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.Dp
import com.meetingscheduler.android.ui.theme.LightMeetfulColors

/**
 * The Meetful mark: a week of days, with the marigold one most people can make. It keeps its
 * light colors in dark mode, like the web and iOS marks.
 */
@Composable
fun MeetfulMark(size: Dp, modifier: Modifier = Modifier) {
    Canvas(modifier.size(size)) {
        // Drawn on the mark's 56-unit grid.
        val unit = this.size.minDimension / 56f
        drawRoundRect(LightMeetfulColors.pine, cornerRadius = CornerRadius(16 * unit))
        for ((x, y) in listOf(17 to 21, 28 to 21, 39 to 21, 17 to 35, 39 to 35)) {
            drawCircle(LightMeetfulColors.pineTint, radius = 4 * unit, center = Offset(x * unit, y * unit))
        }
        drawCircle(LightMeetfulColors.marigold, radius = 7 * unit, center = Offset(28 * unit, 35 * unit))
    }
}
