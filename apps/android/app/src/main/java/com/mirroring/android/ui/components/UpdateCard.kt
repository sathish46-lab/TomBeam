package com.mirroring.android.ui.components

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.mirroring.android.R
import com.mirroring.android.UpdateCard
import com.mirroring.android.UpdateCardPhase
import com.mirroring.android.UpdateErrorKind
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.Tokens
import kotlin.math.roundToInt

@Composable
fun UpdateCardDialog(
    card: UpdateCard,
    onClose: () -> Unit,
    onUpdate: () -> Unit,
    onChangelog: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val allowsClose = card.phase != UpdateCardPhase.CHECKING &&
        card.phase != UpdateCardPhase.DOWNLOADING &&
        card.phase != UpdateCardPhase.VERIFYING &&
        card.phase != UpdateCardPhase.INSTALLING
    BackHandler(enabled = allowsClose, onBack = onClose)

    val palette = LocalPalette.current
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.64f))
            .padding(horizontal = 24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            modifier = Modifier.fillMaxWidth().widthIn(max = 420.dp),
            shape = RoundedCornerShape(Tokens.Radius),
            color = palette.surface,
            contentColor = palette.text,
            border = BorderStroke(1.dp, palette.outline),
        ) {
            Column(
                modifier = Modifier.padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    modifier = Modifier
                        .size(64.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color(0xFF0B0D12)),
                    contentAlignment = Alignment.Center,
                ) {
                    Image(
                        painter = painterResource(R.drawable.ic_launcher_foreground),
                        contentDescription = null,
                        modifier = Modifier.fillMaxSize(0.78f),
                    )
                }
                Spacer(Modifier.height(16.dp))
                Text(
                    text = title(card),
                    style = MaterialTheme.typography.titleLarge,
                    color = palette.text,
                    textAlign = TextAlign.Center,
                )
                Spacer(Modifier.height(12.dp))
                Detail(card = card)
                if (card.phase != UpdateCardPhase.CHECKING &&
                    card.phase != UpdateCardPhase.DOWNLOADING &&
                    card.phase != UpdateCardPhase.VERIFYING &&
                    card.phase != UpdateCardPhase.INSTALLING
                ) {
                    Spacer(Modifier.height(24.dp))
                    Actions(
                        card = card,
                        onClose = onClose,
                        onUpdate = onUpdate,
                        onChangelog = onChangelog,
                        onOpenSettings = onOpenSettings,
                    )
                }
            }
        }
    }
}

@Composable
private fun title(card: UpdateCard): String = when (card.phase) {
    UpdateCardPhase.CHECKING -> stringResource(R.string.update_checking_title)
    UpdateCardPhase.UPDATE_AVAILABLE -> stringResource(R.string.update_available_title)
    UpdateCardPhase.UP_TO_DATE -> stringResource(R.string.update_up_to_date_title)
    UpdateCardPhase.ERROR -> when (card.error) {
        UpdateErrorKind.CHECK_FAILED -> stringResource(R.string.update_error_check_title)
        UpdateErrorKind.DOWNLOAD_FAILED -> stringResource(R.string.update_error_download_title)
        UpdateErrorKind.VERIFY_FAILED, UpdateErrorKind.MISSING_ASSET ->
            stringResource(R.string.update_error_verify_title)
        UpdateErrorKind.INSTALL_FAILED -> stringResource(R.string.update_error_install_title)
        null -> stringResource(R.string.update_error_check_title)
    }
    UpdateCardPhase.DOWNLOADING -> stringResource(R.string.update_downloading_title)
    UpdateCardPhase.VERIFYING -> stringResource(R.string.update_verifying_title)
    UpdateCardPhase.INSTALLING -> stringResource(R.string.update_installing_title)
    UpdateCardPhase.PERMISSION_REQUIRED -> stringResource(R.string.update_permission_title)
    UpdateCardPhase.INSTALLED -> stringResource(R.string.update_installed_title)
}

