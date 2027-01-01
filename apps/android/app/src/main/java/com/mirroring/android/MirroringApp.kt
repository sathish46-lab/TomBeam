package com.mirroring.android

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.Dispatchers
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.mirroring.android.discovery.DiscoveredService
import com.mirroring.android.discovery.NsdDiscovery
import com.mirroring.android.discovery.PhonePresence
import com.mirroring.android.domain.CertificateStore
import com.mirroring.android.domain.DiscoveredMac
import com.mirroring.android.domain.PairedDevice
import com.mirroring.android.domain.PairingTargetResolver
import com.mirroring.android.domain.PairingViewModel
import com.mirroring.android.network.NetworkMonitor
import com.mirroring.android.screen.ShareService
import com.mirroring.android.screen.session.ClipboardSender
import com.mirroring.android.screen.session.ClipboardSyncService
import com.mirroring.android.screen.session.ShareSession
import com.mirroring.android.screen.session.ShareSessionStatus
import com.mirroring.android.screen.session.messageRes
import com.mirroring.android.ui.components.UpdateCardDialog
import com.mirroring.android.ui.screens.HomeScreen
import com.mirroring.android.ui.screens.MirroringScreen
import com.mirroring.android.ui.screens.PairScreen
import com.mirroring.android.ui.screens.QrScanScreen
import com.mirroring.android.ui.screens.SettingsScreen
import com.mirroring.android.ui.state.DeviceStatus
import com.mirroring.android.ui.state.DeviceSummary
import com.mirroring.android.ui.state.HomeUiState
import com.mirroring.android.ui.state.MirroringMode
import com.mirroring.android.ui.state.MirroringUiState
import com.mirroring.android.ui.state.PairUiState
import com.mirroring.android.ui.state.PairedShareInfo
import com.mirroring.android.usb.TransportMode
import com.mirroring.android.usb.TransportModeStore
import com.mirroring.android.usb.UsbTunnelManager
import com.mirroring.android.ui.theme.MirroringTheme

