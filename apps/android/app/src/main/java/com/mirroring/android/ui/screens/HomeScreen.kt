package com.mirroring.android.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Phone
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.mirroring.android.R
import com.mirroring.android.ui.components.DeviceCard
import com.mirroring.android.ui.components.LoadingMessage
import com.mirroring.android.ui.components.MirroringBottomBar
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.components.StatusTone
import com.mirroring.android.ui.components.TopLevelTab
import com.mirroring.android.ui.state.DeviceStatus
import com.mirroring.android.ui.state.DeviceSummary
import com.mirroring.android.ui.state.HomeUiState
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.MirroringTheme
import com.mirroring.android.ui.theme.Tokens
import com.mirroring.android.screen.session.ShareSession

@Composable
fun HomeScreen(
    state: HomeUiState,
    onPair: () -> Unit,
    onStartSharing: (DeviceSummary) -> Unit,
    onStopSharing: (DeviceSummary) -> Unit = {},
    onOpenMirroringStatus: () -> Unit,
    onOpenSettings: () -> Unit,
    onRetry: () -> Unit,
    activeSharingDeviceId: String? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    ScreenScaffold(
        title = stringResource(R.string.app_name),
        actions = {
            IconButton(onClick = onOpenMirroringStatus) {
                Icon(
                    imageVector = Icons.Filled.PlayArrow,
                    contentDescription = stringResource(R.string.top_bar_mirroring_status),
                    tint = palette.text,
                )
            }
        },
        bottomBar = {
            MirroringBottomBar(
                selected = TopLevelTab.Home,
                onSelect = { tab ->
                    if (tab == TopLevelTab.Settings) {
                        onOpenSettings()
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = modifier
                .fillMaxSize()
                .padding(padding)
                .padding(horizontal = Tokens.ScreenPadding),
        ) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = stringResource(R.string.home_title),
                style = MaterialTheme.typography.titleLarge,
                color = palette.text,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = stringResource(R.string.home_subtitle),
                style = MaterialTheme.typography.bodyLarge,
                color = palette.textSecondary,
            )
            Spacer(Modifier.height(16.dp))
            Box(
                modifier = Modifier.fillMaxWidth().weight(1f),
                contentAlignment = Alignment.Center,
            ) {
                when (state) {
                    HomeUiState.Empty -> StateMessage(
                        icon = Icons.Filled.Phone,
                        title = stringResource(R.string.home_empty_title),
                        body = stringResource(R.string.home_empty_body),
                        primaryLabel = stringResource(R.string.home_empty_action),
                        onPrimary = onPair,
                        modifier = Modifier.widthIn(max = 360.dp),
                    )

                    HomeUiState.Loading -> LoadingMessage(
                        title = stringResource(R.string.home_loading_title),
                        body = stringResource(R.string.home_loading_body),
                        modifier = Modifier.widthIn(max = 360.dp),
                    )

                    HomeUiState.Error -> StateMessage(
                        icon = Icons.Filled.Warning,
                        iconTint = palette.error,
                        title = stringResource(R.string.home_error_title),
                        body = stringResource(R.string.home_error_body),
                        primaryLabel = stringResource(R.string.common_try_again),
                        onPrimary = onRetry,
                        modifier = Modifier.widthIn(max = 360.dp),
                    )

                    is HomeUiState.Connected -> ConnectedDevices(
                        devices = state.devices,
                        onStartSharing = onStartSharing,
                        onStopSharing = onStopSharing,
                        activeSharingDeviceId = activeSharingDeviceId,
                    )
                }
            }
        }
    }
}

@Composable
private fun ConnectedDevices(
    devices: List<DeviceSummary>,
    onStartSharing: (DeviceSummary) -> Unit,
    onStopSharing: (DeviceSummary) -> Unit = {},
    activeSharingDeviceId: String? = null,
) {
    val palette = LocalPalette.current
    if (devices.isEmpty()) {
        StateMessage(
            icon = Icons.Filled.Phone,
            title = stringResource(R.string.home_empty_title),
            body = stringResource(R.string.home_empty_body),
                        primaryLabel = stringResource(R.string.home_empty_action),
                        onPrimary = {},
                        phase = "Phase 1",
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                    return
    }
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        devices.forEach { device ->
            val isSharing = activeSharingDeviceId != null && activeSharingDeviceId == device.id && ShareSession.isSharing()
            val connected = device.transports.isNotEmpty()
            val statusLabel = when {
                isSharing -> stringResource(R.string.status_sharing)
                connected -> stringResource(R.string.status_connected)
                device.status == DeviceStatus.Online -> stringResource(R.string.status_online)
                device.status == DeviceStatus.Connected -> stringResource(R.string.status_connected)
                device.status == DeviceStatus.Offline -> stringResource(R.string.status_offline)
                else -> stringResource(R.string.status_paired)
            }
            val tone = when {
                isSharing || connected -> StatusTone.Success
                device.status == DeviceStatus.Offline || device.status == DeviceStatus.Paired -> StatusTone.Neutral
                else -> StatusTone.Success
            }
            DeviceCard(
                name = device.name,
                meta = stringResource(R.string.home_device_meta),
                statusLabel = statusLabel,
                statusTone = tone,
                transports = device.transports,
                actionLabel = stringResource(R.string.home_device_action),
                onAction = {
                    if (isSharing) {
                        onStopSharing(device)
                    } else {
                        onStartSharing(device)
                    }
                },
                isSharing = isSharing,
                modifier = Modifier.fillMaxWidth(),
            )
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = stringResource(R.string.home_subtitle),
            style = MaterialTheme.typography.bodySmall,
            color = palette.textSecondary,
        )
    }
}

private val previewDevices = listOf(
    DeviceSummary(
        id = "mac-1",
        name = "Example Mac",
        status = DeviceStatus.Paired,
        transports = listOf("Wi-Fi"),
    ),
    DeviceSummary(id = "mac-2", name = "Work Mac", status = DeviceStatus.Paired),
)

@Composable
private fun HomePreview(state: HomeUiState, dark: Boolean = true) {
    MirroringTheme(darkTheme = dark) {
        HomeScreen(
            state = state,
            onPair = {},
            onStartSharing = {},
            onOpenMirroringStatus = {},
            onOpenSettings = {},
            onRetry = {},
        )
    }
}

@Preview(name = "Home - Empty - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun HomeEmptyDarkPreview() = HomePreview(HomeUiState.Empty)

@Preview(name = "Home - Loading - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun HomeLoadingDarkPreview() = HomePreview(HomeUiState.Loading)

@Preview(name = "Home - Error - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun HomeErrorDarkPreview() = HomePreview(HomeUiState.Error)

@Preview(name = "Home - Connected - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun HomeConnectedDarkPreview() = HomePreview(HomeUiState.Connected(previewDevices))

@Preview(name = "Home - Connected - Light", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun HomeConnectedLightPreview() = HomePreview(HomeUiState.Connected(previewDevices), dark = false)
