package com.mirroring.android.ui.screens

import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.mirroring.android.R
import com.mirroring.android.BuildConfig
import com.mirroring.android.domain.CheckCode
import com.mirroring.android.ui.components.LoadingMessage
import com.mirroring.android.ui.components.PrimaryButton
import com.mirroring.android.ui.components.SecondaryButton
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.state.PairErrorKind
import com.mirroring.android.ui.state.PairUiState
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.MirroringTheme
import com.mirroring.android.ui.theme.Tokens

@Composable
fun PairScreen(
    state: PairUiState,
    onBack: () -> Unit,
    onPrimaryAction: () -> Unit,
    onEnterCode: () -> Unit,
    onDone: () -> Unit,
    onConfirmFingerprint: () -> Unit = {},
    onCancelFingerprint: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    ScreenScaffold(
        title = stringResource(R.string.pair_title),
        onBack = onBack,
    ) { padding ->
        Box(
            modifier = modifier
                .fillMaxSize()
                .padding(padding)
                .padding(horizontal = Tokens.ScreenPadding),
            contentAlignment = Alignment.Center,
        ) {
            when (state) {
                PairUiState.Empty -> PairEmptyContent(
                    onScan = onPrimaryAction,
                    onEnterCode = onEnterCode,
                    modifier = Modifier.widthIn(max = 400.dp),
                )

                PairUiState.Loading -> LoadingMessage(
                    title = stringResource(R.string.pair_loading_title),
                    body = stringResource(R.string.pair_loading_body),
                    modifier = Modifier.widthIn(max = 360.dp),
                )

                is PairUiState.Error -> {
                    val copy = errorCopy(state.kind)
                    val icon = if (state.kind == PairErrorKind.CameraDenied) {
                        Icons.Filled.Lock
                    } else {
                        Icons.Filled.Warning
                    }
                    StateMessage(
                        icon = icon,
                        iconTint = palette.errorText,
                        title = stringResource(copy.title),
                        body = stringResource(copy.body),
                        primaryLabel = stringResource(copy.action),
                        onPrimary = onPrimaryAction,
                        modifier = Modifier.widthIn(max = 360.dp),
                    )
                }

                is PairUiState.Connected -> PairConnectedContent(
                    macName = state.macName,
                    checkCode = state.checkCode,
                    onDone = onDone,
                    modifier = Modifier.widthIn(max = 360.dp),
                )

                is PairUiState.VerifyingFingerprint -> PairFingerprintConfirmContent(
                    observedFingerprint = state.observedFingerprint,
                    onConfirm = onConfirmFingerprint,
                    onCancel = onCancelFingerprint,
                    modifier = Modifier.widthIn(max = 360.dp),
                )
            }
        }
    }
}