@Composable
fun MirroringApp() {
    val context = LocalContext.current
    LaunchedEffect(Unit) {
        // Check for updates according to the frequency chosen in Settings.
        UpdateChecker.init(context.applicationContext)
    }
    val prefs: SharedPreferences = context.getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)
    var appearance by remember { mutableStateOf(AppearanceStore.read(context)) }
    var clipboardSendEnabled by remember { mutableStateOf(prefs.getBoolean(ClipboardSender.KEY_SEND_ENABLED, false)) }
    var clipboardReceiveEnabled by remember { mutableStateOf(prefs.getBoolean(ClipboardSender.KEY_RECEIVE_ENABLED, false)) }
    val clipboardNotificationLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { }
    DisposableEffect(prefs) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { shared, key ->
            when (key) {
                ClipboardSender.KEY_SEND_ENABLED ->
                    clipboardSendEnabled = shared.getBoolean(key, false)
                ClipboardSender.KEY_RECEIVE_ENABLED ->
                    clipboardReceiveEnabled = shared.getBoolean(key, false)
            }
        }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        onDispose { prefs.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    val systemDark = isSystemInDarkTheme()
    val darkTheme = when (appearance) {
        Appearance.System -> systemDark
        Appearance.Dark -> true
        Appearance.Light -> false
    }

    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect {
            val window = (view.context as? Activity)?.window ?: return@SideEffect
            WindowCompat.getInsetsController(window, view).apply {
                isAppearanceLightStatusBars = !darkTheme
                isAppearanceLightNavigationBars = !darkTheme
            }
        }
    }

    MirroringTheme(darkTheme = darkTheme) {
        val navController = rememberNavController()
        val pairViewModel = remember { PairingViewModel.create(context) }
        val discovery = remember { NsdDiscovery(context) }
        val phonePresence = remember { PhonePresence(context) }
        val services = remember { mutableStateMapOf<String, DiscoveredService>() }
        val usbTunnelManager = remember { UsbTunnelManager() }
        var usbSignalingHost by remember { mutableStateOf<String?>(null) }
        remember { TransportModeStore.read(context) }
        val transportMode by TransportModeStore.mode.collectAsState()
        var observedTransportMode by remember { mutableStateOf(TransportModeStore.mode.value) }
        val scope = rememberCoroutineScope()
        val requestClipboardNotificationPermission: () -> Unit = {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                clipboardNotificationLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        var pairedDevicesMap by remember { mutableStateOf(emptyMap<String, PairedDevice>()) }
        var sharingDeviceId by remember { mutableStateOf<String?>(null) }
        var autoStartSharing by remember { mutableStateOf(false) }
        var pairManualEntry by remember { mutableStateOf(false) }
        val pairedDevices = pairedDevicesMap.entries.map { entry ->
            val transports = buildList {
                if (transportMode != TransportMode.USB && services.containsKey(entry.key)) {
                    add("Wi-Fi")
                }
                if (transportMode != TransportMode.WIFI && usbSignalingHost != null) {
                    add("USB")
                }
            }
            DeviceSummary(entry.key, entry.value.name, DeviceStatus.Paired, transports)
        }

        LaunchedEffect(pairViewModel) {
            val job = scope.launch {
                pairViewModel.pairedDevices.collect { map: Map<String, PairedDevice> ->
                    pairedDevicesMap = map
                }
            }
        }

        DisposableEffect(discovery) {
            discovery.discover { service ->
                service.macDeviceId?.let { id ->
                    services[id] = service
                }
            }
            onDispose { discovery.shutdown() }
        }

        DisposableEffect(phonePresence) {
            scope.launch {
                val deviceId = withContext(Dispatchers.IO) {
                    CertificateStore.ensureKeyPair(context.applicationContext)
                }
                phonePresence.start(deviceId)
            }
            onDispose { phonePresence.stop() }
        }

        // Wi-Fi recovery: when the network returns, re-offer if a session was
        // active. The stored host/port in ShareSession is used (same LAN, IP
        // typically unchanged across a brief Wi-Fi toggle).
        val networkMonitor = remember {
            NetworkMonitor(context) {
                if (ShareSession.isSharing()) {
                    ShareSession.attemptReconnect()
                }
            }
        }
        DisposableEffect(networkMonitor) {
            networkMonitor.start()
            onDispose { networkMonitor.stop() }
        }

        // Probe the USB reverse tunnel once at startup. When `adb reverse` is
        // active on the Mac, the phone reaches the TLS server at 127.0.0.1
        // regardless of Wi-Fi discovery; paired fingerprints are unchanged so no
        // re-pairing is needed between Wi-Fi and USB.
        LaunchedEffect(Unit) {
            scope.launch {
                usbSignalingHost = withContext(Dispatchers.IO) {
                    usbTunnelManager.signalingHost()
                }.takeIf { it.isNotEmpty() }
            }
        }

        LaunchedEffect(transportMode) {
            if (transportMode != observedTransportMode) {
                observedTransportMode = transportMode
                if (ShareSession.isSharing()) {
                    context.stopService(Intent(context, ShareService::class.java))
                }
                usbSignalingHost = withContext(Dispatchers.IO) {
                    usbTunnelManager.signalingHost()
                }.takeIf { it.isNotEmpty() }
            }
        }

        val homeState: HomeUiState = if (pairedDevices.isEmpty()) {
            HomeUiState.Empty
        } else {
            HomeUiState.Connected(pairedDevices)
        }

        val navigateToTopLevel: (String) -> Unit = { route ->
            navController.navigate(route) {
                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
                launchSingleTop = true
                restoreState = true
            }
        }

        val submitPairing: (com.mirroring.android.network.QrPayload) -> Unit = { payload ->
            scope.launch {
                val usbHost = withContext(Dispatchers.IO) {
                    usbTunnelManager.signalingHost()
                }
                usbSignalingHost = usbHost.ifEmpty { null }
                val discovered = services.values.map {
                    DiscoveredMac(it.macDeviceId, it.host, it.port)
                }
                val target = PairingTargetResolver.resolve(payload, discovered, usbHost)
                if (target != null) {
                    android.util.Log.i(
                        "MirroringPair",
                        "submitPairing: host=${target.host} port=${target.port} useUsb=${usbHost.isNotEmpty()} manualEntry=${payload.macDeviceId.isEmpty()}",
                    )
                    val normalized = if (payload.macDeviceId.isEmpty()) {
                        payload.copy(macDeviceId = target.macDeviceId)
                    } else {
                        payload
                    }
                    pairViewModel.pair(target.host, target.port, normalized)
                } else {
                    android.util.Log.e(
                        "MirroringPair",
                        "submitPairing: no target useUsb=${usbHost.isNotEmpty()} payloadMacDeviceId=${payload.macDeviceId} servicesCount=${services.size}",
                    )
                    pairViewModel.macNotFound()
                }
            }
        }

        val updateState by UpdateChecker.state.collectAsState()
        Box(modifier = Modifier.fillMaxSize()) {
        NavHost(navController = navController, startDestination = "home") {
            composable("home") {
                HomeScreen(
                    state = homeState,
                    onPair = { navController.navigate("pair") },
                    onStartSharing = { device ->
                        scope.launch {
                            val usbHost = withContext(Dispatchers.IO) {
                                usbTunnelManager.signalingHost()
                            }
                            usbSignalingHost = usbHost.ifEmpty { null }
                            if (transportMode == TransportMode.USB && usbHost.isEmpty()) {
                                Toast.makeText(
                                    context,
                                    R.string.mirroring_usb_not_detected,
                                    Toast.LENGTH_LONG,
                                ).show()
                                return@launch
                            }
                            ClipboardSender.setCurrentMac(context, device.id)
                            sharingDeviceId = device.id
                            autoStartSharing = true
                            navController.navigate("mirroring/${MirroringMode.Sharing.name}") {
                                popUpTo("mirroring/${MirroringMode.Sharing.name}") { inclusive = true }
                            }
                        }
                    },
                    onStopSharing = { device ->
                        if (sharingDeviceId == device.id) {
                            context.stopService(Intent(context, ShareService::class.java).apply {
                                action = ShareService.ACTION_STOP
                            })
                            ShareSessionStatus.clear()
                            sharingDeviceId = null
                            autoStartSharing = false
                        }
                    },
                    onOpenMirroringStatus = {
                        autoStartSharing = false
                        navController.navigate("mirroring/${MirroringMode.Sharing.name}")
                    },
                    onOpenSettings = { navigateToTopLevel("settings") },
                    onRetry = {},
                    activeSharingDeviceId = sharingDeviceId,
                )
            }
            composable("pair") {
                val uiState: PairUiState by pairViewModel.uiState.collectAsState()
                PairScreen(
                    state = uiState,
                    onBack = { navController.popBackStack() },
                    onPrimaryAction = {
                        if (uiState is PairUiState.Error && pairManualEntry) {
                            navController.navigate("qr_scan_manual")
                        } else {
                            pairManualEntry = false
                            navController.navigate("qr_scan")
                        }
                    },
                    onEnterCode = {
                        if (BuildConfig.MIRRORING_ALLOW_MANUAL_PAIRING) {
                            pairManualEntry = true
                            navController.navigate("qr_scan_manual")
                        }
                    },
                    onDone = {
                        pairViewModel.done()
                        navController.navigate("home") {
                            popUpTo("home") { inclusive = true }
                        }
                    },
                    onConfirmFingerprint = { pairViewModel.confirmFingerprint() },
                    onCancelFingerprint = { pairViewModel.cancelFingerprint() },
                )
            }
            composable("qr_scan") {
                QrScanScreen(
                    onResult = submitPairing,
                    onCompleted = { navController.popBackStack() },
                    onBack = { navController.popBackStack() },
                )
            }
            composable("qr_scan_manual") {
                QrScanScreen(
                    onResult = submitPairing,
                    onCompleted = { navController.popBackStack() },
                    onBack = { navController.popBackStack() },
                    isManualEntry = true,
                )
            }
            composable(
                route = "mirroring/{mode}",
                arguments = listOf(
                    navArgument("mode") {
                        type = NavType.StringType
                        defaultValue = MirroringMode.Sharing.name
                    },
                ),
            ) { entry ->
                val mode = entry.arguments?.getString("mode")
                    ?.let { name -> MirroringMode.entries.firstOrNull { it.name == name } }
                    ?: MirroringMode.Sharing
                var sharingDevice: PairedShareInfo? = null
                val deviceId = sharingDeviceId
                if (deviceId != null) {
                    val pd = pairedDevicesMap[deviceId]
                    val svc = services[deviceId]
                    if (pd != null) {
                        val wifiHost = svc?.host.orEmpty()
                        val usbHost = usbSignalingHost.orEmpty()
                        val useUsb = when (transportMode) {
                            TransportMode.USB -> true
                            TransportMode.WIFI -> false
                            TransportMode.AUTO -> usbHost.isNotEmpty()
                        }
                        val signalingHost = if (useUsb) usbHost else wifiHost
                        val mediaHost = if (useUsb) "127.0.0.1" else wifiHost
                        val port = if (useUsb) {
                            UsbTunnelManager.TLS_SERVER_PORT
                        } else {
                            svc?.port ?: 0
                        }
                        if (signalingHost.isNotEmpty()) {
                            sharingDevice = PairedShareInfo(
                                host = signalingHost,
                                port = port,
                                mediaHost = mediaHost,
                                macDeviceId = svc?.macDeviceId ?: deviceId,
                                deviceId = deviceId,
                                deviceName = pd.name,
                                fingerprint = pd.fingerprint,
                            )
                        }
                    }
                }
                MirroringScreen(
                    state = MirroringUiState.Empty(mode),
                    onBack = { navController.popBackStack() },
                    onGoHome = {
                        navController.navigate("home") {
                            popUpTo("home") { inclusive = false }
                            launchSingleTop = true
                        }
                    },
                    onOpenSettings = { navigateToTopLevel("settings") },
                    onRetry = {},
                    onStop = {},
                    sharingDevice = sharingDevice,
                    pairViewModel = pairViewModel,
                    autoStart = autoStartSharing,
                    onAutoStartConsumed = { autoStartSharing = false },
                )
            }
            composable("settings") {
                SettingsScreen(
                    appearance = appearance,
                    onAppearanceChange = { newAppearance ->
                        AppearanceStore.write(context, newAppearance)
                        appearance = newAppearance
                    },
                    onOpenHome = { navigateToTopLevel("home") },
                    transportMode = transportMode,
                    onTransportModeChange = { newMode ->
                        TransportModeStore.write(context, newMode)
                    },
                    pairedDevices = pairedDevicesMap,
                    onUnpair = { pairViewModel.unpair(it) },
                    clipboardSendEnabled = clipboardSendEnabled,
                    onClipboardSendEnabledChange = { enabled ->
                        clipboardSendEnabled = enabled
                        prefs.edit().putBoolean(ClipboardSender.KEY_SEND_ENABLED, enabled).apply()
                        if (enabled) requestClipboardNotificationPermission()
                        ClipboardSyncService.onPreferencesChanged(context)
                    },
                    onSendClipboardNow = {
                        ClipboardSender.get(context).sendCurrentClip { outcome ->
                            Toast.makeText(
                                context.applicationContext,
                                outcome.messageRes(),
                                Toast.LENGTH_SHORT,
                            ).show()
                        }
                    },
                    onOpenPrivacyPolicy = {
                        try {
                            context.startActivity(
                                Intent(Intent.ACTION_VIEW).apply {
                                    data = Uri.parse(AppLinks.PRIVACY_POLICY_URL)
                                }
                            )
                        } catch (e: android.content.ActivityNotFoundException) {
                            Toast.makeText(context, R.string.settings_privacy_policy_no_browser, Toast.LENGTH_SHORT)
                                .show()
                        }
                    },
                    clipboardReceiveEnabled = clipboardReceiveEnabled,
                    onClipboardReceiveEnabledChange = { enabled ->
                        clipboardReceiveEnabled = enabled
                        prefs.edit().putBoolean(ClipboardSender.KEY_RECEIVE_ENABLED, enabled).apply()
                        if (enabled) requestClipboardNotificationPermission()
                        ClipboardSyncService.onPreferencesChanged(context)
                    },
                )
            }
        }
            updateState.card?.let { card ->
                UpdateCardDialog(
                    card = card,
                    onClose = { UpdateChecker.dismissCard() },
                    onUpdate = { UpdateChecker.downloadAndInstall(context) },
                    onChangelog = {
                        try {
                            context.startActivity(
                                Intent(Intent.ACTION_VIEW).apply {
                                    data = Uri.parse(card.releaseUrl ?: UpdateChecker.RELEASES_URL)
                                }
                            )
                        } catch (_: android.content.ActivityNotFoundException) {
                        }
                    },
                    onOpenSettings = { UpdateChecker.openInstallPermissionSettings(context) },
                )
            }
        }
    }
}
