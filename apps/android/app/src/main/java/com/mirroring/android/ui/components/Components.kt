package com.mirroring.android.ui.components

import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Phone
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.mirroring.android.R
import com.mirroring.android.ui.state.DebugStats
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.Tokens

@Composable
fun PrimaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    phase: String? = null,
) {
    val palette = LocalPalette.current
    Column(modifier = modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Button(
            onClick = onClick,
            modifier = modifier.heightIn(min = Tokens.ButtonMinHeight),
            enabled = enabled && phase == null,
            shape = RoundedCornerShape(Tokens.Radius),
            colors = ButtonDefaults.buttonColors(
                containerColor = palette.accent,
                contentColor = palette.onAccent,
                disabledContainerColor = palette.surfaceRaised,
                disabledContentColor = palette.textSecondary,
            ),
            contentPadding = PaddingValues(horizontal = 24.dp, vertical = 14.dp),
        ) {
            Text(
                text = text,
                style = MaterialTheme.typography.labelLarge,
                textAlign = TextAlign.Center,
            )
        }
        if (phase != null) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = "Available in $phase",
                style = MaterialTheme.typography.labelSmall,
                color = palette.textSecondary,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
fun SecondaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    phase: String? = null,
) {
    val palette = LocalPalette.current
    Column(modifier = modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        OutlinedButton(
            onClick = onClick,
            modifier = modifier.heightIn(min = Tokens.TouchTarget),
            enabled = enabled && phase == null,
            shape = RoundedCornerShape(Tokens.Radius),
            border = BorderStroke(1.dp, palette.outline),
            colors = ButtonDefaults.outlinedButtonColors(
                contentColor = palette.text,
                disabledContentColor = palette.textSecondary,
            ),
            contentPadding = PaddingValues(horizontal = 24.dp, vertical = 12.dp),
        ) {
            Text(text = text, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
        }
        if (phase != null) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = "Available in $phase",
                style = MaterialTheme.typography.labelSmall,
                color = palette.textSecondary,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
fun StateMessage(
    icon: ImageVector,
    title: String,
    body: String,
    modifier: Modifier = Modifier,
    iconTint: Color = LocalPalette.current.accent,
    primaryLabel: String? = null,
    onPrimary: (() -> Unit)? = null,
    secondaryLabel: String? = null,
    onSecondary: (() -> Unit)? = null,
    phase: String? = null,
) {
    val palette = LocalPalette.current
    Column(
        modifier = modifier.fillMaxWidth().padding(vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Box(
            modifier = Modifier.size(64.dp).clip(CircleShape).background(palette.surfaceRaised),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = iconTint,
                modifier = Modifier.size(30.dp),
            )
        }
        Spacer(Modifier.height(16.dp))
        Text(
            text = title,
            style = MaterialTheme.typography.titleLarge,
            color = palette.text,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = body,
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        if (primaryLabel != null && onPrimary != null) {
            Spacer(Modifier.height(24.dp))
            PrimaryButton(
                text = primaryLabel,
                onClick = onPrimary,
                modifier = Modifier.fillMaxWidth(),
                phase = phase,
            )
        }
        if (secondaryLabel != null && onSecondary != null) {
            Spacer(Modifier.height(8.dp))
            SecondaryButton(
                text = secondaryLabel,
                onClick = onSecondary,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
fun LoadingMessage(
    title: String,
    body: String,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    Column(
        modifier = modifier.fillMaxWidth().padding(vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        CircularProgressIndicator(
            color = palette.accent,
            strokeWidth = 3.dp,
            modifier = Modifier.size(40.dp),
        )
        Spacer(Modifier.height(16.dp))
        Text(
            text = title,
            style = MaterialTheme.typography.titleLarge,
            color = palette.text,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = body,
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
    }
}

enum class StatusTone { Success, Neutral, Error }

@Composable
fun StatusBadge(
    label: String,
    tone: StatusTone = StatusTone.Success,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    val background = when (tone) {
        StatusTone.Success -> palette.success.copy(alpha = 0.16f)
        StatusTone.Neutral -> palette.textSecondary.copy(alpha = 0.16f)
        StatusTone.Error -> palette.errorText.copy(alpha = 0.16f)
    }
    val contentColor = when (tone) {
        StatusTone.Success -> palette.successText
        StatusTone.Neutral -> palette.textSecondary
        StatusTone.Error -> palette.errorText
    }
    val icon = when (tone) {
        StatusTone.Success -> Icons.Filled.CheckCircle
        StatusTone.Neutral -> Icons.Filled.Info
        StatusTone.Error -> Icons.Filled.Warning
    }
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(Tokens.Radius))
            .background(background)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = contentColor,
            modifier = Modifier.size(14.dp),
        )
        Text(text = label, style = MaterialTheme.typography.labelSmall, color = contentColor)
    }
}

@Composable
fun DeviceCard(
    name: String,
    meta: String,
    statusLabel: String,
    statusTone: StatusTone,
    actionLabel: String,
    onAction: () -> Unit,
    modifier: Modifier = Modifier,
    transports: List<String> = emptyList(),
    phase: String? = null,
    isSharing: Boolean = false,
) {
    val palette = LocalPalette.current
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(Tokens.Radius),
        color = palette.surface,
        border = BorderStroke(1.dp, palette.outline),
    ) {
        Column(modifier = Modifier.padding(16.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Box(
                    modifier = Modifier.size(44.dp).clip(CircleShape).background(palette.surfaceRaised),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Filled.Phone,
                        contentDescription = null,
                        tint = palette.accent,
                        modifier = Modifier.size(22.dp),
                    )
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = name, style = MaterialTheme.typography.titleMedium, color = palette.text)
                    Text(text = meta, style = MaterialTheme.typography.bodySmall, color = palette.textSecondary)
                }
            }
            Spacer(Modifier.height(12.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                StatusBadge(
                    label = if (isSharing) stringResource(R.string.status_sharing) else statusLabel,
                    tone = if (isSharing) StatusTone.Success else statusTone,
                )
                transports.forEach { transport ->
                    StatusBadge(label = transport, tone = StatusTone.Success)
                }
            }
            Spacer(Modifier.height(16.dp))
            SecondaryButton(
                text = if (isSharing) stringResource(R.string.home_device_stop_action) else actionLabel,
                onClick = onAction,
                modifier = Modifier.fillMaxWidth(),
                phase = phase,
            )
        }
    }
}

@Composable
fun DebugOverlay(
    stats: DebugStats,
    modifier: Modifier = Modifier,
) {
    val overlayBackground = Color(0xFF0B0D12).copy(alpha = 0.72f)
    val labelColor = Color(0xFF9AA3B2)
    val valueColor = Color(0xFFE8EBF2)
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(Tokens.Radius))
            .background(overlayBackground)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        OverlayMetric(
            label = stringResource(R.string.overlay_fps),
            value = stringResource(R.string.overlay_fps_value, stats.fps),
            labelColor = labelColor,
            valueColor = valueColor,
        )
        OverlayMetric(
            label = stringResource(R.string.overlay_bitrate),
            value = stringResource(R.string.overlay_bitrate_value, stats.bitrateMbps),
            labelColor = labelColor,
            valueColor = valueColor,
        )
        OverlayMetric(
            label = stringResource(R.string.overlay_rtt),
            value = stringResource(R.string.overlay_rtt_value, stats.rttMs),
            labelColor = labelColor,
            valueColor = valueColor,
        )
    }
}

@Composable
private fun OverlayMetric(
    label: String,
    value: String,
    labelColor: Color,
    valueColor: Color,
) {
    Column {
        Text(text = label, style = MaterialTheme.typography.labelSmall, color = labelColor)
        Text(
            text = value,
            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
            color = valueColor,
        )
    }
}

@Composable
fun VideoSurface(
    aspectRatio: Float,
    modifier: Modifier = Modifier,
    label: String? = null,
    stats: DebugStats? = null,
) {
    val palette = LocalPalette.current
    Box(
        modifier = modifier
            .fillMaxWidth()
            .aspectRatio(aspectRatio)
            .clip(RoundedCornerShape(Tokens.Radius))
            .background(Color.Black)
            .border(1.dp, palette.outline, RoundedCornerShape(Tokens.Radius)),
    ) {
        if (label != null) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                color = Color(0xFFE8EBF2),
                modifier = Modifier.align(Alignment.TopStart).padding(12.dp),
            )
        }
        if (stats != null) {
            DebugOverlay(
                stats = stats,
                modifier = Modifier.align(Alignment.BottomStart).padding(12.dp),
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MirroringTopBar(
    title: String,
    onBack: (() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val palette = LocalPalette.current
    TopAppBar(
        title = { Text(text = title, style = MaterialTheme.typography.titleMedium) },
        navigationIcon = {
            if (onBack != null) {
                IconButton(onClick = onBack) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                        contentDescription = stringResource(R.string.nav_back),
                        tint = palette.text,
                    )
                }
            }
        },
        actions = actions,
        colors = TopAppBarDefaults.topAppBarColors(
            containerColor = palette.background,
            titleContentColor = palette.text,
            actionIconContentColor = palette.text,
            navigationIconContentColor = palette.text,
        ),
    )
}

enum class TopLevelTab(
    @param:StringRes val labelRes: Int,
    val icon: ImageVector,
) {
    Home(R.string.nav_home, Icons.Filled.Home),
    Settings(R.string.nav_settings, Icons.Filled.Settings),
}

@Composable
fun MirroringBottomBar(
    selected: TopLevelTab,
    onSelect: (TopLevelTab) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    NavigationBar(
        modifier = modifier,
        containerColor = palette.surface,
        contentColor = palette.text,
        tonalElevation = 0.dp,
    ) {
        TopLevelTab.entries.forEach { tab ->
            NavigationBarItem(
                selected = selected == tab,
                onClick = { onSelect(tab) },
                icon = {
                    Icon(
                        imageVector = tab.icon,
                        contentDescription = null,
                    )
                },
                label = { Text(text = stringResource(tab.labelRes)) },
                colors = NavigationBarItemDefaults.colors(
                    selectedIconColor = palette.onAccent,
                    selectedTextColor = palette.accentText,
                    indicatorColor = palette.accent,
                    unselectedIconColor = palette.textSecondary,
                    unselectedTextColor = palette.textSecondary,
                ),
            )
        }
    }
}

@Composable
fun ScreenScaffold(
    title: String,
    onBack: (() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
    bottomBar: @Composable () -> Unit = {},
    content: @Composable (PaddingValues) -> Unit,
) {
    val palette = LocalPalette.current
    Scaffold(
        modifier = Modifier.fillMaxSize(),
        containerColor = palette.background,
        contentColor = palette.text,
        topBar = {
            MirroringTopBar(
                title = title,
                onBack = onBack,
                actions = actions,
            )
        },
        bottomBar = bottomBar,
        content = content,
    )
}