@Composable
private fun Detail(card: UpdateCard) {
    val palette = LocalPalette.current
    when (card.phase) {
        UpdateCardPhase.CHECKING -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
            CircularProgressIndicator(
                color = palette.accent,
                strokeWidth = 3.dp,
                modifier = Modifier.size(32.dp),
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = stringResource(R.string.update_checking_body, card.currentVersion),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        UpdateCardPhase.UPDATE_AVAILABLE -> Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            VersionRow(
                label = stringResource(R.string.update_current_version),
                value = card.currentVersion,
            )
            card.latestVersion?.let {
                VersionRow(
                    label = stringResource(R.string.update_latest_version),
                    value = it,
                )
            }
        }
        UpdateCardPhase.UP_TO_DATE -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = stringResource(R.string.update_up_to_date_body),
                style = MaterialTheme.typography.bodyLarge,
                color = palette.text,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = stringResource(R.string.update_up_to_date_version, card.currentVersion),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        UpdateCardPhase.ERROR -> Text(
            text = stringResource(errorBody(card.error)),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        UpdateCardPhase.DOWNLOADING -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
            val progress = card.progress
            if (progress != null) {
                LinearProgressIndicator(
                    progress = { progress.coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.accent,
                    trackColor = palette.surfaceRaised,
                )
                Spacer(Modifier.height(10.dp))
                Text(
                    text = stringResource(
                        R.string.update_downloading_progress,
                        (progress.coerceIn(0f, 1f) * 100).roundToInt(),
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textSecondary,
                )
            } else {
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.accent,
                    trackColor = palette.surfaceRaised,
                )
                Spacer(Modifier.height(10.dp))
                Text(
                    text = stringResource(R.string.update_downloading_indeterminate),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textSecondary,
                )
            }
        }
        UpdateCardPhase.VERIFYING -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
            LinearProgressIndicator(
                modifier = Modifier.fillMaxWidth(),
                color = palette.accent,
                trackColor = palette.surfaceRaised,
            )
            Spacer(Modifier.height(10.dp))
            Text(
                text = stringResource(R.string.update_verifying_body),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
        }
        UpdateCardPhase.INSTALLING -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
            CircularProgressIndicator(
                color = palette.accent,
                strokeWidth = 3.dp,
                modifier = Modifier.size(32.dp),
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = stringResource(R.string.update_installing_body),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
                textAlign = TextAlign.Center,
            )
        }
        UpdateCardPhase.PERMISSION_REQUIRED -> Text(
            text = stringResource(R.string.update_permission_body),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
        UpdateCardPhase.INSTALLED -> Text(
            text = stringResource(R.string.update_installed_body),
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
            textAlign = TextAlign.Center,
        )
    }
}

private fun errorBody(error: UpdateErrorKind?): Int = when (error) {
    UpdateErrorKind.CHECK_FAILED -> R.string.update_error_check_body
    UpdateErrorKind.MISSING_ASSET -> R.string.update_error_missing_body
    UpdateErrorKind.DOWNLOAD_FAILED -> R.string.update_error_download_body
    UpdateErrorKind.VERIFY_FAILED -> R.string.update_error_verify_body
    UpdateErrorKind.INSTALL_FAILED -> R.string.update_error_install_body
    null -> R.string.update_error_check_body
}

@Composable
private fun VersionRow(label: String, value: String) {
    val palette = LocalPalette.current
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyLarge,
            color = palette.textSecondary,
        )
        Spacer(Modifier.weight(1f))
        Text(
            text = value,
            style = MaterialTheme.typography.labelLarge,
            color = palette.text,
        )
    }
}

@Composable
private fun Actions(
    card: UpdateCard,
    onClose: () -> Unit,
    onUpdate: () -> Unit,
    onChangelog: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val palette = LocalPalette.current
    when (card.phase) {
        UpdateCardPhase.UPDATE_AVAILABLE -> Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedButton(
                onClick = onClose,
                modifier = Modifier.weight(1f).heightIn(min = Tokens.TouchTarget),
                shape = RoundedCornerShape(Tokens.Radius),
                border = BorderStroke(1.dp, palette.outline),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.text),
            ) {
                Text(
                    text = stringResource(R.string.update_close),
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                )
            }
            OutlinedButton(
                onClick = onChangelog,
                modifier = Modifier.weight(1f).heightIn(min = Tokens.TouchTarget),
                shape = RoundedCornerShape(Tokens.Radius),
                border = BorderStroke(1.dp, palette.outline),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.text),
            ) {
                Text(
                    text = stringResource(R.string.update_changelog),
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                )
            }
            Button(
                onClick = onUpdate,
                modifier = Modifier.weight(1f).heightIn(min = Tokens.TouchTarget),
                shape = RoundedCornerShape(Tokens.Radius),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.accent,
                    contentColor = palette.onAccent,
                ),
            ) {
                Text(
                    text = stringResource(R.string.update_action),
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                )
            }
        }
        UpdateCardPhase.PERMISSION_REQUIRED -> Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedButton(
                onClick = onClose,
                modifier = Modifier.weight(1f).heightIn(min = Tokens.TouchTarget),
                shape = RoundedCornerShape(Tokens.Radius),
                border = BorderStroke(1.dp, palette.outline),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.text),
            ) {
                Text(text = stringResource(R.string.update_close), style = MaterialTheme.typography.labelLarge)
            }
            Button(
                onClick = onOpenSettings,
                modifier = Modifier.weight(1f).heightIn(min = Tokens.TouchTarget),
                shape = RoundedCornerShape(Tokens.Radius),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.accent,
                    contentColor = palette.onAccent,
                ),
            ) {
                Text(
                    text = stringResource(R.string.common_open_settings),
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                )
            }
        }
        UpdateCardPhase.UP_TO_DATE, UpdateCardPhase.ERROR, UpdateCardPhase.INSTALLED -> Button(
            onClick = onClose,
            modifier = Modifier.fillMaxWidth().heightIn(min = Tokens.TouchTarget),
            shape = RoundedCornerShape(Tokens.Radius),
            colors = ButtonDefaults.buttonColors(
                containerColor = palette.accent,
                contentColor = palette.onAccent,
            ),
        ) {
            Text(text = stringResource(R.string.update_close), style = MaterialTheme.typography.labelLarge)
        }
        UpdateCardPhase.CHECKING, UpdateCardPhase.DOWNLOADING,
        UpdateCardPhase.VERIFYING, UpdateCardPhase.INSTALLING -> Unit
    }
}
