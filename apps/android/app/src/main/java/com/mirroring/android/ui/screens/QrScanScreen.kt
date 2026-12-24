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
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import android.widget.Toast
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import com.mirroring.android.R
import com.mirroring.android.BuildConfig
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.network.QrPayload
import com.mirroring.android.ui.components.LoadingMessage
import com.mirroring.android.ui.components.PrimaryButton
import com.mirroring.android.ui.components.SecondaryButton
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.theme.LocalPalette
import com.mirroring.android.ui.theme.Tokens
import java.time.Instant

@Composable
fun QrScanScreen(
    onResult: (QrPayload) -> Unit,
    onCompleted: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    isManualEntry: Boolean = false,
) {
    if (isManualEntry && BuildConfig.MIRRORING_ALLOW_MANUAL_PAIRING) {
        ManualCodeEntryScreen(
            onResult = onResult,
            onCompleted = onCompleted,
            onBack = onBack,
            modifier = modifier,
        )
    } else {
        CameraScanScreen(
            onResult = onResult,
            onCompleted = onCompleted,
            onBack = onBack,
            modifier = modifier,
        )
    }
}

@Composable
private fun CameraScanScreen(
    onResult: (QrPayload) -> Unit,
    onCompleted: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val palette = LocalPalette.current
    fun hasCamera() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
        PackageManager.PERMISSION_GRANTED

    val granted = remember { mutableStateOf(hasCamera()) }
    val denied = remember { mutableStateOf(false) }
    val invalid = remember { mutableStateOf(false) }
    val handled = remember { mutableStateOf(false) }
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
        val consented = result.resultCode == Activity.RESULT_OK && result.data != null
        if (consented) {
            result.data?.let { data ->
                val serviceIntent = Intent(context, com.mirroring.android.screen.ShareService::class.java).apply {
                    action = com.mirroring.android.screen.ShareService.ACTION_START
                    putExtra(com.mirroring.android.screen.ShareService.EXTRA_RESULT_CODE, result.resultCode)
                    putExtra(com.mirroring.android.screen.ShareService.EXTRA_RESULT_DATA, data)
                }
                context.startForegroundService(serviceIntent)
                onCompleted()
            }
        } else {
            Toast.makeText(
                context,
                R.string.mirroring_sharing_denied_title,
                Toast.LENGTH_LONG,
            ).show()
        }
    }

    val scanner = remember {
        BarcodeView(context).apply {
            decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
        }
    }

    LaunchedEffect(Unit) {
        if (!granted.value) permissionLauncher.launch(Manifest.permission.CAMERA)
    }

    // Runs again when the user returns from system Settings.
    LifecycleResumeEffect(granted.value) {
        if (hasCamera()) {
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
            if (denied.value) {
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
private fun ManualCodeEntryScreen(
    onResult: (QrPayload) -> Unit,
    onCompleted: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPalette.current
    val digits = remember { mutableStateOf("") }

    fun submit() {
        if (digits.value.length != 9) return
        val payload = QrPayload(
            v = 1,
            macDeviceId = "",
            fingerprintSha256 = "",
            token = digits.value,
            expiresAt = Instant.now().plusSeconds(60).toString(),
        )
        onResult(payload)
        onCompleted()
    }

    ScreenScaffold(title = stringResource(R.string.pair_title), onBack = onBack) { padding ->
        Column(
            modifier = modifier
                .fillMaxSize()
                .padding(padding)
                .padding(horizontal = Tokens.ScreenPadding),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(12.dp))
            Text(
                text = stringResource(R.string.pair_manual_title),
                style = MaterialTheme.typography.titleLarge,
                color = palette.text,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = stringResource(R.string.pair_manual_body),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textSecondary,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(24.dp))
            CheckCodeSlots(digits.value)
            Spacer(Modifier.height(8.dp))
            Text(
                text = stringResource(R.string.check_code_example),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textSecondary,
            )
            Spacer(Modifier.weight(1f))
            NumberPad(
                onDigit = { d -> if (digits.value.length < 9) digits.value += d },
                onBackspace = { if (digits.value.isNotEmpty()) digits.value = digits.value.dropLast(1) },
            )
            Spacer(Modifier.height(16.dp))
            PrimaryButton(
                text = stringResource(R.string.pair_manual_code_submit),
                onClick = { submit() },
                enabled = digits.value.length == 9,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(8.dp))
            SecondaryButton(
                text = stringResource(R.string.pair_scan_action),
                onClick = onBack,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
private fun CheckCodeSlots(code: String) {
    val palette = LocalPalette.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        for (i in 0 until 9) {
            when {
                i == 3 || i == 6 -> Spacer(Modifier.width(12.dp))
                i > 0 -> Spacer(Modifier.width(6.dp))
            }
            val filled = i < code.length
            Box(
                modifier = Modifier
                    .size(width = 34.dp, height = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(palette.surfaceRaised)
                    .border(
                        width = 1.dp,
                        color = if (i == code.length) palette.accent else palette.outline,
                        shape = RoundedCornerShape(8.dp),
                    ),
                contentAlignment = Alignment.Center,
            ) {
                if (filled) {
                    Text(
                        text = code[i].toString(),
                        style = MaterialTheme.typography.titleLarge,
                        color = palette.text,
                    )
                }
            }
        }
    }
}

@Composable
private fun NumberPad(
    onDigit: (String) -> Unit,
    onBackspace: () -> Unit,
) {
    val rows = listOf(
        listOf("1", "2", "3"),
        listOf("4", "5", "6"),
        listOf("7", "8", "9"),
    )
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        for (row in rows) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                for (label in row) {
                    NumPadKey(label = label, onClick = { onDigit(label) })
                }
            }
        }
        Row(
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Spacer(Modifier.size(68.dp))
            NumPadKey(label = "0", onClick = { onDigit("0") })
            NumPadKey(onClick = onBackspace, isBackspace = true)
        }
    }
}

@Composable
private fun NumPadKey(
    onClick: () -> Unit,
    label: String? = null,
    isBackspace: Boolean = false,
) {
    val palette = LocalPalette.current
    Box(
        modifier = Modifier
            .size(68.dp)
            .clip(CircleShape)
            .background(palette.surface)
            .border(1.dp, palette.outline, CircleShape)
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        if (isBackspace) {
            BackspaceGlyph(color = palette.text, modifier = Modifier.size(26.dp))
        } else {
            Text(
                text = label.orEmpty(),
                style = MaterialTheme.typography.headlineSmall,
                color = palette.text,
            )
        }
    }
}

@Composable
private fun BackspaceGlyph(color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        val stroke = 1.8.dp.toPx()
        val body = Path().apply {
            moveTo(w * 0.30f, h * 0.50f)
            lineTo(w * 0.42f, h * 0.18f)
            lineTo(w * 0.90f, h * 0.18f)
            lineTo(w * 0.90f, h * 0.82f)
            lineTo(w * 0.42f, h * 0.82f)
            close()
        }
        drawPath(body, color, style = Stroke(width = stroke, join = StrokeJoin.Round))
        drawLine(
            color = color,
            start = Offset(w * 0.56f, h * 0.36f),
            end = Offset(w * 0.77f, h * 0.64f),
            strokeWidth = stroke,
            cap = StrokeCap.Round,
        )
        drawLine(
            color = color,
            start = Offset(w * 0.77f, h * 0.36f),
            end = Offset(w * 0.56f, h * 0.64f),
            strokeWidth = stroke,
            cap = StrokeCap.Round,
        )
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
