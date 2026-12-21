package com.mirroring.android

import android.app.Activity
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.mirroring.android.ui.screens.HomeScreen
import com.mirroring.android.ui.screens.MirroringScreen
import com.mirroring.android.ui.screens.PairScreen
import com.mirroring.android.ui.screens.SettingsScreen
import com.mirroring.android.ui.state.HomeUiState
import com.mirroring.android.ui.state.MirroringMode
import com.mirroring.android.ui.state.MirroringUiState
import com.mirroring.android.ui.state.PairUiState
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
        val navigateToTopLevel: (String) -> Unit = { route ->
            navController.navigate(route) {
                popUpTo(navController.graph.findStartDestination().id) {
                    saveState = true
                }
                launchSingleTop = true
                restoreState = true
            }
        }
        NavHost(
            navController = navController,
            startDestination = "home",
        ) {
            composable("home") {
                HomeScreen(
                    state = HomeUiState.Empty,
                    onPair = { navController.navigate("pair") },
                    onStartSharing = { navController.navigate("mirroring/${MirroringMode.Sharing.name}") },
                    onOpenMirroringStatus = { navController.navigate("mirroring/${MirroringMode.Sharing.name}") },
                    onOpenSettings = { navigateToTopLevel("settings") },
                    onRetry = {},
                )
            }
            composable("pair") {
                PairScreen(
                    state = PairUiState.Empty,
                    onBack = { navController.popBackStack() },
                    onPrimaryAction = {},
                    onDone = {
                        navController.navigate("home") {
                            popUpTo("home") { inclusive = true }
                        }
                    },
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
                )
            }
        }
    }
}
