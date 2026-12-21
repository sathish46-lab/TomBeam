package com.mirroring.android.ui.screens

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import com.mirroring.android.ui.components.ScreenScaffold
import com.mirroring.android.ui.components.StateMessage
import com.mirroring.android.ui.theme.LocalPalette

@Composable
fun QrScanScreen(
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
