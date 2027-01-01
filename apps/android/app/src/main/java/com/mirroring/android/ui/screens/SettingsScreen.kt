package com.mirroring.android.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ExitToApp
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import com.mirroring.android.AppVariant
import com.mirroring.android.Appearance
import com.mirroring.android.BuildConfig
import com.mirroring.android.R
import com.mirroring.android.UpdateCheckFrequency
import com.mirroring.android.UpdateChecker
import com.mirroring.android.domain.PairedDevice
import com.mirroring.android.usb.TransportMode
import com.mirroring.android.ui.components.MirroringBottomBar
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.TopLevelTab
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.MirroringTheme
import com.mirroring.android.ui.theme.Tokens

@Composable
fun SettingsScreen(
    appearance: Appearance,
    onAppearanceChange: (Appearance) -> Unit,
    onOpenHome: () -> Unit,
    transportMode: TransportMode = TransportMode.AUTO,
    onTransportModeChange: (TransportMode) -> Unit = {},
    pairedDevices: Map<String, PairedDevice> = emptyMap(),
    onUnpair: ((String) -> Unit)? = null,
    clipboardSendEnabled: Boolean = false,
    onClipboardSendEnabledChange: (Boolean) -> Unit = {},
    clipboardReceiveEnabled: Boolean = false,
    onClipboardReceiveEnabledChange: (Boolean) -> Unit = {},
    onSendClipboardNow: (() -> Unit)? = null,
    onOpenPrivacyPolicy: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    val updateState by UpdateChecker.state.collectAsState()
    val context = LocalContext.current
    ScreenScaffold(
        title = stringResource(R.string.settings_title),
        bottomBar = {
            MirroringBottomBar(
                selected = TopLevelTab.Settings,
                onSelect = { tab ->
                    if (tab == TopLevelTab.Home) {
                        onOpenHome()
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = Tokens.ScreenPadding, vertical = 8.dp),
        ) {
            Text(
                text = stringResource(R.string.settings_appearance_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.text,
            )
            Spacer(Modifier.height(12.dp))
            AppearanceSelector(
                appearance = appearance,
                onAppearanceChange = onAppearanceChange,
            )
            Spacer(Modifier.height(24.dp))
            Text(
                text = "Connection mode",
                style = MaterialTheme.typography.titleMedium,
                color = palette.text,
            )
            Spacer(Modifier.height(12.dp))
            TransportModeSelector(
                transportMode = transportMode,
                onTransportModeChange = onTransportModeChange,
            )
            Spacer(Modifier.height(24.dp))
            Text(
                text = stringResource(R.string.settings_clipboard_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.text,
            )
            Spacer(Modifier.height(12.dp))
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(Tokens.Radius),
                color = palette.surface,
                border = BorderStroke(1.dp, palette.outline),
            ) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { onClipboardSendEnabledChange(!clipboardSendEnabled) },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(
                            checked = clipboardSendEnabled,
                            onCheckedChange = { onClipboardSendEnabledChange(it) },
                        )
                        Column {
                            Text(
                                text = stringResource(R.string.settings_clipboard_label),
                                style = MaterialTheme.typography.bodyLarge,
                                color = palette.text,
                            )
                            Text(
                                text = stringResource(R.string.settings_clipboard_note),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textSecondary,
                            )
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { onClipboardReceiveEnabledChange(!clipboardReceiveEnabled) },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(
                            checked = clipboardReceiveEnabled,
                            onCheckedChange = { onClipboardReceiveEnabledChange(it) },
                        )
                        Column {
                            Text(
                                text = stringResource(R.string.settings_clipboard_receive_label),
                                style = MaterialTheme.typography.bodyLarge,
                                color = palette.text,
                            )
                            Text(
                                text = stringResource(R.string.settings_clipboard_receive_note),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textSecondary,
                            )
                        }
                    }
                    if (onSendClipboardNow != null) {
                        Spacer(Modifier.height(12.dp))
                        Button(
                            onClick = { onSendClipboardNow() },
                            enabled = clipboardSendEnabled,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(text = stringResource(R.string.settings_clipboard_send_now))
                        }
                    }
                }
            }
            if (!AppVariant.isDev) {
                Spacer(Modifier.height(24.dp))
                Text(
                    text = stringResource(R.string.settings_updates_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.text,
                )
                Spacer(Modifier.height(12.dp))
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(Tokens.Radius),
                    color = palette.surface,
                    border = BorderStroke(1.dp, palette.outline),
                ) {
                    Column(modifier = Modifier.padding(16.dp)) {
                        Text(
                            text = stringResource(R.string.settings_update_frequency_title),
                            style = MaterialTheme.typography.bodyLarge,
                            color = palette.text,
                        )
                        Spacer(Modifier.height(4.dp))
                        UpdateCheckFrequency.entries.forEach { option ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .selectable(
                                        selected = updateState.frequency == option,
                                        role = Role.RadioButton,
                                        onClick = { UpdateChecker.setFrequency(context, option) },
                                    )
                                    .padding(vertical = 2.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                RadioButton(
                                    selected = updateState.frequency == option,
                                    onClick = null,
                                )
                                Text(
                                    text = stringResource(updateFrequencyLabelRes(option)),
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = palette.text,
                                )
                            }
                        }
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = stringResource(updateFrequencyDetailRes(updateState.frequency)),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textSecondary,
                        )
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
            Text(
                text = stringResource(R.string.settings_about_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.text,
            )
            Spacer(Modifier.height(12.dp))
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(Tokens.Radius),
                color = palette.surface,
                border = BorderStroke(1.dp, palette.outline),
            ) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Text(
                        text = stringResource(R.string.app_name),
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.text,
                    )
                    Spacer(Modifier.height(4.dp))
                    Text(
                        text = stringResource(
                            R.string.settings_about_version,
                            BuildConfig.VERSION_NAME,
                            BuildConfig.VERSION_CODE,
                        ),
                        style = MaterialTheme.typography.bodyLarge,
                        color = palette.textSecondary,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = stringResource(R.string.settings_about_note),
                        style = MaterialTheme.typography.bodyLarge,
                        color = palette.textSecondary,
                    )
                    Spacer(Modifier.height(12.dp))
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onOpenPrivacyPolicy?.invoke() },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.Filled.ExitToApp,
                            contentDescription = stringResource(R.string.settings_privacy_policy),
                        )
                        Text(
                            text = stringResource(R.string.settings_privacy_policy),
                            style = MaterialTheme.typography.bodyLarge,
                            color = palette.text,
                        )
                    }
                    if (!AppVariant.isDev) {
                        val latestVersion = updateState.latestVersion
                        if (updateState.isUpdateAvailable && latestVersion != null) {
                            Spacer(Modifier.height(12.dp))
                            Text(
                                text = stringResource(
                                    R.string.settings_update_available_version,
                                    latestVersion,
                                ),
                                style = MaterialTheme.typography.bodyLarge,
                                color = palette.text,
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        Button(
                            onClick = {
                                UpdateChecker.checkForUpdates(context)
                            },
                            enabled = !updateState.isChecking,
                        ) {
                            Text(
                                text = stringResource(
                                    if (updateState.isChecking) R.string.settings_checking_for_updates
                                    else R.string.settings_check_for_updates
                                )
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
            Text(
                text = stringResource(R.string.settings_paired_devices_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.text,
            )
            Spacer(Modifier.height(12.dp))
            if (pairedDevices.isEmpty()) {
                Text(
                    text = stringResource(R.string.settings_paired_devices_none),
                    style = MaterialTheme.typography.bodyLarge,
                    color = palette.textSecondary,
                )
                Text(
                    text = stringResource(R.string.settings_paired_devices_subtitle),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textSecondary,
                )
            } else {
                Column(modifier = Modifier.fillMaxWidth()) {
                    pairedDevices.entries.forEach { (id, device) ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Column {
                                Text(
                                    text = device.name,
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = palette.text,
                                )
                                Text(
                                    text = "macos • ${id.take(8)}…",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.textSecondary,
                                )
                            }
                            Spacer(modifier = Modifier.weight(1f))
                            if (onUnpair != null) {
                                Button(
                                    onClick = { onUnpair(id) },
                                    modifier = Modifier.padding(horizontal = 4.dp),
                                ) {
                                    Text(text = stringResource(R.string.settings_forget))
                                }
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
        }
    }
}

private fun updateFrequencyLabelRes(frequency: UpdateCheckFrequency): Int = when (frequency) {
    UpdateCheckFrequency.AT_LAUNCH -> R.string.settings_update_frequency_at_launch
    UpdateCheckFrequency.DAILY -> R.string.settings_update_frequency_daily
    UpdateCheckFrequency.WEEKLY -> R.string.settings_update_frequency_weekly
    UpdateCheckFrequency.MONTHLY -> R.string.settings_update_frequency_monthly
    UpdateCheckFrequency.SILENT -> R.string.settings_update_frequency_silent
    UpdateCheckFrequency.NEVER -> R.string.settings_update_frequency_never
}

private fun updateFrequencyDetailRes(frequency: UpdateCheckFrequency): Int = when (frequency) {
    UpdateCheckFrequency.AT_LAUNCH -> R.string.settings_update_frequency_at_launch_detail
    UpdateCheckFrequency.DAILY -> R.string.settings_update_frequency_daily_detail
    UpdateCheckFrequency.WEEKLY -> R.string.settings_update_frequency_weekly_detail
    UpdateCheckFrequency.MONTHLY -> R.string.settings_update_frequency_monthly_detail
    UpdateCheckFrequency.SILENT -> R.string.settings_update_frequency_silent_detail
    UpdateCheckFrequency.NEVER -> R.string.settings_update_frequency_never_detail
}

@Composable
private fun TransportModeSelector(
    transportMode: TransportMode,
    onTransportModeChange: (TransportMode) -> Unit,
) {
    val palette = LocalPalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Tokens.Radius))
            .border(1.dp, palette.outline, RoundedCornerShape(Tokens.Radius))
            .background(palette.surface),
    ) {
        TransportMode.entries.forEach { option ->
            val selected = option == transportMode
            val label = when (option) {
                TransportMode.AUTO -> "Auto"
                TransportMode.USB -> "USB only"
                TransportMode.WIFI -> "Wi-Fi only"
            }
            Box(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = Tokens.TouchTarget)
                    .background(if (selected) palette.accent else Color.Transparent)
                    .selectable(
                        selected = selected,
                        role = Role.RadioButton,
                        onClick = { onTransportModeChange(option) },
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (selected) palette.onAccent else palette.text,
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 12.dp),
                )
            }
        }
    }
}

@Composable
private fun AppearanceSelector(
    appearance: Appearance,
    onAppearanceChange: (Appearance) -> Unit,
) {
    val palette = LocalPalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Tokens.Radius))
            .border(1.dp, palette.outline, RoundedCornerShape(Tokens.Radius))
            .background(palette.surface),
    ) {
        Appearance.entries.forEach { option ->
            val selected = option == appearance
            val label = stringResource(
                when (option) {
                    Appearance.System -> R.string.settings_appearance_system
                    Appearance.Dark -> R.string.settings_appearance_dark
                    Appearance.Light -> R.string.settings_appearance_light
                },
            )
            Box(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = Tokens.TouchTarget)
                    .background(if (selected) palette.accent else Color.Transparent)
                    .selectable(
                        selected = selected,
                        role = Role.RadioButton,
                        onClick = { onAppearanceChange(option) },
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (selected) palette.onAccent else palette.text,
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 12.dp),
                )
            }
        }
    }
}

@Composable
private fun SettingsPreview(appearance: Appearance, dark: Boolean) {
    MirroringTheme(darkTheme = dark) {
        SettingsScreen(
            appearance = appearance,
            onAppearanceChange = {},
            onOpenHome = {},
        )
    }
}

@Preview(name = "Settings - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun SettingsDarkPreview() = SettingsPreview(Appearance.Dark, dark = true)

@Preview(name = "Settings - Light", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun SettingsLightPreview() = SettingsPreview(Appearance.Light, dark = false)
