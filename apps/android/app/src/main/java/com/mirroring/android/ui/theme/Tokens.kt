package com.mirroring.android.ui.theme

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

@Immutable
data class MirroringPalette(
    val background: Color,
    val surface: Color,
    val surfaceRaised: Color,
    val outline: Color,
    val text: Color,
    val textSecondary: Color,
    val accent: Color,
    val accentText: Color,
    val onAccent: Color,
    val success: Color,
    val successText: Color,
    val error: Color,
    val errorText: Color,
    val onError: Color,
)

val DarkPalette = MirroringPalette(
    background = Color(0xFF0B0D12),
    surface = Color(0xFF151922),
    surfaceRaised = Color(0xFF1C2230),
    outline = Color(0xFF252B38),
    text = Color(0xFFE8EBF2),
    textSecondary = Color(0xFF9AA3B2),
    accent = Color(0xFF5B8CFF),
    accentText = Color(0xFF5B8CFF),
    onAccent = Color(0xFF0B0D12),
    success = Color(0xFF35C48B),
    successText = Color(0xFF35C48B),
    error = Color(0xFFFF5D6C),
    errorText = Color(0xFFFF5D6C),
    onError = Color(0xFF0B0D12),
)

val LightPalette = MirroringPalette(
    background = Color(0xFFF4F6FA),
    surface = Color(0xFFFFFFFF),
    surfaceRaised = Color(0xFFE9EEF7),
    outline = Color(0xFFDCE2ED),
    text = Color(0xFF10141C),
    textSecondary = Color(0xFF566070),
    accent = Color(0xFF5B8CFF),
    accentText = Color(0xFF2F55C7),
    onAccent = Color(0xFF0B0D12),
    success = Color(0xFF35C48B),
    successText = Color(0xFF0B7A55),
    error = Color(0xFFFF5D6C),
    errorText = Color(0xFFC92A3E),
    onError = Color(0xFF0B0D12),
)

val LocalPalette = staticCompositionLocalOf { DarkPalette }

object Tokens {
    val Radius: Dp = 12.dp
    val ScreenPadding: Dp = 16.dp
    val ButtonMinHeight: Dp = 52.dp
    val TouchTarget: Dp = 48.dp
}