@Composable
private fun PairEmptyContent(
    onScan: () -> Unit,
    onEnterCode: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    Column(
        modifier = modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = stringResource(R.string.pair_subtitle),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(Tokens.Radius),
            color = palette.surface,
            border = BorderStroke(1.dp, palette.outline),
        ) {
            Column(
                modifier = Modifier.padding(20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    modifier = Modifier
                        .size(220.dp)
                        .clip(RoundedCornerShape(Tokens.Radius))
                        .background(palette.surfaceRaised)
                        .border(1.dp, palette.outline, RoundedCornerShape(Tokens.Radius))
                        .padding(20.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(
                            imageVector = Icons.Filled.Search,
                            contentDescription = null,
                            tint = palette.accent,
                            modifier = Modifier.size(36.dp),
                        )
                        Spacer(Modifier.height(12.dp))
                        Text(
                            text = stringResource(R.string.pair_scan_frame),
                            style = MaterialTheme.typography.bodyLarge,
                            color = palette.textSecondary,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text(
                    text = stringResource(R.string.pair_scan_caption),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textSecondary,
                    textAlign = TextAlign.Center,
                )
            }
        }
        Spacer(Modifier.height(24.dp))
        PrimaryButton(
            text = stringResource(R.string.pair_scan_action),
            onClick = onScan,
            modifier = Modifier.fillMaxWidth(),
        )
        if (BuildConfig.MIRRORING_ALLOW_MANUAL_PAIRING) {
            Spacer(Modifier.height(12.dp))
            SecondaryButton(
                text = stringResource(R.string.pair_enter_code_action),
                onClick = onEnterCode,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun PairConnectedContent(
    macName: String,
    checkCode: String,
    onDone: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    Column(
        modifier = modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
            Icon(
                imageVector = Icons.Filled.CheckCircle,
                contentDescription = null,
                tint = palette.success,
                modifier = Modifier.size(48.dp),
            )
        Spacer(Modifier.height(16.dp))
        Text(
            text = stringResource(R.string.pair_connected_title, macName),
            style = MaterialTheme.typography.titleLarge,
            color = palette.text,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = stringResource(R.string.pair_connected_body),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = stringResource(R.string.check_code_label),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = checkCode,
                style = MaterialTheme.typography.bodyLarge,
                color = palette.text,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = stringResource(R.string.check_code_example),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        Spacer(Modifier.height(24.dp))
        PrimaryButton(
            text = stringResource(R.string.common_done),
            onClick = onDone,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun PairFingerprintConfirmContent(
    observedFingerprint: String,
    onConfirm: () -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    Column(
        modifier = modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(
            imageVector = Icons.Filled.Lock,
            contentDescription = null,
            tint = palette.accent,
            modifier = Modifier.size(48.dp),
        )
        Spacer(Modifier.height(16.dp))
        Text(
            text = stringResource(R.string.pair_verify_fingerprint_title),
            style = MaterialTheme.typography.titleLarge,
            color = palette.text,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = stringResource(R.string.pair_verify_fingerprint_body),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = stringResource(R.string.pair_fingerprint_label),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = observedFingerprint,
                style = MaterialTheme.typography.bodyLarge,
                color = palette.text,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = stringResource(R.string.pair_fingerprint_example),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        Spacer(Modifier.height(24.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = androidx.compose.foundation.layout.Arrangement.SpaceBetween,
        ) {
            SecondaryButton(
                text = stringResource(R.string.common_cancel),
                onClick = onCancel,
                modifier = Modifier.widthIn(max = 160.dp),
            )
            PrimaryButton(
                text = stringResource(R.string.common_confirm),
                onClick = onConfirm,
                modifier = Modifier.widthIn(max = 160.dp),
            )
        }
    }
}

private data class ErrorCopy(
    @param:StringRes val title: Int,
    @param:StringRes val body: Int,
    @param:StringRes val action: Int,
)

private fun errorCopy(kind: PairErrorKind): ErrorCopy = when (kind) {
    PairErrorKind.CameraDenied -> ErrorCopy(
        title = R.string.pair_error_camera_title,
        body = R.string.pair_error_camera_body,
        action = R.string.pair_error_camera_action,
    )

    PairErrorKind.ExpiredCode -> ErrorCopy(
        title = R.string.pair_error_expired_title,
        body = R.string.pair_error_expired_body,
        action = R.string.pair_error_expired_action,
    )

    PairErrorKind.InvalidCode -> ErrorCopy(
        title = R.string.pair_error_invalid_title,
        body = R.string.pair_error_invalid_body,
        action = R.string.pair_error_invalid_action,
    )

    PairErrorKind.Locked -> ErrorCopy(
        title = R.string.pair_error_locked_title,
        body = R.string.pair_error_locked_body,
        action = R.string.pair_error_locked_action,
    )

    PairErrorKind.IdentityChanged -> ErrorCopy(
        title = R.string.pair_error_identity_changed_title,
        body = R.string.pair_error_identity_changed_body,
        action = R.string.pair_error_identity_changed_action,
    )

    PairErrorKind.Failed -> ErrorCopy(
        title = R.string.pair_error_failed_title,
        body = R.string.pair_error_failed_body,
        action = R.string.pair_error_failed_action,
    )
}

@Composable
private fun PairPreview(state: PairUiState, dark: Boolean = true) {
    MirroringTheme(darkTheme = dark) {
        PairScreen(
            state = state,
            onBack = {},
            onPrimaryAction = {},
            onEnterCode = {},
            onDone = {},
        )
    }
}

@Preview(name = "Pair - Empty - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun PairEmptyDarkPreview() = PairPreview(PairUiState.Empty)

@Preview(name = "Pair - Loading - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun PairLoadingDarkPreview() = PairPreview(PairUiState.Loading)

@Preview(name = "Pair - Error - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun PairErrorDarkPreview() = PairPreview(PairUiState.Error(PairErrorKind.InvalidCode))

@Preview(name = "Pair - Connected - Dark", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun PairConnectedDarkPreview() = PairPreview(PairUiState.Connected("Example Mac", "547-816-008"))

@Preview(name = "Pair - Empty - Light", showBackground = true, widthDp = 390, heightDp = 844)
@Composable
private fun PairEmptyLightPreview() = PairPreview(PairUiState.Empty, dark = false)
