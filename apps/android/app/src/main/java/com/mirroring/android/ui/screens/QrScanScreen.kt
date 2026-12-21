package com.mirroring.android.ui.screens

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import com.mirroring.android.R
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.network.QrPayload
import com.mirroring.android.ui.components.LoadingMessage
import com.mirroring.android.ui.components.SecondaryButton
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.theme.LocalPalette

@Composable
fun QrScanScreen(
    onResult: (QrPayload) -> Unit,
    onCompleted: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    isManualEntry: Boolean = false,
) {
    val context = LocalContext.current
    val palette = LocalPalette.current
    fun hasCamera() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
        PackageManager.PERMISSION_GRANTED

    val granted = remember { mutableStateOf(hasCamera()) }
    val denied = remember { mutableStateOf(false) }
    val invalid = remember { mutableStateOf(false) }
    val handled = remember { mutableStateOf(false) }
    val manualEntry = remember { mutableStateOf(isManualEntry) }
    val manualToken = remember { mutableStateOf("") }
    val manualFingerprint = remember { mutableStateOf("") }
    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { ok ->
        granted.value = ok
        denied.value = !ok
    }

    // MediaProjection capture consent launcher (Android 14+ requires explicit user consent)
    val captureLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            result.data?.let { data ->
                val serviceIntent = Intent(context, com.mirroring.android.screen.ShareService::class.java).apply {
                    action = com.mirroring.android.screen.ShareService.ACTION_START
                    putExtra(com.mirroring.android.screen.ShareService.EXTRA_RESULT_CODE, result.resultCode)
                    putExtra(com.mirroring.android.screen.ShareService.EXTRA_RESULT_DATA, data)
                }
                context.startForegroundService(serviceIntent)
                onCompleted()
            }
        }
    }

    val scanner = remember {
        BarcodeView(context).apply {
            decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
        }
    }

    LaunchedEffect(Unit) {
        if (!manualEntry.value && !granted.value) permissionLauncher.launch(Manifest.permission.CAMERA)
    }

    // Runs again when the user returns from system Settings.
    LifecycleResumeEffect(granted.value) {
        if (hasCamera() && !manualEntry.value) {
            granted.value = true
            denied.value = false
            scanner.decodeContinuous(object : BarcodeCallback {
                override fun barcodeResult(result: BarcodeResult) {
                    val text = result.text ?: return
                    if (handled.value) return
                    handled.value = true
                    val payload = runCatching { ProtocolParser.parseQrPayload(text) }.getOrNull()
                    if (payload == null) {
                        invalid.value = true
                    } else {
                        onResult(payload)
                        onCompleted()
                    }
                }
            })
            scanner.resume()
        }
        onPauseOrDispose {
            scanner.stopDecoding()
            scanner.pause()
        }
    }

    ScreenScaffold(title = stringResource(R.string.pair_title), onBack = onBack) { padding ->
        Box(modifier = modifier.fillMaxSize().padding(padding)) {
            if (manualEntry.value) {
                Column(
                    modifier = Modifier.fillMaxSize().padding(padding),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = androidx.compose.foundation.layout.Arrangement.Center,
                ) {
                    Text(
                        text = stringResource(R.string.pair_manual_code_title),
                        style = MaterialTheme.typography.titleLarge,
                        color = palette.text,
                    )
                    Spacer(Modifier.height(16.dp))
                    TextField(
                        value = manualToken.value,
                        onValueChange = { value -> manualToken.value = value },
                        label = { Text(text = stringResource(R.string.pair_manual_token_hint)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(12.dp))
                    TextField(
                        value = manualFingerprint.value,
                        onValueChange = { value -> manualFingerprint.value = value },
                        label = { Text(text = stringResource(R.string.pair_manual_fingerprint_hint)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(16.dp))
                    Button(
                        onClick = {
                            val token = manualToken.value.trim()
                            val fingerprint = manualFingerprint.value.trim()
                            if (token.isEmpty() || fingerprint.isEmpty()) {
                                invalid.value = true
                            } else {
                                val macDeviceId = fingerprint.take(32)
                                val expiresAt = java.time.Instant.now()
                                    .plusSeconds(60)
                                    .toString()
                                val payload = QrPayload(
                                    v = 1,
                                    macDeviceId = macDeviceId,
                                    fingerprintSha256 = fingerprint,
                                    token = token,
                                    expiresAt = expiresAt,
                                )
                                onResult(payload)
                                onCompleted()
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(text = stringResource(R.string.pair_manual_code_submit))
                    }
                    if (invalid.value) {
                        Spacer(Modifier.height(16.dp))
                        StateMessage(
                            icon = Icons.Filled.Warning,
                            iconTint = palette.errorText,
                            title = stringResource(R.string.pair_error_invalid_title),
                            body = stringResource(R.string.pair_error_invalid_body),
                            primaryLabel = stringResource(R.string.pair_error_invalid_action),
                            onPrimary = {
                                invalid.value = false
                            },
                            phase = null,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    Spacer(Modifier.height(24.dp))
                    SecondaryButton(
                        text = stringResource(R.string.pair_scan_action),
                        onClick = {
                            manualEntry.value = false
                            invalid.value = false
                            manualToken.value = ""
                            manualFingerprint.value = ""
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            } else if (denied.value) {
                StateMessage(
                    icon = Icons.Filled.Lock,
                    title = stringResource(R.string.pair_error_camera_title),
                    body = stringResource(R.string.pair_error_camera_body),
                    primaryLabel = stringResource(R.string.pair_error_camera_action),
                    onPrimary = {
                        context.startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.parse("package:${context.packageName}"))
                        )
                    },
                    phase = null,
                    modifier = Modifier.fillMaxWidth(),
                )
            } else if (!granted.value) {
                LoadingMessage(
                    title = stringResource(R.string.pair_loading_title),
                    body = stringResource(R.string.pair_loading_body),
                    modifier = Modifier.fillMaxWidth(),
                )
            } else {
                AndroidView(factory = { scanner }, modifier = Modifier.fillMaxSize())
                ScanOverlay(palette.accent, Modifier.align(Alignment.Center))
                Text(
                    text = "Point at the QR on your Mac",
                    color = Color.White,
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .padding(top = 24.dp)
                        .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(12.dp))
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                )
                if (invalid.value) {
                    Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 24.dp)) {
                        StateMessage(
                            icon = Icons.Filled.Warning,
                            iconTint = palette.errorText,
                            title = stringResource(R.string.pair_error_invalid_title),
                            body = stringResource(R.string.pair_error_invalid_body),
                            primaryLabel = stringResource(R.string.pair_error_invalid_action),
                            onPrimary = {
                                invalid.value = false
                                handled.value = false
                            },
                            phase = null,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ScanOverlay(color: Color, modifier: Modifier = Modifier) {
    val line by rememberInfiniteTransition(label = "scan").animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1800, easing = LinearEasing), RepeatMode.Reverse),
        label = "scanLine",
    )
    Box(modifier.size(260.dp).border(3.dp, color, RoundedCornerShape(12.dp))) {
        Box(
            Modifier
                .offset(y = 8.dp + 242.dp * line)
                .padding(horizontal = 8.dp)
                .fillMaxWidth()
                .height(2.dp)
                .background(color)
        )
    }
}