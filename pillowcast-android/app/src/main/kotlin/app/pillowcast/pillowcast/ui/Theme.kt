package app.pillowcast.pillowcast.ui

import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.R
import app.pillowcast.pillowcast.core.Prefs

/** How the app is laid out and coloured, chosen in Settings. The same three on every platform. */
enum class Look(
    val key: String,
    val title: String,
    val accent: Color,
    val deep: Color,
    val glow: Color,
    val background: Color,
    val surface: Color,
    /** The sidebar or tab bar. */
    val bar: Color,
) {
    SIDEBAR("sidebar", "Sidebar", Color(0xFF7FD1C7), Color(0xFF2F8F88), Color(0xFF9BE3C8), Color(0xFF1B2024), Color(0xFF232A2F), Color(0xFF14181B)),
    TOP_TEN("topTen", "Top 10", Color(0xFFFFC062), Color(0xFFB9741A), Color(0xFFFFD894), Color(0xFF0A0B0E), Color(0xFF191B21), Color(0xFF111318)),
    EMBER("ember", "Ember", Color(0xFFFF9466), Color(0xFFB64A20), Color(0xFFFFB487), Color(0xFF1A0F0E), Color(0xFF2C1B18), Color(0xFF251614));

    val gradient get() = Brush.linearGradient(listOf(accent, glow))

    companion object {
        val current get() = entries.firstOrNull { it.key == Prefs.string(Prefs.LOOK) } ?: SIDEBAR
    }
}

val Card = Color(0x0FFFFFFF)
val Subtle = Color(0x99FFFFFF)
val Faint = Color(0x73FFFFFF)
val Online = Color(0xFF5BD68A)
val Offline = Color(0xFFF26B6B)
val Bebas = FontFamily(Font(R.font.bebas_neue))
val Small = TextStyle(fontSize = 13.sp, lineHeight = 18.sp)

@Composable
fun PillowcastTheme(content: @Composable () -> Unit) {
    val look = Look.current
    MaterialTheme(
        colorScheme = darkColorScheme(
            primary = look.accent,
            onPrimary = Color.Black,
            primaryContainer = look.deep,
            onPrimaryContainer = Color.White,
            secondary = look.accent,
            onSecondary = Color.Black,
            secondaryContainer = look.accent.copy(alpha = 0.22f),
            onSecondaryContainer = Color.White,
            tertiary = look.glow,
            background = look.background,
            onBackground = Color.White,
            surface = look.background,
            onSurface = Color.White,
            surfaceVariant = look.surface,
            onSurfaceVariant = Color(0xCCFFFFFF),
            surfaceContainerLowest = look.bar,
            surfaceContainerLow = look.surface,
            surfaceContainer = look.surface,
            surfaceContainerHigh = look.surface,
            surfaceContainerHighest = look.surface,
            outline = Color(0x66FFFFFF),
            outlineVariant = Color(0x26FFFFFF),
            error = Offline,
        ),
    ) {
        CompositionLocalProvider(LocalContentColor provides Color.White, content = content)
    }
}

val Bold = FontWeight.Bold
val Heavy = FontWeight.ExtraBold
