package com.meetingscheduler.android.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import com.meetingscheduler.android.R

/** One instance of a variable font, pinned to `weight` on its weight axis. */
@OptIn(ExperimentalTextApi::class)
private fun variableFont(resource: Int, weight: FontWeight) = Font(
    resource,
    weight,
    variationSettings = FontVariation.Settings(FontVariation.weight(weight.weight))
)

/** Bricolage Grotesque, for display (800) and title (700) text. */
val BricolageGrotesque = FontFamily(
    variableFont(R.font.bricolage_grotesque, FontWeight.Bold),
    variableFont(R.font.bricolage_grotesque, FontWeight.ExtraBold),
)

/** Inter, for body and label text. */
val Inter = FontFamily(
    variableFont(R.font.inter, FontWeight.Normal),
    variableFont(R.font.inter, FontWeight.Medium),
    variableFont(R.font.inter, FontWeight.SemiBold),
    variableFont(R.font.inter, FontWeight.Bold),
)

private val Default = Typography()

val Typography = Typography(
    displayLarge = Default.displayLarge.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.ExtraBold),
    displayMedium = Default.displayMedium.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.ExtraBold),
    displaySmall = Default.displaySmall.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.ExtraBold),
    headlineLarge = Default.headlineLarge.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.ExtraBold),
    headlineMedium = Default.headlineMedium.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.Bold),
    headlineSmall = Default.headlineSmall.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.Bold),
    titleLarge = Default.titleLarge.copy(fontFamily = BricolageGrotesque, fontWeight = FontWeight.Bold),
    titleMedium = Default.titleMedium.copy(fontFamily = Inter, fontWeight = FontWeight.SemiBold),
    titleSmall = Default.titleSmall.copy(fontFamily = Inter, fontWeight = FontWeight.SemiBold),
    bodyLarge = Default.bodyLarge.copy(fontFamily = Inter),
    bodyMedium = Default.bodyMedium.copy(fontFamily = Inter),
    bodySmall = Default.bodySmall.copy(fontFamily = Inter),
    labelLarge = Default.labelLarge.copy(fontFamily = Inter),
    labelMedium = Default.labelMedium.copy(fontFamily = Inter),
    labelSmall = Default.labelSmall.copy(fontFamily = Inter),
)
