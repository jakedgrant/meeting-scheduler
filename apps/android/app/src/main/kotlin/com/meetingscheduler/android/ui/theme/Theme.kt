package com.meetingscheduler.android.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf

private val LocalMeetfulColors = staticCompositionLocalOf { LightMeetfulColors }

/** The Meetful colors for the current light or dark theme, for what Material's roles don't name. */
object MeetfulTheme {
    val colors: MeetfulColors
        @Composable @ReadOnlyComposable get() = LocalMeetfulColors.current
}

/**
 * Meetful's own light and dark schemes. Wallpaper (dynamic) colors stay off so the app
 * looks the same on every device.
 */
@Composable
fun MeetingSchedulerTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    val colors = if (darkTheme) DarkMeetfulColors else LightMeetfulColors
    CompositionLocalProvider(LocalMeetfulColors provides colors) {
        MaterialTheme(
            colorScheme = colors.toColorScheme(darkTheme),
            typography = Typography,
            content = content
        )
    }
}

private fun MeetfulColors.toColorScheme(dark: Boolean): ColorScheme {
    val base = if (dark) darkColorScheme() else lightColorScheme()
    return base.copy(
        primary = pine,
        onPrimary = onPine,
        primaryContainer = pineTint,
        onPrimaryContainer = pineStrong,
        inversePrimary = pineTint,
        secondary = pine,
        onSecondary = onPine,
        secondaryContainer = pineTint,
        onSecondaryContainer = pineStrong,
        tertiary = marigold,
        onTertiary = onMarigold,
        tertiaryContainer = warnBg,
        onTertiaryContainer = ink,
        background = paper,
        onBackground = ink,
        surface = paper,
        onSurface = ink,
        surfaceVariant = sunken,
        onSurfaceVariant = muted,
        // Cards, sheets, dialogs and fields sit on the card color; no tonal tint.
        surfaceTint = card,
        surfaceBright = card,
        surfaceDim = sunken,
        surfaceContainerLowest = card,
        surfaceContainerLow = card,
        surfaceContainer = card,
        surfaceContainerHigh = card,
        surfaceContainerHighest = card,
        inverseSurface = ink,
        inverseOnSurface = paper,
        outline = field,
        outlineVariant = line,
        error = danger,
        onError = onDanger,
        errorContainer = dangerBg,
        onErrorContainer = danger,
        scrim = base.scrim,
    )
}
