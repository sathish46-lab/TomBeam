package com.mirroring.android.ui.screens

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.mirroring.android.R
import com.mirroring.android.domain.PairingViewModel
import com.mirroring.android.screen.ShareService
import com.mirroring.android.ui.components.LoadingMessage
import com.mirroring.android.ui.components.PrimaryButton
import com.mirroring.android.ui.components.SecondaryButton
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.components.StatusBadge
import com.mirroring.android.ui.components.StatusTone
import com.mirroring.android.ui.components.VideoSurface
import com.mirroring.android.ui.state.DebugStats
import com.mirroring.android.ui.state.MirroringErrorKind
import com.mirroring.android.ui.state.MirroringMode
import com.mirroring.android.ui.state.MirroringUiState
import com.mirroring.android.ui.state.PairedShareInfo
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.MirroringTheme
import com.mirroring.android.ui.theme.Tokens

@Composable
fun MirroringScreen(
    state: MirroringUiState,
    onBack: () -> Unit,
    onGoHome: () -> Unit,
    onRetry: () -> Unit,
    onStop: () -> Unit,
    modifier: Modifier = Modifier,
    sharingDevice: PairedShareInfo? = null,
    pairViewModel: PairingViewModel? = null,
) {
    val context = LocalContext.current
    val palette = LocalPalette.current

    var isSharing by remember { mutableStateOf(false) }

    val captureLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            result.data?.let { data ->
                val serviceIntent = Intent(context, ShareService::class.java).apply {
                    action = ShareService.ACTION_START
                    putExtra(ShareService.EXTRA_RESULT_CODE, result.resultCode)
                    putExtra(ShareService.EXTRA_RESULT_DATA, data)
                    putExtra(ShareService.EXTRA_PINNED_FINGERPRINT, sharingDevice?.fingerprint ?: "")
                    putExtra(ShareService.EXTRA_HOST, sharingDevice?.host ?: "")
                    putExtra(ShareService.EXTRA_PORT, sharingDevice?.port ?: 0)
                    putExtra(ShareService.EXTRA_MAC_DEVICE_ID, sharingDevice?.macDeviceId ?: "")
                    putExtra(ShareService.EXTRA_MY_DEVICE_ID, pairViewModel?.getMyDeviceId() ?: "")
                    putExtra(ShareService.EXTRA_MY_DEVICE_NAME, pairViewModel?.getMyDeviceName() ?: "")
                }
                context.startForegroundService(serviceIntent)
                isSharing = true
            }
        }
    }

    fun startSharing() {
        val device = sharingDevice ?: return
        val mgr = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as android.media.projection.MediaProjectionManager
        val intent = mgr.createScreenCaptureIntent()
        captureLauncher.launch(intent)
    }

    fun stopSharing() {
        val serviceIntent = Intent(context, ShareService::class.java).apply {
            action = ShareService.ACTION_STOP
        }
        context.stopService(serviceIntent)
        isSharing = false
    }

    ScreenScaffold(
        title = stringResource(R.string.mirroring_title),
        onBack = onBack,
    ) { padding ->
        val contentModifier = modifier
            .fillMaxSize()
            .padding(padding)
            .padding(horizontal = Tokens.ScreenPadding)
        when (state) {
            is MirroringUiState.Empty -> Box(
                modifier = contentModifier,
                contentAlignment = Alignment.Center,
            ) {
                when (state.mode) {
                    MirroringMode.Sharing -> {
                        if (sharingDevice != null) {
                            Column(
                                modifier = Modifier.widthIn(max = 360.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = androidx.compose.foundation.layout.Arrangement.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Filled.Lock,
                                    contentDescription = null,
                                    tint = palette.accent,
                                    modifier = Modifier.size(48.dp),
                                )
                                Spacer(Modifier.height(16.dp))
                                Text(
                                    text = stringResource(R.string.mirroring_sharing_empty_title),
                                    style = MaterialTheme.typography.titleLarge,
                                    color = palette.text,
                                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                                )
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    text = stringResource(R.string.mirroring_sharing_empty_body),
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = palette.textSecondary,
                                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                                )
                                Spacer(Modifier.height(24.dp))
                                PrimaryButton(
                                    text = stringResource(R.string.pair_scan_action),
                                    onClick = { startSharing() },
                                    modifier = Modifier.fillMaxWidth(),
                                )
                                Spacer(Modifier.height(12.dp))
                                OutlinedButton(
                                    onClick = {
                                        val mgr = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as android.media.projection.MediaProjectionManager
                                        val intent = mgr.createScreenCaptureIntent()
                                        captureLauncher.launch(intent)
                                    },
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Text(text = stringResource(R.string.pair_enter_code_action))
                                }
                            }
                        } else {
                            StateMessage(
                                icon = Icons.Filled.Lock,
                                title = stringResource(R.string.mirroring_sharing_empty_title),
                                body = stringResource(R.string.mirroring_sharing_empty_body),
                                primaryLabel = stringResource(R.string.mirroring_sharing_empty_action),
                                onPrimary = onGoHome,
                                modifier = Modifier.widthIn(max = 360.dp),
                            )
                        }
                    }

                    MirroringMode.Viewing -> StateMessage(
                        icon = Icons.Filled.Lock,
                        title = stringResource(R.string.mirroring_viewing_empty_title),
                        body = stringResource(R.string.mirroring_viewing_empty_body),
                        primaryLabel = stringResource(R.string.mirroring_sharing_empty_action),
                        onPrimary = onGoHome,
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                }
            }

            is MirroringUiState.Loading -> Box(
                modifier = contentModifier,
                contentAlignment = Alignment.Center,
            ) {
                when (state.mode) {
                    MirroringMode.Sharing -> LoadingMessage(
                        title = stringResource(R.string.mirroring_sharing_loading_title),
                        body = stringResource(R.string.mirroring_sharing_loading_body),
                        modifier = Modifier.widthIn(max = 360.dp),
                    )

                    MirroringMode.Viewing -> LoadingMessage(
                        title = stringResource(R.string.mirroring_viewing_loading_title, state.peerName),
                        body = stringResource(R.string.mirroring_viewing_loading_body),
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                }
            }

            is MirroringUiState.Error -> Box(
                modifier = contentModifier,
                contentAlignment = Alignment.Center,
            ) {
                val palette = LocalPalette.current
                if (state.mode == MirroringMode.Sharing && state.kind == MirroringErrorKind.ConsentDenied) {
                    StateMessage(
                        icon = Icons.Filled.Lock,
                        iconTint = palette.accent,
                        title = stringResource(R.string.mirroring_sharing_denied_title),
                        body = stringResource(R.string.mirroring_sharing_denied_body),
                        primaryLabel = stringResource(R.string.common_try_again),
                        onPrimary = onRetry,
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                } else {
                    val titleRes: Int
                    val bodyRes: Int
                    if (state.mode == MirroringMode.Sharing) {
                        titleRes = R.string.mirroring_sharing_error_title
                        bodyRes = R.string.mirroring_sharing_error_body
                    } else {
                        titleRes = R.string.mirroring_viewing_error_title
                        bodyRes = R.string.mirroring_viewing_error_body
                    }
                    StateMessage(
                        icon = Icons.Filled.Warning,
                        iconTint = palette.errorText,
                        title = stringResource(titleRes),
                        body = stringResource(bodyRes),
                        primaryLabel = stringResource(R.string.common_try_again),
                        onPrimary = onRetry,
                        phase = "Phase 2/3",
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                }
            }

            is MirroringUiState.Connected -> when (state.mode) {
                MirroringMode.Sharing -> SharingConnectedContent(
                    peerName = state.peerName,
                    isSharing = isSharing,
                    onStartSharing = {
                        val mgr = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as android.media.projection.MediaProjectionManager
                        val intent = mgr.createScreenCaptureIntent()
                        captureLauncher.launch(intent)
                    },
                    onStopSharing = ::stopSharing,
                    modifier = contentModifier,
                )

                MirroringMode.Viewing -> ViewingConnectedContent(
                    state = state,
                    onStop = onStop,
                    modifier = contentModifier,
                )
            }
        }
    }
}

@Composable
private fun SharingConnectedContent(
    peerName: String,
    isSharing: Boolean,
    onStartSharing: () -> Unit,
    onStopSharing: () -> Unit,
    modifier: Modifier,
) {
    val palette = LocalPalette.current
    Column(modifier = modifier) {
        Spacer(Modifier.height(16.dp))
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(Tokens.Radius),
            color = palette.surface,
            border = BorderStroke(1.dp, palette.outline),
        ) {
            Column(modifier = Modifier.padding(16.dp)) {
                StatusBadge(
                    label = if (isSharing) stringResource(R.string.mirroring_sharing_badge) else stringResource(R.string.mirroring_sharing_badge),
                    tone = StatusTone.Success,
                )
                Spacer(Modifier.height(12.dp))
                Text(
                    text = stringResource(R.string.mirroring_sharing_title, peerName),
                    style = MaterialTheme.typography.titleLarge,
                    color = palette.text,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    text = stringResource(R.string.mirroring_sharing_body),
                    style = MaterialTheme.typography.bodyLarge,
                    color = palette.textSecondary,
                )
            }
        }
        Spacer(Modifier.height(16.dp))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(Tokens.Radius))
                .background(palette.surfaceRaised)
                .padding(12.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Icon(
                imageVector = Icons.Filled.Lock,
                contentDescription = null,
                tint = palette.accent,
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.size(8.dp))
            Text(
                text = stringResource(R.string.mirroring_privacy_note),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        Spacer(Modifier.weight(1f))
        if (isSharing) {
            PrimaryButton(
                text = stringResource(R.string.mirroring_stop_sharing),
                onClick = onStopSharing,
                modifier = Modifier.fillMaxWidth(),
            )
        } else {
            PrimaryButton(
                text = stringResource(R.string.pair_scan_action),
                onClick = onStartSharing,
                modifier = Modifier.fillMaxWidth(),
            )
        }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun ViewingConnectedContent(
    state: MirroringUiState.Connected,
    onStop: () -> Unit,
    modifier: Modifier,
) {
    Column(modifier = modifier) {
        Spacer(Modifier.height(16.dp))
        Box(
            modifier = Modifier.fillMaxWidth(),
            contentAlignment = Alignment.Center,
        ) {
            VideoSurface(
                aspectRatio = state.videoAspectRatio ?: (16f / 9f),
                label = stringResource(R.string.mirroring_viewing_label, state.peerName),
                stats = state.stats,
                modifier = Modifier.widthIn(max = 520.dp),
            )
        }
        Spacer(Modifier.weight(1f))
        PrimaryButton(
            text = stringResource(R.string.mirroring_viewing_stop),
            onClick = onStop,
            modifier = Modifier.fillMaxWidth(),
            phase = "Phase 2/3",
        )
        Spacer(Modifier.height(16.dp))
    }
}

private val previewStats = DebugStats(fps = 30, bitrateMbps = 6.0, rttMs = 12)

@Composable
private fun MirroringPreview(state: MirroringUiState, dark: Boolean = true) {
    MirroringTheme(darkTheme = dark) {
        MirroringScreen(
            state = state,
            onBack = {},
            onGoHome = {},
            onRetry = {},
            onStop = {},
        )
    }
}

@Preview(name = "Mirroring Sharing - Connected - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringSharingConnectedDarkPreview() = MirroringPreview(
    MirroringUiState.Connected(mode = MirroringMode.Sharing, peerName = "Example Mac"),
)

@Preview(name = "Mirroring Sharing - Empty - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringSharingEmptyDarkPreview() = MirroringPreview(
    MirroringUiState.Empty(MirroringMode.Sharing),
)

@Preview(name = "Mirroring Sharing - Loading - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringSharingLoadingDarkPreview() = MirroringPreview(
    MirroringUiState.Loading(MirroringMode.Sharing, "Example Mac"),
)

@Preview(name = "Mirroring Sharing - Error - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringSharingErrorDarkPreview() = MirroringPreview(
    MirroringUiState.Error(MirroringMode.Sharing, MirroringErrorKind.ConnectionFailed),
)

@Preview(name = "Mirroring Viewing - Connected - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringViewingConnectedDarkPreview() = MirroringPreview(
    MirroringUiState.Connected(
        mode = MirroringMode.Viewing,
        peerName = "Example Mac",
        stats = previewStats,
        videoAspectRatio = 16f / 10f,
    ),
)

@Preview(name = "Mirroring Viewing - Connected - Light", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringViewingConnectedLightPreview() = MirroringPreview(
    MirroringUiState.Connected(
        mode = MirroringMode.Viewing,
        peerName = "Example Mac",
        stats = previewStats,
        videoAspectRatio = 16f / 10f,
    ),
    dark = false,
)

@Preview(name = "Mirroring Viewing - Empty - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringViewingEmptyDarkPreview() = MirroringPreview(
    MirroringUiState.Empty(MirroringMode.Viewing),
)

@Preview(name = "Mirroring Viewing - Loading - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringViewingLoadingDarkPreview() = MirroringPreview(
    MirroringUiState.Loading(MirroringMode.Viewing, "Example Mac"),
)

@Preview(name = "Mirroring Viewing - Error - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun MirroringViewingErrorDarkPreview() = MirroringPreview(
    MirroringUiState.Error(MirroringMode.Viewing, MirroringErrorKind.ConnectionFailed),
)