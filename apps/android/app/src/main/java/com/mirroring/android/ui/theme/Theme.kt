package com.mirroring.android.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider

private val DarkColors = darkColorScheme(
    primary = DarkPalette.accent,
    onPrimary = DarkPalette.onAccent,
    primaryContainer = DarkPalette.surfaceRaised,
    onPrimaryContainer = DarkPalette.text,
    secondary = DarkPalette.success,
    onSecondary = DarkPalette.onAccent,
    secondaryContainer = DarkPalette.surfaceRaised,
    onSecondaryContainer = DarkPalette.text,
    background = DarkPalette.background,
    onBackground = DarkPalette.text,
    surface = DarkPalette.surface,
    onSurface = DarkPalette.text,
    surfaceVariant = DarkPalette.surfaceRaised,
    onSurfaceVariant = DarkPalette.textSecondary,
    outline = DarkPalette.outline,
    outlineVariant = DarkPalette.outline,
    error = DarkPalette.error,
    onError = DarkPalette.onError,
    errorContainer = DarkPalette.surface,
    onErrorContainer = DarkPalette.errorText,
)

private val LightColors = lightColorScheme(
    primary = LightPalette.accent,
    onPrimary = LightPalette.onAccent,
    primaryContainer = LightPalette.surfaceRaised,
    onPrimaryContainer = LightPalette.text,
    secondary = LightPalette.success,
    onSecondary = LightPalette.onAccent,
    secondaryContainer = LightPalette.surfaceRaised,
    onSecondaryContainer = LightPalette.text,
    background = LightPalette.background,
    onBackground = LightPalette.text,
    surface = LightPalette.surface,
    onSurface = LightPalette.text,
    surfaceVariant = LightPalette.surfaceRaised,
    onSurfaceVariant = LightPalette.textSecondary,
    outline = LightPalette.outline,
    outlineVariant = LightPalette.outline,
    error = LightPalette.error,
    onError = LightPalette.onError,
    errorContainer = LightPalette.surface,
    onErrorContainer = LightPalette.errorText,
)

private val MirroringShapes = Shapes(
    extraSmall = RoundedCornerShape(Tokens.Radius),
    small = RoundedCornerShape(Tokens.Radius),
    medium = RoundedCornerShape(Tokens.Radius),
    large = RoundedCornerShape(Tokens.Radius),
    extraLarge = RoundedCornerShape(Tokens.Radius),
)

@Composable
fun MirroringTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val palette = if (darkTheme) DarkPalette else LightPalette
    val colors = if (darkTheme) DarkColors else LightColors
    CompositionLocalProvider(LocalPalette provides palette) {
        MaterialTheme(
            colorScheme = colors,
            typography = MirroringTypography,
            shapes = MirroringShapes,
            content = content,
        )
    }
}
