package com.mirroring.android

import android.app.Activity
import androidx.compose.foundation.isSystemInDarkTheme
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
import kotlinx.coroutines.flow.collect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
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
import com.mirroring.android.domain.PairedDevice
import com.mirroring.android.domain.PairingViewModel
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
import com.mirroring.android.ui.theme.MirroringTheme

@Composable
fun MirroringApp() {
    val context = LocalContext.current
    var appearance by remember { mutableStateOf(AppearanceStore.read(context)) }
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
        val services = remember { mutableStateMapOf<String, DiscoveredService>() }
        val scope = rememberCoroutineScope()
        var pairedDevicesMap by remember { mutableStateOf(emptyMap<String, PairedDevice>()) }
        var sharingDeviceId by remember { mutableStateOf<String?>(null) }
        val pairedDevices = pairedDevicesMap.entries.map { entry ->
            DeviceSummary(entry.key, entry.value.name, DeviceStatus.Paired)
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

        NavHost(navController = navController, startDestination = "home") {
            composable("home") {
                HomeScreen(
                    state = homeState,
                    onPair = { navController.navigate("pair") },
                    onStartSharing = { device ->
                        sharingDeviceId = device.id
                        navController.navigate("mirroring/${MirroringMode.Sharing.name}") {
                            popUpTo("mirroring/${MirroringMode.Sharing.name}") { inclusive = true }
                        }
                    },
                    onOpenMirroringStatus = { navController.navigate("mirroring/${MirroringMode.Sharing.name}") },
                    onOpenSettings = { navigateToTopLevel("settings") },
                    onRetry = {},
                )
            }
            composable("pair") {
                val uiState: PairUiState by pairViewModel.uiState.collectAsState()
                PairScreen(
                    state = uiState,
                    onBack = { navController.popBackStack() },
                    onPrimaryAction = { navController.navigate("qr_scan") },
                    onEnterCode = { navController.navigate("qr_scan_manual") },
                    onDone = {
                        pairViewModel.done()
                        navController.navigate("home") {
                            popUpTo("home") { inclusive = true }
                        }
                    },
                )
            }
            composable("qr_scan") {
                QrScanScreen(
                    onResult = { payload ->
                        payload.macDeviceId?.let { macDeviceId ->
                            val service = services[macDeviceId]
                            service?.let { s ->
                                pairViewModel.pair(s.host, s.port, payload)
                            }
                        }
                    },
                    onCompleted = { navController.popBackStack() },
                    onBack = { navController.popBackStack() },
                    isManualEntry = false,
                )
            }
            composable("qr_scan_manual") {
                QrScanScreen(
                    onResult = { payload ->
                        payload.macDeviceId?.let { macDeviceId ->
                            val service = services[macDeviceId]
                            service?.let { s ->
                                pairViewModel.pair(s.host, s.port, payload)
                            }
                        }
                    },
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
                        sharingDevice = PairedShareInfo(
                            host = svc?.host ?: "",
                            port = svc?.port ?: 0,
                            macDeviceId = svc?.macDeviceId ?: deviceId,
                            deviceId = deviceId,
                            deviceName = pd.name,
                            fingerprint = pd.fingerprint,
                        )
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
                    onRetry = {},
                    onStop = {},
                    sharingDevice = sharingDevice,
                    pairViewModel = pairViewModel,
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
                    pairedDevices = pairedDevicesMap,
                    onUnpair = { pairViewModel.unpair(it) },
                )
            }
        }
    }
}
